// ============================================================================
//  tb_spi_flash.v —— [M11a-1] 用户 SPI Flash 控制器的判据
//
//  【判什么】`media/spi_flash.v` 能不能按 W25Q64 的规矩把命令发对、把数据收对。
//
//  【★★ 对面是"讲规矩的真货"，不是"什么都答应"的假货】★★
//    项目里的头号坑就是"tb 把对接的模块换成假货 ⇒ 全绿、板上不过"。
//    所以这里写的是一个**真的 W25Q64 行为模型**，而且**故意把真器件的怪脾气写进去**：
//      · **JEDEC ID 是真的**（EF 40 17），不是随便回三个字节
//      · **不跨页**：一页 256 字节，写满一页后**在页内回绕**（真器件就是这样）—— 判据 [4] 咬这个
//      · **写使能（WEL）是真锁存**，而且**只在 CS 上升沿才认 0x06** —— 判据 [3] 咬这个
//        （DUT 若忘了在 WREN 之后抬 CS，页编程就会**静默失败** ⇒ [3] 直接抓）
//      · **BUSY 位真的会挂住**，PP/SE 之后不干完不落
//      · **PP / SE 之后 WEL 自动清零**（真器件如此）
//      · **CS 是事务边界**：SCK 有边沿时 CS 必须是低 —— 判据 [8] 全局盯着
//
//  【跑法】`bash sim/run_sim.sh`（已在里面登记）
//    额外档位：`+STUCK` ⇒ 让 BUSY **永远不落**，验"超时兜底不挂死"（判据 [7]）
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_spi_flash;

    localparam integer MEM_BYTES = 65536;   // 仿真用 64KB（真器件 8MB；容量不参与任何判据）

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #10 clk = ~clk;                  // 50MHz

    // ---------------- DUT ----------------
    reg         i_req   = 1'b0;
    reg  [1:0]  i_cmd   = 2'd0;
    reg  [23:0] i_addr  = 24'd0;
    reg  [15:0] i_len   = 16'd0;
    wire        o_busy, o_done, o_err, o_vld, o_wrdy;
    wire [7:0]  o_data;
    reg         i_wvld  = 1'b0;
    reg  [7:0]  i_wdata = 8'h00;
    wire        o_cs_n, o_sck, o_mosi, o_hold_n, o_wp_n;
    wire        flash_miso;

    spi_flash #(.CLK_FREQ_HZ(50_000_000), .SCK_HZ(6_250_000), .POLL_MS(1), .POLL_TO(2000)) dut (
        .clk(clk), .rst(rst),
        .i_req(i_req), .i_cmd(i_cmd), .i_addr(i_addr), .i_len(i_len),
        .o_busy(o_busy), .o_done(o_done), .o_err(o_err),
        .o_vld(o_vld), .o_data(o_data),
        .i_wvld(i_wvld), .i_wdata(i_wdata), .o_wrdy(o_wrdy),
        .o_cs_n(o_cs_n), .o_sck(o_sck), .o_mosi(o_mosi), .i_miso(flash_miso),
        .o_hold_n(o_hold_n), .o_wp_n(o_wp_n)
    );

    // ========================================================================
    //  W25Q64 行为模型
    // ========================================================================
    reg  [7:0]  mem [0:MEM_BYTES-1];
    reg  [7:0]  sr  = 8'h00;            // bit0 = BUSY，bit1 = WEL
    reg         wel = 1'b0;
    integer     stuck_busy = 0;
    integer     busy_left  = 0;

    reg  [7:0]  rx_sh = 8'h00;
    reg  [7:0]  tx_sh = 8'h00;
    reg  [7:0]  tx_next = 8'h00;   // 下一个要吐的字节
    reg         tx_load = 1'b0;    // ★ 装载动作放在**下降沿**（见下）
    reg  [2:0]  bitn  = 3'd0;
    reg  [7:0]  op    = 8'h00;
    reg  [24:0] base  = 25'd0;          // 数据阶段地址基准
    reg  [2:0]  ph    = 3'd0;           // 0=收 opcode 1=收地址 2=数据阶段
    reg  [1:0]  acnt  = 2'd0;
    reg  [15:0] pdcnt = 16'd0;
    integer     k;
    integer     se_i;

    wire [7:0] rx_full = {rx_sh[6:0], o_mosi};

    initial begin
        for (k = 0; k < MEM_BYTES; k = k + 1) mem[k] = 8'hFF;
        if ($test$plusargs("STUCK")) stuck_busy = 1;
    end

    always @(posedge clk) if (busy_left > 0 && !stuck_busy) busy_left <= busy_left - 1;
    always @(*) sr[0] = (busy_left > 0) || (stuck_busy != 0);
    always @(*) sr[1] = wel;

    // ---- CS 下降沿：新事务开始 ----
    always @(negedge o_cs_n) begin
        bitn  = 3'd0;  ph    = 3'd0;  acnt  = 2'd0;
        pdcnt = 16'd0; rx_sh = 8'h00; tx_sh = 8'h00;
        tx_next = 8'h00; tx_load = 1'b0;
    end

    // ---- CS 上升沿：WREN 在这里才生效；PP / SE 在这里开工 ----
    always @(posedge o_cs_n) begin
        if (op == 8'h06) wel = 1'b1;                       // ★ 写使能只在 CS 抬升时锁存
        if (op == 8'h02 && ph == 3'd2) begin               // 页编程
            if (wel) busy_left = 200;                      // 真器件典型 0.7ms；仿真缩到 200 拍
            wel = 1'b0;                                    // 真器件：PP 后 WEL 自动清零
        end
        if (op == 8'h20 && ph == 3'd2) begin               // 扇区擦
            if (wel) begin
                busy_left = 400;
                for (se_i = 0; se_i < 4096; se_i = se_i + 1)
                    mem[((base & ~25'hFFF) + se_i) & (MEM_BYTES-1)] = 8'hFF;
            end
            wel = 1'b0;
        end
    end

    // ---- SCK 上升沿：采样 MOSI；一个字节到齐就在这儿解码 *并准备下一字节* ----
    always @(posedge o_sck) begin
        if (!o_cs_n) begin
            rx_sh <= {rx_sh[6:0], o_mosi};
            if (bitn == 3'd7) begin
                bitn <= 3'd0;
                if (ph == 3'd0) begin                      // ---- 收到操作码 ----
                    op <= rx_full;
                    case (rx_full)
                    8'h9F: begin ph <= 3'd2; pdcnt <= 16'd0; tx_next <= 8'hEF;  tx_load <= 1'b1; end
                    8'h05: begin ph <= 3'd2; tx_next <= sr;     tx_load <= 1'b1; end
                    8'h06: begin ph <= 3'd2; end
                    8'h03,
                    8'h02,
                    8'h20: begin ph <= 3'd1; acnt <= 2'd0; base[23:0] <= 24'd0; end
                    default: begin ph <= 3'd2; tx_next <= 8'h00; tx_load <= 1'b1; end
                    endcase
                end else if (ph == 3'd1) begin             // ---- 收地址（3 字节，大端）----
                    base[23:0] <= {base[15:0], rx_full};
                    acnt <= acnt + 2'd1;
                    if (acnt == 2'd2) begin
                        ph    <= 3'd2;
                        pdcnt <= 16'd0;
                        // ★ 注意：base 是**非阻塞**赋值，这一拍它还没含刚收到的 a0 ⇒
                        //   必须用 {base[15:0], rx_full} 自己拼出完整地址（漏了会读错地方）
                        if (op == 8'h03) begin
                            tx_next <= mem[{base[15:0], rx_full} & (MEM_BYTES-1)];
                            tx_load <= 1'b1;
                        end
                    end
                end else begin                             // ---- 数据阶段 ----
                    if (op == 8'h03) begin                 // 读：接着吐下一个字节
                        tx_next <= mem[(base[15:0] + pdcnt + 16'd1) & (MEM_BYTES-1)];
                        tx_load <= 1'b1;
                        pdcnt <= pdcnt + 16'd1;
                    end else if (op == 8'h9F) begin        // ID：EF → 40 → 17
                        tx_next <= (pdcnt == 16'd0) ? 8'h40 :
                                   (pdcnt == 16'd1) ? 8'h17 : 8'h00;
                        tx_load <= 1'b1;
                        pdcnt <= pdcnt + 16'd1;
                    end else if (op == 8'h05) begin
                        tx_next <= sr;     tx_load <= 1'b1;
                    end else if (op == 8'h02) begin        // 页编程：★ 页内回绕，绝不跨页
                        if (wel) begin
                            mem[((base[15:0] & 16'hFF00) | ((base[7:0] + pdcnt[7:0]) & 8'hFF)) & (MEM_BYTES-1)] <= rx_full;
                        end
                        pdcnt <= pdcnt + 16'd1;
                    end
                    // ⚠ 页内回绕是靠 base[15:0] + pdcnt[7:0] 只进 8 位实现的：
                    //   pdcnt[7:0] 溢出时自然回到本页开头（(base & ~0xFF) 不变）
                end
            end else begin
                bitn <= bitn + 3'd1;
            end
        end
    end

    // ---- SCK 下降沿：把下一位推出去（模式 0：从机在下降沿换数据）----
    // ★★ 装载必须在**下降沿**做：
    //   一个字节有 16 个 SCK 边沿（8 升 8 降）；第 8 个**升沿**采到末位、解码完，
    //   紧跟的**第 8 个降沿**才是"准备下一字节首位"的那一拍。
    //   若在升沿就装载 ⇒ 这个降沿会把新字节**多移一位**（EF 变 DE）—— 踩过。
    always @(negedge o_sck) begin
        if (!o_cs_n) begin
            if (tx_load) begin tx_sh <= tx_next; tx_load <= 1'b0; end
            else               tx_sh <= {tx_sh[6:0], 1'b0};
        end
    end

    assign flash_miso = o_cs_n ? 1'bz : tx_sh[7];

    // ==== 临时调试探针 ====
    always @(posedge o_sck) if (!o_cs_n && !rst)
        $display("  DBG rise: mosi=%b miso=%b bitn=%0d ph=%0d tx=%02x", o_mosi, flash_miso, bitn, ph, tx_sh);


    // ========================================================================
    //  判据
    // ========================================================================
    integer errs  = 0;
    reg [7:0] cap [0:4095];
    integer   ncap  = 0;
    integer   cs_bad = 0;

    always @(posedge clk) if (!rst && o_vld) begin
        if (ncap < 4096) cap[ncap] = o_data;
        ncap = ncap + 1;
    end
    // 总线纪律：SCK 有边沿时 CS 必须是低
    always @(posedge o_sck) if (!rst && o_cs_n) cs_bad = cs_bad + 1;

    task expect;
        input [511:0] name;
        input        cond;
        begin
            if (!cond) begin
                errs = errs + 1;
                $display("  [ERR] %0s", name);
            end
        end
    endtask

    task wait_done;
        begin
            while (!o_done) @(posedge clk);
            @(posedge clk);
            // ★ 事务必须**干干净净地收工**：任何一次超时/ID 异常都算错。
            //   这条判据的意义：光对"数据对不对"是不够的 —— 比如"轮询时 CS 没重新拉低"
            //   那种 bug，数据照样写对、读回也对，但每笔事务都会悄悄走到超时。
            if (!stuck_busy && o_err) begin
                errs = errs + 1;
                $display("  [ERR] a transaction ended with o_err (timeout / bad ID)");
            end
        end
    endtask

    task do_id;
        begin
            $display("  >> ID");
            ncap = 0;
            @(negedge clk); i_cmd = 2'd0; i_req = 1'b1; i_addr = 24'd0; i_len = 16'd0;
            @(negedge clk); i_req = 1'b0;
            wait_done;
        end
    endtask

    task do_se;
        input [23:0] a;
        begin
            $display("  >> SE   @%06x", a);
            @(negedge clk); i_cmd = 2'd3; i_req = 1'b1; i_addr = a; i_len = 16'd0;
            @(negedge clk); i_req = 1'b0;
            wait_done;
        end
    endtask

    task do_pp;                     // 写 len+1 字节，第 n 个字节 = pat+n
        input [23:0] a;
        input [15:0] len;
        input [7:0]  pat;
        integer n;
        begin
            $display("  >> PP   @%06x len=%0d pat=%0d", a, len, pat);
            n = 0;
            @(negedge clk);
            i_cmd = 2'd2; i_req = 1'b1; i_addr = a; i_len = len;
            i_wdata = pat; i_wvld = 1'b1;
            @(negedge clk); i_req = 1'b0;
            while (n <= len) begin
                @(negedge clk);
                if (o_wrdy) begin
                    n = n + 1;
                    i_wdata = pat + n[7:0];
                    if (n > len) i_wvld = 1'b0;
                end
            end
            i_wvld = 1'b0;
            wait_done;
        end
    endtask

    task do_read;
        input [23:0] a;
        input [15:0] len;
        begin
            $display("  >> READ @%06x len=%0d", a, len);
            ncap = 0;
            @(negedge clk); i_cmd = 2'd1; i_req = 1'b1; i_addr = a; i_len = len;
            @(negedge clk); i_req = 1'b0;
            wait_done;
        end
    endtask

    integer i, ok;

    initial begin
        $display("---- tb_spi_flash ----");
        rst = 1'b1; repeat (20) @(posedge clk);
        @(negedge clk) rst = 1'b0; repeat (10) @(posedge clk);

        // [1] 读 JEDEC ID
        do_id;
        expect("ID: no error",        o_err == 1'b0);
        expect("ID: 3 bytes",         ncap == 3);
        if (ncap == 3) begin
            expect("ID[0] == EF",     cap[0] == 8'hEF);
            expect("ID[1] == 40",     cap[1] == 8'h40);
            expect("ID[2] == 17",     cap[2] == 8'h17);
        end
        if (errs == 0) $display("  test [1] (JEDEC ID = EF 40 17): OK");

        // [2] 扇区擦 ⇒ 全 FF（先写脏，证明擦真起作用）
        ok = errs;
        mem[16'h0100] = 8'hAA; mem[16'h01FF] = 8'h55;
        do_se(24'h000100);
        do_read(24'h000100, 16'd15);
        expect("SE: 16 bytes back",                ncap == 16);
        begin : t2
            integer allff; allff = 1;
            for (i = 0; i < 16 && i < ncap; i = i + 1)
                if (cap[i] !== 8'hFF) allff = 0;
            expect("SE: erased 16 bytes are all FF", allff == 1);
        end
        if (errs == ok) $display("  test [2] (sector erase -> all FF): OK");

        // [3] 页编程 ⇒ 逐字节读回一致（同时咬"WREN 之后 CS 必须抬一次"）
        ok = errs;
        do_pp(24'h000200, 16'd15, 8'd100);
        do_read(24'h000200, 16'd15);
        expect("PP: 16 bytes back",       ncap == 16);
        begin : t3
            integer same; same = 1;
            for (i = 0; i < 16 && i < ncap; i = i + 1)
                if (cap[i] !== ((100 + i) & 8'hFF)) same = 0;
            expect("PP: programmed bytes read back identical", same == 1);
        end
        if (errs == ok) $display("  test [3] (page program -> read back identical): OK");

        // [4] ★ 页内回绕：从页内偏移 250 起写 16 字节
        ok = errs;
        do_se(24'h000300);
        do_pp(24'h0002FA, 16'd15, 8'd20);       // 页 = 0x200，页内偏移 250..255 → 回绕到 0..
        do_read(24'h0002FA, 16'd5);
        begin : t4a
            integer w1; w1 = 1;
            for (i = 0; i < 6 && i < ncap; i = i + 1)
                if (cap[i] !== ((20 + i) & 8'hFF)) w1 = 0;
            expect("WRAP: page-tail 6 bytes correct", w1 == 1);
        end
        do_read(24'h000200, 16'd9);
        begin : t4b
            integer w2; w2 = 1;
            for (i = 0; i < 10 && i < ncap; i = i + 1)
                if (cap[i] !== ((26 + i) & 8'hFF)) w2 = 0;
            expect("WRAP: overflowed bytes wrapped INSIDE the page (26..35)", w2 == 1);
        end
        do_read(24'h000300, 16'd0);
        expect("WRAP: next page untouched", cap[0] === 8'hFF);
        if (errs == ok) $display("  test [4] (page program wraps inside its own page): OK");

        // [5] 扇区擦只影响自己那 4KB
        ok = errs;
        do_pp(24'h001500, 16'd3, 8'd7);
        do_se(24'h000100);
        do_read(24'h001500, 16'd0);
        expect("SCOPE: erasing a neighbour sector must not touch 0x1500", cap[0] === 8'h07);
        if (errs == ok) $display("  test [5] (erase touches only its own 4KB): OK");

        // [6] 长读：跨 256 字节页边界连续读 300 字节（真器件 0x03 是**连续**读，不跨页回绕）
        ok = errs;
        do_se(24'h001000);
        do_pp(24'h001000, 16'd255, 8'd200);     // 写满第一页
        do_pp(24'h001100, 16'd63,  8'd10);      // 再写第二页开头 64 字节
        do_read(24'h0010F0, 16'd255);           // 从第一页尾读 256 字节
        expect("LONG: 256 bytes back", ncap == 256);
        begin : t6
            integer g; integer e; g = 1;
            // 0x10F0..0x10FF = 第一页尾（200+240.. = 184..199）
            // 0x1100..0x113F = 第二页头（10..73）      ← ★ **跨页那 16 个字节必须接得上、不许回绕**
            // 0x1140 往后没写过 ⇒ 必须是 FF
            for (i = 0; i < 80 && i < ncap; i = i + 1) begin
                e = (i < 16) ? ((200 + 240 + i) & 8'hFF) : (10 + (i - 16));
                if (cap[i] !== e[7:0]) g = 0;
            end
            for (i = 80; i < 256 && i < ncap; i = i + 1)
                if (cap[i] !== 8'hFF) g = 0;
            expect("LONG: 0x03 read runs ACROSS the page boundary without wrapping", g == 1);
            if (g == 0) begin
                for (i = 0; i < 256; i = i + 1)
                    $display("     LONG cap[%0d]=%02x", i, cap[i]);
            end
        end
        if (errs == ok) $display("  test [6] (continuous read across page boundary): OK");

        // [7] ★ 超时兜底（只在 +STUCK 档有意义）
        if (stuck_busy) begin
            ok = errs;
            do_se(24'h000500);
            expect("STUCK: BUSY never falls -> o_err must be raised", o_err == 1'b1);
            // 能走到这里就说明没挂死（wait_done 已经返回）
            if (errs == ok) $display("  test [7] (stuck BUSY -> error, no hang): OK");
        end else begin
            $display("  test [7] (SKIP: needs +STUCK)");
        end

        // [8] 总线纪律
        expect("CS: SCK edges while CS high", cs_bad == 0);
        if (cs_bad == 0) $display("  test [8] (CS held low across every command): OK");

        $display("");
        if (errs == 0) $display("tb_spi_flash : PASS");
        else           $display("tb_spi_flash : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #400_000_000;
        $display("tb_spi_flash : FAIL (timeout)");
        $finish;
    end

endmodule
