// ============================================================================
//  tb_flash_state.v —— [M11a5/M11a17] **断电记忆 + 每文件夹独立状态**的判据
//
//  【M11a17 新格式】每条记录：
//    [0] 5A  [1] A5  [2] 序号  [3] {文件夹号[2:0], 5'b0}
//    [4 .. 4+PB-1] payload          [4+PB] 校验和（前 4+PB 字节之和）
//    活动记录：A_BASE / B_BASE；每文件夹存档：ARC_BASE + k*0x1000
//
//  【判什么】
//    ① 全新板子（全 FF）⇒ 没读到，而且一个字节都不许写
//    ② 状态变了、稳定了 ⇒ 擦备用槽、写新记录
//    ③ 掉电重来 ⇒ 整份 payload 读回来
//    ④ 再变一次 ⇒ A/B 轮换（取序号新的那份）
//    ⑤ 一份正文坏 ⇒ 仍能从另一份读回
//    ⑥ 两份都坏 ⇒ loaded=0、rec_bad 一拍、静默回默认、不挂死
//    ⑦ 连改 4 次 ⇒ 咬"写之前必须先擦"
//    ⑧ ★ 切到**空文件夹**：旧文件夹的状态要归档到它自己的存档区；
//       目标没有存档 ⇒ rec_bad（上层回默认）；活动记录头里的文件夹号 = 目标
//    ⑨ ★ 切走再切回来：读的是**那个文件夹自己的存档**，payload 一字不差
//    ⑩ ★ 两个文件夹各改各的，来回切 ⇒ **互不串**（这就是用户要的"彼此独立"）
//
//  【★ 对面是"讲规矩的真货"】
//    忠实模拟 NOR 语义的桩：擦=FF、编程=**只能 1→0**、长度由 o_len 决定。
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_flash_state;

    localparam integer MEM   = 1 << 20;     // 1MB：活动槽 0x0000/0x1000 + 存档区 0x010000..0x017000
    localparam integer PB    = 6;           // 本判据用的 payload 长度（真实是 67）
    localparam integer SETTLEW = 50000;     // (50MHz/1000)*SETTLE_MS(1)
    localparam [23:0]  ARC_BASE = 24'h010000;

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;                  // 50MHz

    // ---------------- DUT ----------------
    reg          i_change = 1'b0;
    reg          i_save_all = 1'b1;      // [M11a19] SAVE ALL 总闸（写进记录头）
    reg          i_switch_req = 1'b0;
    reg  [2:0]   i_switch_to = 3'd0;
    wire         o_switch_done;
    wire         o_loaded, o_busy, o_boot_done, o_wr_done;
    wire [2:0]   o_set;
    wire         o_save_all;
    wire [1:0]   o_wr_mode;
    wire [2:0]   o_wr_set;
    wire [3:0]   o_dbg;
    wire [27:0]  o_diag;
    wire [7:0]   o_pay_idx;
    reg  [7:0]   i_pay_byte;
    wire [7:0]   o_rx_idx, o_rx_byte;
    wire         o_rx_vld;
    wire         o_rec_ok, o_rec_bad;
    wire         o_req, o_wvld;
    wire [1:0]   o_cmd;
    wire [23:0]  o_addr;
    wire [15:0]  o_len;
    wire [7:0]   o_wdata;
    wire         fl_busy, fl_done, fl_err, fl_vld, fl_wrdy;
    wire [7:0]   fl_data;

    // 判据里的"上层状态"：PB 个字节
    //   `state_pay` = **现在**这套状态（写记录时逐字节取它）
    //   `rx`        = 读回来的；`got` = 提交（rec_ok）那一刻的副本
    reg [7:0]    state_pay [0:PB-1];
    reg [7:0]    rx  [0:PB-1];
    reg [7:0]    got [0:PB-1];

    flash_state #(
        .CLK_FREQ_HZ   (50_000_000),
        .SETTLE_MS     (1),
        .BOOT_DELAY_MS (0),
        .A_BASE        (24'h000000),
        .B_BASE        (24'h001000),
        .ARC_BASE      (ARC_BASE),
        .PAY_BYTES     (PB)
    ) dut (
        .clk(clk), .rst(rst),
        .i_change(i_change),
        .i_force(1'b0),
        .i_save_all(i_save_all), .o_save_all(o_save_all),
        .i_switch_req(i_switch_req), .i_switch_to(i_switch_to),
        .o_switch_done(o_switch_done),
        .o_loaded(o_loaded), .o_boot_done(o_boot_done), .o_set(o_set),
        .o_wr_mode(o_wr_mode), .o_wr_set(o_wr_set),
        .o_busy(o_busy), .o_dbg(o_dbg), .o_diag(o_diag), .o_wr_done(o_wr_done),
        .o_pay_idx(o_pay_idx), .i_pay_byte(i_pay_byte),
        .o_rx_idx(o_rx_idx), .o_rx_vld(o_rx_vld), .o_rx_byte(o_rx_byte),
        .o_rec_ok(o_rec_ok), .o_rec_bad(o_rec_bad),
        .o_req(o_req), .o_cmd(o_cmd), .o_addr(o_addr), .o_len(o_len),
        .i_fl_busy(fl_busy), .i_fl_done(fl_done), .i_fl_err(fl_err), .i_fl_st(4'd0),
        .i_vld(fl_vld), .i_data(fl_data),
        .o_wvld(o_wvld), .o_wdata(o_wdata), .i_wrdy(fl_wrdy)
    );

    // payload 字节源（组合）：DUT 要第几个就给第几个
    always @(*) i_pay_byte = state_pay[o_pay_idx];

    // "上层"的恢复行为：边收边存；提交那一刻整套生效；坏记录 ⇒ 回默认
    localparam [7:0] DEF0 = 8'hE0;
    integer ri;
    integer switch_in_progress = 0;
    always @(posedge clk) begin
        if (o_rx_vld) rx[o_rx_idx] <= o_rx_byte;
        if (o_rec_ok) begin
            for (ri = 0; ri < PB; ri = ri + 1) begin
                state_pay[ri] <= rx[ri];
                got[ri]       <= rx[ri];
            end
        end
        if (o_rec_bad && switch_in_progress) begin
            // 目标文件夹没有可用存档 ⇒ 上层一切回默认（活动记录 step-3 写的就是它）
            for (ri = 0; ri < PB; ri = ri + 1) state_pay[ri] <= DEF0 + ri[7:0];
        end
    end
    reg bad_seen = 1'b0;
    reg done_seen = 1'b0;
    always @(posedge clk) begin
        if (o_rec_bad)    bad_seen  <= 1'b1;
        if (o_switch_done) done_seen <= 1'b1;
    end

    // ========================================================================
    //  NOR flash 存储语义模型（擦=FF、编程=只能 1→0）
    // ========================================================================
    reg [7:0] mem [0:MEM-1];
    integer   k;

    reg        busy = 0;
    reg [15:0] left = 0;
    reg [3:0]  ph;
    reg [23:0] a0;
    reg [15:0] n0;
    reg [15:0] i0;
    reg        done_r = 0;
    reg        req_d  = 0;
    integer    stk_i;

    initial for (k = 0; k < MEM; k = k + 1) mem[k] = 8'hFF;

    always @(posedge clk) begin
        done_r <= 1'b0;
        if (busy) begin
            if (ph == 3) begin
                if (i0 >= n0) begin busy <= 1'b0; ph <= 0; done_r <= 1'b1; end
                else                i0   <= i0 + 16'd1;
            end else if (ph == 2) begin
                if (i0 >= n0) begin busy <= 1'b0; ph <= 0; done_r <= 1'b1; end
            end else begin
                if (left > 0) left <= left - 16'd1;
                else begin busy <= 1'b0; ph <= 0; done_r <= 1'b1; end
            end
        end else if (o_req && !req_d) begin
            a0   <= o_addr;
            busy <= 1'b1;
            left <= 16'd6;
            i0   <= 16'd0;
            case (o_cmd)
            2'd3:    ph <= 1;
            2'd2:    begin ph <= 2; n0 <= o_len + 16'd1; end
            default: begin ph <= 3; n0 <= o_len + 16'd1; end
            endcase
        end
    end

    always @(posedge clk) begin
        if (busy && (ph == 1) && (left == 0)) begin
            for (stk_i = 0; stk_i < 4096; stk_i = stk_i + 1)
                mem[(a0 & ~24'hFFF) + stk_i[23:0]] = 8'hFF;
        end
    end

    always @(posedge clk) begin
        if (busy && (ph == 2) && o_wvld && (i0 < n0)) begin
            mem[(a0 + i0) & (MEM-1)] <= mem[(a0 + i0) & (MEM-1)] & o_wdata;
            i0 <= i0 + 16'd1;
        end
    end

    always @(posedge clk) req_d <= o_req;
    assign fl_done = done_r;
    assign fl_vld  = busy && (ph == 3) && (i0 < n0);
    assign fl_data = mem[(a0 + i0) & (MEM-1)];
    assign fl_wrdy = busy && (ph == 2) && (i0 < n0);
    assign fl_busy = busy;
    assign fl_err  = 1'b0;

    // ========================================================================
    //  判据
    // ========================================================================
    integer errs = 0;
    task expect; input [255:0] n; input c; begin
        if (!c) begin errs = errs + 1; $display("  [ERR] %0s", n); end
    end endtask

    // 新格式：头 4 字节（含文件夹号）+ PB payload + 校验
    function rec_valid; input [23:0] base; reg [7:0] s8; integer jj;
        begin
            s8 = 8'd0;
            for (jj = 0; jj < 4 + PB; jj = jj + 1) s8 = s8 + mem[base + jj];
            rec_valid = (mem[base] == 8'h5A) && (mem[base+1] == 8'hA5)
                        && (mem[base+4+PB] == s8);
        end
    endfunction
    function [2:0] rec_set; input [23:0] base;
        begin rec_set = mem[base+3][7:5]; end
    endfunction
    function [7:0] rec_pay; input [23:0] base; input integer idx;
        begin rec_pay = mem[base + 4 + idx]; end
    endfunction

    task power_cycle; begin
        rst = 1; repeat (6) @(posedge clk); @(negedge clk) rst = 0;
        repeat (3000) @(posedge clk);
    end endtask

    // 改一次状态：换 payload → 给一拍 i_change → 等稳定 + 擦写完
    task change_to; input [7:0] v0,v1,v2,v3,v4,v5; integer t;
        begin
            @(negedge clk);
            state_pay[0]=v0; state_pay[1]=v1; state_pay[2]=v2;
            state_pay[3]=v3; state_pay[4]=v4; state_pay[5]=v5;
            i_change = 1'b1; @(negedge clk); i_change = 1'b0;
            repeat (SETTLEW + 300) @(posedge clk);
            t = 0; while (o_busy && t < 400000) begin @(posedge clk); t = t + 1; end
            repeat (50) @(posedge clk);
        end
    endtask

    // 切文件夹：给一拍请求，等 o_switch_done
    task switch_to; input [2:0] tgt; integer t;
        begin
            switch_in_progress = 1;
            bad_seen  = 1'b0;
            done_seen = 1'b0;
            @(negedge clk); i_switch_req = 1'b1; i_switch_to = tgt;
            @(negedge clk); i_switch_req = 1'b0;
            t = 0;
            while (!done_seen && t < 400000) begin @(posedge clk); t = t + 1; end
            repeat (40) @(posedge clk);
            if (!done_seen) begin errs = errs + 1; $display("  [ERR] switch_to(%0d) TIMEOUT", tgt); end
            if (o_busy)     begin errs = errs + 1; $display("  [ERR] switch_to(%0d) left busy", tgt); end
            switch_in_progress = 0;
        end
    endtask

    task expect_pay; input [255:0] n; input [7:0] e0,e1,e2,e3,e4,e5;
        begin
            expect(n, (got[0]===e0)&&(got[1]===e1)&&(got[2]===e2)
                    &&(got[3]===e3)&&(got[4]===e4)&&(got[5]===e5));
        end
    endtask

    // 造一份"旧格式"记录：长 4+PB+1、校验和对，但头部第 3 字节的**格式位 bit3=0**
    //   （M11a17/M11a18 正是这样）⇒ 新的 hdr_ok 必须把它判成坏记录。
    task make_old; input [23:0] base; input [7:0] seqv; input [7:0] third;
        integer jj2; reg [7:0] ss;
        begin
            mem[base] = 8'h5A; mem[base+1] = 8'hA5;
            mem[base+2] = seqv; mem[base+3] = third;
            for (jj2 = 0; jj2 < PB; jj2 = jj2 + 1) mem[base+4+jj2] = 8'h99;
            ss = 0;
            for (jj2 = 0; jj2 < 4+PB; jj2 = jj2 + 1) ss = ss + mem[base+jj2];
            mem[base+4+PB] = ss;
        end
    endtask

    integer j;
    initial begin
        $display("---- tb_flash_state ----");
        for (j = 0; j < PB; j = j + 1) begin
            state_pay[j] = 8'h00; rx[j] = 8'h00; got[j] = 8'h00;
        end
        rst = 1; repeat (10) @(posedge clk);
        @(negedge clk) rst = 0;

        // ================================================================
        // [1] 全新板子 ⇒ 没读到，而且一个字节都不许写
        // ================================================================
        repeat (4000) @(posedge clk);
        expect("[1] blank flash -> NOT loaded", o_loaded == 1'b0);
        expect("[1] blank flash -> NO write",   !rec_valid(24'h000000) && !rec_valid(24'h001000));
        expect("[1] blank flash -> NO archive", !rec_valid(ARC_BASE));
        expect("[1] and it must NOT hang",      o_busy == 1'b0);
        if (errs == 0) $display("  test [1] (blank flash: not loaded, nothing written): OK");

        // ================================================================
        // [2][3] 改一次 ⇒ 写下来；掉电重来 ⇒ 整份 payload 读回来
        // ================================================================
        change_to(8'h11,8'h22,8'h33,8'h44,8'h55,8'h01);
        expect("[2] a record exists after a change", rec_valid(24'h001000) || rec_valid(24'h000000));
        power_cycle;
        expect("[3] loaded after power cycle", o_loaded == 1'b1);
        expect("[3] payload byte0 came back", got[0] === 8'h11);
        expect("[3] payload byte5 came back", got[5] === 8'h01);
        expect("[3] header set = 0 (folder RES1)", o_set === 3'd0);
        if (errs == 0) $display("  test [2][3] (save once -> power cycle -> whole payload back): OK");

        // ================================================================
        // [3b] ★ [M11a19] SAVE ALL 总闸位：写进记录头、掉电读回来
        // ================================================================
        expect("[3b] master defaults ON", o_save_all === 1'b1);
        i_save_all = 1'b0;
        change_to(8'h13,8'h13,8'h13,8'h13,8'h13,8'h01);
        power_cycle;
        expect("[3b] master OFF came back from the header", o_save_all === 1'b0);
        i_save_all = 1'b1;
        change_to(8'h14,8'h14,8'h14,8'h14,8'h14,8'h01);
        power_cycle;
        expect("[3b] master ON came back from the header", o_save_all === 1'b1);
        if (errs == 0) $display("  test [3b] (SAVE ALL master bit survives power cycle): OK");

        // ================================================================
        // [4] 再改 ⇒ 轮换到另一槽；两槽都有效 ⇒ 取序号新的
        // ================================================================
        begin : t4
            reg [23:0] before;
            before = rec_valid(24'h001000) ? 24'h001000 : 24'h000000;
            change_to(8'h77,8'h77,8'h77,8'h77,8'h77,8'h01);
            expect("[4] the OTHER slot now holds the new value",
                   (before == 24'h001000) ? rec_valid(24'h000000) : rec_valid(24'h001000));
            power_cycle;
            expect("[4] the NEW value comes back", got[0] === 8'h77);
        end
        if (errs == 0) $display("  test [4] (rotation + newest seq wins): OK");

        // ================================================================
        // [5] 把一份的正文弄坏 ⇒ 另一份仍可读回
        // ================================================================
        mem[24'h001000 + 4 + PB] = mem[24'h001000 + 4 + PB] ^ 8'h01;
        power_cycle;
        expect("[5] still loaded when one slot's payload is corrupt", o_loaded == 1'b1);
        if (errs == 0) $display("  test [5] (one slot corrupt -> the other still works): OK");

        // ================================================================
        // [6] 两份都坏 ⇒ loaded=0、rec_bad 一拍、不挂死
        // ================================================================
        mem[24'h000000 + 4 + PB] = mem[24'h000000 + 4 + PB] ^ 8'h01;
        bad_seen = 1'b0;
        power_cycle;
        expect("[6] both slots corrupt -> NOT loaded", o_loaded == 1'b0);
        expect("[6] and o_rec_bad fired", bad_seen == 1'b1);
        expect("[6] and it must NOT hang", o_busy == 1'b0);
        if (errs == 0) $display("  test [6] (both slots corrupt -> defaults, no hang): OK");

        // ================================================================
        // [7] 连改 4 次（每个槽都被写第二遍）⇒ 咬"写之前必须先擦"
        // ================================================================
        begin : t7
            integer jj;
            for (jj = 0; jj < 4; jj = jj + 1) begin
                change_to(8'hA0 + jj[7:0], 8'h00,8'h00,8'h00,8'h00,8'h01);
            end
            power_cycle;
            expect("[7] after 4 more changes the LAST value comes back", got[0] === 8'hA3);
            expect("[7] and it is loaded", o_loaded == 1'b1);
        end
        if (errs == 0) $display("  test [7] (write a slot TWICE -> must erase first): OK");

        // ================================================================
        // [8] ★ 切到**空文件夹 2**：旧状态归档 / 目标回默认 / 活动记录换号
        // ================================================================
        $display("  [8] switch to an EMPTY folder -> archive current, default target");
        change_to(8'hC1,8'hC2,8'hC3,8'hC4,8'hC5,8'h01);   // 当前文件夹 0 的状态
        power_cycle;                                       // 让 act_set 从记录里恢复 = 0
        expect("[8] booted into folder 0", o_set === 3'd0);
        switch_to(3'd2);
        expect("[8] o_rec_bad fired (target has no archive)", bad_seen === 1'b1);
        expect("[8] current folder archived", rec_valid(ARC_BASE) && (rec_set(ARC_BASE) === 3'd0));
        expect("[8] archive holds the CURRENT state",
               (rec_pay(ARC_BASE,0)===8'hC1) && (rec_pay(ARC_BASE,5)===8'h01));
        expect("[8] activity record now says folder 2",
               (rec_valid(24'h000000) && rec_set(24'h000000)===3'd2)
               || (rec_valid(24'h001000) && rec_set(24'h001000)===3'd2));
        power_cycle;
        expect("[8] after reboot: loaded, folder 2", (o_loaded===1'b1) && (o_set===3'd2));
        expect_pay("[8] new folder starts from DEFAULTS",
                   8'hE0,8'hE1,8'hE2,8'hE3,8'hE4,8'hE5);
        if (errs == 0) $display("  test [8] (empty folder: archive + defaults + header set): OK");

        // ================================================================
        // [9] ★ 文件夹 2 改成 B ⇒ 切到空文件夹 5 ⇒ 再切回 2 ⇒ B 原样回来
        // ================================================================
        $display("  [9] leave and come back -> the folder's own state returns");
        change_to(8'hB1,8'hB2,8'hB3,8'hB4,8'hB5,8'h02);   // 文件夹 2 = B
        switch_to(3'd5);                                   // 2 -> 5（空）
        power_cycle;
        expect("[9] now in folder 5", (o_loaded===1'b1) && (o_set===3'd5));
        expect("[9] folder 2's archive was taken on the way out",
               rec_valid(ARC_BASE + 24'h2000) && rec_set(ARC_BASE + 24'h2000)===3'd2
               && rec_pay(ARC_BASE + 24'h2000,0)===8'hB1);
        switch_to(3'd2);                                   // 5 -> 2（有存档）
        power_cycle;
        expect("[9] back in folder 2", (o_loaded===1'b1) && (o_set===3'd2));
        expect_pay("[9] folder 2's payload came back unchanged",
                   8'hB1,8'hB2,8'hB3,8'hB4,8'hB5,8'h02);
        if (errs == 0) $display("  test [9] (switch away and back -> own state): OK");

        // ================================================================
        // [10] ★★ **文件夹彼此独立**：0 还是 C、2 还是 B、5 还是默认
        // ================================================================
        $display("  [10] folders are independent (0=C, 2=B, 5=defaults)");
        expect("[10] folder 0 archive untouched", rec_valid(ARC_BASE)
               && rec_pay(ARC_BASE,0)===8'hC1);
        expect("[10] folder 2 archive untouched", rec_valid(ARC_BASE + 24'h2000)
               && rec_pay(ARC_BASE + 24'h2000,0)===8'hB1);
        expect("[10] folder 5 archive = defaults", rec_valid(ARC_BASE + 24'h5000)
               && rec_pay(ARC_BASE + 24'h5000,0)===8'hE0
               && rec_set(ARC_BASE + 24'h5000)===3'd5);
        if (errs == 0) $display("  test [10] (each folder keeps its own state): OK");

        // ================================================================
        // [11] ★ [M11a19] **旧格式记录必须被拒**（头部的格式位）
        //   记录长度没变（4+67+1），只靠校验和区分不了 M11a17/M11a18 的记录；
        //   新的 hdr_ok 要求第 3 字节 bit3=1。造两份"校验和对、格式位=0"的记录。
        // ================================================================
        $display("  [11] old-format records must be rejected (header format bit)");
        @(negedge clk);
        make_old(24'h000000, 8'h40, 8'h20);   // set=1, save_all=0, format=0
        make_old(24'h001000, 8'h41, 8'h20);
        bad_seen = 1'b0;
        power_cycle;
        expect("[11] old-format record -> NOT loaded", o_loaded === 1'b0);
        expect("[11] master falls back to ON", o_save_all === 1'b1);
        expect("[11] and it must NOT hang", o_busy === 1'b0);
        if (errs == 0) $display("  test [11] (old record without the format bit is rejected): OK");

        $display("");
        if (errs == 0) $display("tb_flash_state : PASS");
        else           $display("tb_flash_state : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #200_000_000;
        $display("tb_flash_state : FAIL (timeout)");
        $finish;
    end

endmodule
