// ============================================================================
//  tb_flash_integ.v —— [M11a5] **集成判据**：`flash_state` + **真的 `spi_flash`** + W25Q64 模型
//
//  【为什么要有它】
//    · `tb_flash_state` 挂的是**存储语义桩**（擦=FF、只能 1→0）
//    · `tb_spi_flash` 挂的是**真 W25Q64 行为模型**，但上层是手写的激励
//    ⇒ **这两半接在一起时的缝**必须单独验：字节流长度 / 握手相位 / 表头读 /
//      整条记录读回 / 掉电重来。
//    ★ 2026-10-17 就是这条判据抓到了两处真问题：
//      ① `byte_at()` 在连续赋值里读 `i_wdata`，ModelSim 敏感表不认 ⇒ 字节晚一拍
//      ② 本 tb 自己的 W25Q64 模型在**升沿**装载 MISO ⇒ 每字节多移一位（5A→B4）
//
//  【判什么】
//    ① 空片 ⇒ 不加载、一个字节都不写
//    ② 改一次 ⇒ 记录落盘（magic/序号/校验和都对）
//    ③ **掉电重来 ⇒ 66 个 payload 字节逐个对**（这就是"断电记忆"本身）
//    ④ 只改中间一个字节 ⇒ 重启后整条都对（证明不是只读了表头）
//    ⑤ `busy_seen = 1` ⇒ **芯片真的接受了擦/写**（不是假握手）
// ============================================================================
`timescale 1ns/1ps

module tb_flash_integ;

    localparam integer MEM = 16384;
    localparam integer PB  = 100;           // 与正式工程一致（top 的 ST_PAY_BYTES；[M11a22] 67→100）

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;                  // 50MHz

    // ---- DUT1: flash_state ----
    reg         i_change = 1'b0;
    wire        o_loaded, o_busy, o_boot_done, o_wr_done;
    wire [3:0]  o_dbg;
    wire [27:0] o_diag;
    wire [7:0]  o_pay_idx;
    reg  [7:0]  i_pay_byte;
    wire [7:0]  o_rx_idx, o_rx_byte;
    wire        o_rx_vld, o_rec_ok, o_rec_bad;
    wire        st_req, st_wvld, st_wrdy;
    wire [1:0]  st_cmd;
    wire [23:0] st_addr;
    wire [15:0] st_len;
    wire [7:0]  st_wdata;

    // ---- DUT2: 真的 spi_flash ----
    wire        fl_req, fl_done, fl_err, fl_vld, fl_wrdy, fl_busy;
    wire [7:0]  fl_data;
    wire [1:0]  fl_cmd;
    wire [23:0] fl_addr;
    wire [15:0] fl_len;
    wire [7:0]  fl_wdata;
    wire [3:0]  fl_dbg_st;
    wire        fl_cs_n, fl_sck, fl_mosi, fl_miso, fl_hold, fl_wp;

    reg [7:0]   pay [0:PB-1];
    reg [7:0]   rx  [0:PB-1];
    reg [7:0]   got [0:PB-1];
    integer     bi;

    always @(*) i_pay_byte = pay[o_pay_idx];
    always @(posedge clk) begin
        if (o_rx_vld) rx[o_rx_idx] <= o_rx_byte;
        if (o_rec_ok)
            for (bi = 0; bi < PB; bi = bi + 1) got[bi] <= rx[bi];
    end

    // ★ 直连（没有 top 里那层 mux）—— 先把"两半能不能合作"验清楚
    flash_state #(.CLK_FREQ_HZ(50_000_000), .SETTLE_MS(1), .BOOT_DELAY_MS(0),
                  .A_BASE(24'h000000), .B_BASE(24'h002000), .PAY_BYTES(PB)) dut_fs (
        .clk(clk), .rst(rst),
        .i_change(i_change),
        .i_force(1'b0),
        .i_save_all(1'b1),                      // ★ [M11a19] 总闸（本条判据不测它）
        // ★ [M11a17] 本条判据不测切换（那条在 tb_flash_state [8..10]）；接死，别留 z
        .i_switch_req(1'b0), .i_switch_to(3'd0),
        .o_loaded(o_loaded), .o_boot_done(o_boot_done), .o_busy(o_busy), .o_dbg(o_dbg), .o_diag(o_diag), .o_wr_done(o_wr_done),
        .o_pay_idx(o_pay_idx), .i_pay_byte(i_pay_byte),
        .o_rx_idx(o_rx_idx), .o_rx_vld(o_rx_vld), .o_rx_byte(o_rx_byte),
        .o_rec_ok(o_rec_ok), .o_rec_bad(o_rec_bad),
        .o_req(st_req), .o_cmd(st_cmd), .o_addr(st_addr), .o_len(st_len),
        .i_fl_busy(fl_busy), .i_fl_done(fl_done), .i_fl_err(fl_err), .i_fl_st(fl_dbg_st),
        .i_vld(fl_vld), .i_data(fl_data),
        .o_wvld(st_wvld), .o_wdata(st_wdata), .i_wrdy(fl_wrdy)
    );

    spi_flash #(.CLK_FREQ_HZ(50_000_000), .SCK_HZ(6_250_000), .POLL_MS(1000)) dut_fl (
        .clk(clk), .rst(rst),
        .i_req(fl_req), .i_cmd(fl_cmd), .i_addr(fl_addr), .i_len(fl_len),
        .o_busy(fl_busy), .o_done(fl_done), .o_err(fl_err),
        .o_vld(fl_vld), .o_data(fl_data),
        .i_wvld(st_wvld), .i_wdata(st_wdata), .o_wrdy(fl_wrdy), .o_dbg_st(fl_dbg_st),
        .o_cs_n(fl_cs_n), .o_sck(fl_sck), .o_mosi(fl_mosi), .i_miso(fl_miso),
        .o_hold_n(fl_hold), .o_wp_n(fl_wp)
    );
    assign fl_req = st_req; assign fl_cmd = st_cmd;
    assign fl_addr = st_addr; assign fl_len = st_len;

    // ========================================================================
    //  W25Q64 行为模型（真货：页内回绕 / 擦=FF / BUSY 会挂）
    // ========================================================================
    reg  [7:0] mem [0:MEM-1];
    reg  [7:0] sr = 0;
    reg        wel = 0;
    integer    busy_left = 0;
    reg  [7:0] rx_sh = 0, tx_sh = 0;
    reg  [7:0] tx_next = 0;
    reg        tx_load = 0;
    reg  [2:0] bitn = 0;
    reg  [7:0] op = 0;
    reg  [24:0] base = 0;
    reg  [2:0] ph = 0;
    reg  [1:0] acnt = 0;
    reg  [15:0] pdcnt = 0;
    integer k, si;
    wire [7:0] rx_full = {rx_sh[6:0], fl_mosi};

    initial for (k = 0; k < MEM; k = k + 1) mem[k] = 8'hFF;
    always @(posedge clk) if (busy_left > 0) busy_left <= busy_left - 1;
    always @(*) sr[0] = (busy_left > 0);
    always @(*) sr[1] = wel;

    always @(negedge fl_cs_n) begin
        bitn = 0; ph = 0; acnt = 0; pdcnt = 0; rx_sh = 0; tx_sh = 0;
        tx_next = 0; tx_load = 0;
    end
    always @(posedge fl_cs_n) begin
        if (op == 8'h06) wel = 1'b1;
        if (op == 8'h02 && ph == 3'd2) begin
            if (wel) busy_left = 200;
            wel = 1'b0;
        end
        if (op == 8'h20 && ph == 3'd2) begin
            if (wel) begin
                busy_left = 400;
                for (si = 0; si < 4096; si = si + 1) mem[(base & ~25'hFFF) + si[23:0]] = 8'hFF;
            end
            wel = 1'b0;
        end
    end
    always @(posedge fl_sck) if (!fl_cs_n) begin
        rx_sh <= {rx_sh[6:0], fl_mosi};
        if (bitn == 3'd7) begin
            bitn <= 3'd0;
            if (ph == 3'd0) begin
                op <= rx_full;
                case (rx_full)
                8'h9F: begin ph <= 3'd2; pdcnt <= 0; tx_next <= 8'hEF; tx_load <= 1'b1; end
                8'h05: begin ph <= 3'd2; tx_next <= sr; tx_load <= 1'b1; end
                8'h06: begin ph <= 3'd2; end
                8'h03, 8'h02, 8'h20: begin ph <= 3'd1; acnt <= 0; base <= 0; end
                default: begin ph <= 3'd2; tx_sh <= 8'h00; end
                endcase
            end else if (ph == 3'd1) begin
                base[23:0] <= {base[15:0], rx_full};
                acnt <= acnt + 2'd1;
                if (acnt == 2'd2) begin
                    ph <= 3'd2; pdcnt <= 0;
                    if (op == 8'h03) begin tx_next <= mem[{base[15:0], rx_full} & (MEM-1)]; tx_load <= 1'b1; end
                end
            end else begin
                if (op == 8'h03) begin
                    tx_next <= mem[(base[15:0] + pdcnt + 16'd1) & (MEM-1)];
                    tx_load <= 1'b1;
                    pdcnt <= pdcnt + 16'd1;
                end else if (op == 8'h9F) begin
                    tx_next <= (pdcnt == 16'd0) ? 8'h40 : (pdcnt == 16'd1) ? 8'h17 : 8'h00;
                    tx_load <= 1'b1;
                    pdcnt <= pdcnt + 16'd1;
                end else if (op == 8'h05) begin
                    tx_next <= sr; tx_load <= 1'b1;
                end else if (op == 8'h02) begin
                    if (wel) mem[((base[15:0] & 16'hFF00) | ((base[7:0] + pdcnt[7:0]) & 8'hFF)) & (MEM-1)] <= rx_full;
                    pdcnt <= pdcnt + 16'd1;
                end
            end
        end else bitn <= bitn + 3'd1;
    end
    // ---- SCK 下降沿：模式 0 —— 从机在这里换数据 ----
    // ★★ **装载也必须在这一拍做**：一个字节 16 个边沿，第 8 个升沿采到末位并解码，
    //   紧跟的第 8 个降沿才是"准备下一字节首位"的那拍。若在升沿就改 `tx_sh`，
    //   这个降沿会把新字节**多移一位**（5A→B4、FF→FE）—— tb_spi_flash 里踩过，这里又踩了一次。
    always @(negedge fl_sck) if (!fl_cs_n) begin
        if (tx_load) begin tx_sh <= tx_next; tx_load <= 1'b0; end
        else               tx_sh <= {tx_sh[6:0], 1'b0};
    end
    assign fl_miso = fl_cs_n ? 1'bz : tx_sh[7];

    // ========================================================================
    //  判据
    // ========================================================================
    integer errs = 0;
    task expect; input [255:0] n; input c; begin
        if (!c) begin errs = errs + 1; $display("  [ERR] %0s", n); end
    end endtask

    function rec_valid; input [23:0] b; reg [7:0] s8; integer jj;
        begin
            // ★ [M11a17] 记录头 4 字节（magic/~magic/seq/文件夹号）+ PB + 校验和
            s8 = 8'd0;
            for (jj = 0; jj < 4 + PB; jj = jj + 1) s8 = s8 + mem[b + jj];
            rec_valid = (mem[b] == 8'h5A) && (mem[b+1] == 8'hA5) && (mem[b+4+PB] == s8);
        end
    endfunction

    task power_cycle; begin
        rst = 1; repeat (6) @(posedge clk); @(negedge clk) rst = 0;
        repeat (60000) @(posedge clk);
    end endtask

    task do_change; integer t; begin
        @(negedge clk); i_change = 1'b1; @(negedge clk); i_change = 1'b0;
        repeat (52000) @(posedge clk);
        t = 0; while (o_busy && t < 400000) begin @(posedge clk); t = t + 1; end
        repeat (200) @(posedge clk);
    end endtask

    integer j;
    reg busy_ok = 1'b0;
    initial begin
        $display("---- tb_flash_integ ----");
        for (j = 0; j < PB; j = j + 1) begin
            pay[j] = 8'h00; rx[j] = 8'h00; got[j] = 8'h00;
        end
        rst = 1; repeat (10) @(posedge clk);
        @(negedge clk) rst = 0;
        repeat (10000) @(posedge clk);

        // ---- [1] 空片：不加载、一个字节都不写 ----
        expect("[1] blank -> NOT loaded", o_loaded == 1'b0);
        expect("[1] blank -> nothing written", !rec_valid(24'h000000) && !rec_valid(24'h002000));
        if (errs == 0) $display("  test [1] (blank flash: not loaded, nothing written): OK");

        // ---- [2] 改一次 ⇒ 落盘（★ 顺便记下这一笔写"芯片忙过没有"）----
        for (j = 0; j < PB; j = j + 1) pay[j] = j[7:0] ^ 8'hA5;
        do_change;
        busy_ok = fl_dbg_st[3];          // ⚠ 必须**写完之后立刻**取：下一次 i_req（读）会清零
        expect("[2] a valid record landed", rec_valid(24'h000000) || rec_valid(24'h002000));
        if (errs == 0) $display("  test [2] (one change -> record lands): OK");

        // ---- [3] 掉电重来 ⇒ 66 个字节逐个对 ----
        power_cycle;
        expect("[3] loaded after power cycle", o_loaded == 1'b1);
        for (j = 0; j < PB; j = j + 1)
            expect("[3] payload byte mismatch", got[j] === (j[7:0] ^ 8'hA5));
        if (errs == 0) $display("  test [3] (power cycle -> all %0d payload bytes back): OK", PB);

        // ---- [4] 只改中间一个字节 ⇒ 重启后整条都对 ----
        @(negedge clk); pay[33] = 8'h3C;
        do_change;
        power_cycle;
        for (j = 0; j < PB; j = j + 1)
            expect("[4] payload byte mismatch after 1-byte change",
                   got[j] === ((j == 33) ? 8'h3C : (j[7:0] ^ 8'hA5)));
        if (errs == 0) $display("  test [4] (single-byte change -> whole record re-read): OK");

        // ---- [5] 芯片真的接受了擦/写（busy_seen）----
        expect("[5] chip actually accepted the erase/program (busy_seen)", busy_ok == 1'b1);
        if (errs == 0) $display("  test [5] (chip really busy -> write accepted): OK");

        $display("");
        if (errs == 0) $display("tb_flash_integ : PASS");
        else           $display("tb_flash_integ : FAIL (%0d errors)", errs);
        $finish;
    end

    initial begin #400_000_000; $display("tb_flash_integ : FAIL (timeout)"); $finish; end

endmodule
