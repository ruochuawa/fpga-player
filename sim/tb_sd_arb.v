// ============================================================================
//  tb_sd_arb.v —— media/sd_arb.v 的模块级仿真（ModelSim）
//
//  为什么值得单独验：这个仲裁器坐在 **M2/M3-b 验证过的磁盘通路**上，
//  而且它是"加音频"这件事里最容易把图像通路弄坏的一环。
//  在 top 里它没法仿真（top 是集成层），所以抽成模块就是为了这里能验。
//
//  【协议前提（本 tb 就是按它写的）】
//     三个请求方都发**单拍脉冲**（不是电平）—— 见 fat32_read.v "请求默认是单拍脉冲"。
//     sd_host 也是"一个脉冲读一个扇区、读完拉一拍 read_end"。
//     ⇒ 仲裁器必须**给每路排队**（忙时脉冲不能丢），这是本 tb 的头号检查项。
//
//  检查项：
//   1) 只有一路请求：按优先级服务，**响应只到那一路**（其余两路什么都收不到）
//   2) 扫描期：mc 独占；此时音频的脉冲被**排队**（不丢），扫描结束后补上
//   3) ★ 音频优先：bmp 已在读时音频插进来 ⇒ 当前扇区读完才轮到音频（粒度 = 1 扇区）
//   4) ★ 响应线**单播**：任何时刻 data_valid / read_end 只到被授权的那一路
//   5) ★ 脉冲不丢：忙的时候连打 N 个脉冲 ⇒ 事后必须服务 N 次（丢了对方就卡死）
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_sd_arb;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    reg        scan_busy = 1'b0;
    reg        mc_req = 1'b0;   reg [31:0] mc_addr  = 32'd0;
    reg        bmp_req = 1'b0;  reg [31:0] bmp_addr = 32'd0;
    reg        aud_req = 1'b0;  reg [31:0] aud_addr = 32'd0;
    reg        txt_req = 1'b0;  reg [31:0] txt_addr = 32'd0;   // [M9b]

    wire        o_req;
    wire [31:0] o_addr;
    reg         i_data_valid = 1'b0;
    reg  [7:0]  i_data = 8'd0;
    reg         i_read_end = 1'b0;

    wire mc_dv, mc_end, bmp_dv, bmp_end, aud_dv, aud_end;
    wire txt_dv, txt_end;                                      // [M9b]
    wire [2:0] owner;

    reg         card_lost = 1'b0;      // [M7-2]

    integer errs = 0;
    integer i;

    sd_arb dut (
        .clk(clk), .rst(rst), .i_scan_busy(scan_busy), .i_card_lost(card_lost),
        .i_mc_req(mc_req),   .i_mc_addr(mc_addr),
        .i_bmp_req(bmp_req), .i_bmp_addr(bmp_addr),
        .i_aud_req(aud_req), .i_aud_addr(aud_addr),
        .i_txt_req(txt_req), .i_txt_addr(txt_addr),             // [M9b]
        .o_req(o_req), .o_addr(o_addr),
        .i_data_valid(i_data_valid), .i_data(i_data), .i_read_end(i_read_end),
        .o_mc_dv(mc_dv), .o_mc_end(mc_end),
        .o_bmp_dv(bmp_dv), .o_bmp_end(bmp_end),
        .o_aud_dv(aud_dv), .o_aud_end(aud_end),
        .o_txt_dv(txt_dv), .o_txt_end(txt_end),                 // [M9b]
        .o_owner(owner)
    );

    // ---------------- 行为级 sd_host ----------------
    //   收到一拍 o_req（带地址）就"读一个扇区"：给 4 个字节、再拉一拍 read_end。
    integer rd_cnt = 0;
    reg [31:0] rd_addr_log [0:63];
    integer mc_dv_cnt, bmp_dv_cnt, aud_dv_cnt, txt_dv_cnt;      // [M9b]
    integer mc_end_cnt, bmp_end_cnt, aud_end_cnt, txt_end_cnt;

    reg [3:0] host_cnt;
    reg       host_busy;

    always @(posedge clk) begin
        if (mc_dv)  mc_dv_cnt  <= mc_dv_cnt  + 1;
        if (bmp_dv) bmp_dv_cnt <= bmp_dv_cnt + 1;
        if (aud_dv) aud_dv_cnt <= aud_dv_cnt + 1;
        if (txt_dv) txt_dv_cnt <= txt_dv_cnt + 1;               // [M9b]
        if (mc_end)  mc_end_cnt  <= mc_end_cnt  + 1;
        if (bmp_end) bmp_end_cnt <= bmp_end_cnt + 1;
        if (aud_end) aud_end_cnt <= aud_end_cnt + 1;
        if (txt_end) txt_end_cnt <= txt_end_cnt + 1;             // [M9b]
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            host_busy <= 1'b0; host_cnt <= 4'd0;
            i_data_valid <= 1'b0; i_read_end <= 1'b0;
        end else begin
            i_data_valid <= 1'b0;
            i_read_end   <= 1'b0;
            if (!host_busy) begin
                if (o_req) begin                     // 单拍脉冲：锁地址、开读
                    host_busy <= 1'b1;
                    host_cnt  <= 4'd4;
                    if (rd_cnt < 64) rd_addr_log[rd_cnt] = o_addr;
                    rd_cnt <= rd_cnt + 1;
                end
            end else if (host_cnt != 4'd0) begin
                host_cnt     <= host_cnt - 4'd1;
                i_data_valid <= 1'b1;
                i_data       <= 8'hA0 + host_cnt;
            end else begin
                host_busy  <= 1'b0;
                i_read_end <= 1'b1;                  // 本扇区读完（1 拍）
            end
        end
    end

    task idle_n; input integer n; integer q; begin
        for (q = 0; q < n; q = q + 1) @(posedge clk);
    end endtask

    // 打一个 1 拍请求脉冲
    task pulse_mc;  input [31:0] a; begin @(negedge clk); mc_addr = a;  mc_req = 1'b1; @(negedge clk); mc_req = 1'b0; end endtask
    task pulse_bmp; input [31:0] a; begin @(negedge clk); bmp_addr = a; bmp_req = 1'b1; @(negedge clk); bmp_req = 1'b0; end endtask
    task pulse_aud; input [31:0] a; begin @(negedge clk); aud_addr = a; aud_req = 1'b1; @(negedge clk); aud_req = 1'b0; end endtask
    task pulse_txt; input [31:0] a; begin @(negedge clk); txt_addr = a; txt_req = 1'b1; @(negedge clk); txt_req = 1'b0; end endtask

    initial begin
        $display("---- tb_sd_arb ----");
        mc_dv_cnt=0; bmp_dv_cnt=0; aud_dv_cnt=0; txt_dv_cnt=0;
        mc_end_cnt=0; bmp_end_cnt=0; aud_end_cnt=0; txt_end_cnt=0;
        repeat (5) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (5) @(posedge clk);

        // ============ 1) 只有 bmp：响应只到 bmp ============
        $display("  [1] only bmp requests -> bmp served, and ONLY bmp sees the response");
        rd_cnt = 0;
        mc_dv_cnt=0; bmp_dv_cnt=0; aud_dv_cnt=0; txt_dv_cnt=0;
        mc_end_cnt=0; bmp_end_cnt=0; aud_end_cnt=0; txt_end_cnt=0;
        pulse_bmp(32'h0000_1000);
        idle_n(40);
        if (rd_cnt != 1 || rd_addr_log[0] !== 32'h0000_1000) begin
            errs = errs + 1;
            $display("  [ERR] rd_cnt=%0d addr0=0x%h (exp 1 / 0x1000)", rd_cnt, rd_addr_log[0]);
        end
        if (bmp_dv_cnt == 0 || bmp_end_cnt == 0) begin
            errs = errs + 1; $display("  [ERR] bmp didn't see data/end (%0d/%0d)", bmp_dv_cnt, bmp_end_cnt);
        end
        if (mc_dv_cnt != 0 || aud_dv_cnt != 0 || txt_dv_cnt != 0 ||
            mc_end_cnt != 0 || aud_end_cnt != 0 || txt_end_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] response LEAKED: mc=%0d/%0d aud=%0d/%0d txt=%0d/%0d (exp all 0) -- must be UNICAST",
                     mc_dv_cnt, mc_end_cnt, aud_dv_cnt, aud_end_cnt, txt_dv_cnt, txt_end_cnt);
        end else $display("        1 read, bmp saw it, mc/aud/txt saw nothing  OK");

        // ============ 5) 脉冲不丢：忙的时候连打 4 个 bmp 脉冲 ============
        $display("  [5] pulses must be QUEUED, not dropped (back-to-back requests)");
        rd_cnt = 0;
        for (i = 0; i < 4; i = i + 1) pulse_bmp(32'h0000_2000 + i);   // 连打，不等服务
        idle_n(200);
        if (rd_cnt != 4) begin
            errs = errs + 1;
            $display("  [ERR] only %0d sectors served for 4 pulses (exp 4) -- a dropped pulse HANGS the requester",
                     rd_cnt);
        end else $display("        4 pulses -> 4 sector reads  OK");

        // ============ 2) 扫描期：mc 独占；音频脉冲被排队 ============
        $display("  [2] during scan mc owns the bus; audio's pulse is queued (not lost)");
        rd_cnt = 0;
        scan_busy = 1'b1;
        pulse_aud(32'h0000_4000);          // 音频先要，但扫描期不给
        pulse_mc (32'h0000_3000);          // mc 也要
        idle_n(60);
        if (rd_cnt < 1 || rd_addr_log[0] !== 32'h0000_3000) begin
            errs = errs + 1;
            $display("  [ERR] first read = 0x%h (exp 0x3000: mc must win during scan)", rd_addr_log[0]);
        end else $display("        scan: mc served first  OK");
        scan_busy = 1'b0;
        idle_n(60);
        if (rd_cnt < 2 || rd_addr_log[1] !== 32'h0000_4000) begin
            errs = errs + 1;
            $display("  [ERR] audio's queued pulse lost (rd_cnt=%0d addr1=0x%h, exp 0x4000)",
                     rd_cnt, rd_addr_log[1]);
        end else $display("        scan ended: the queued audio pulse is served  OK");

        // ============ 3) ★ 音频优先 + 粒度 = 1 扇区 ============
        $display("  [3] audio priority, 1-sector preemption granularity");
        rd_cnt = 0;
        pulse_bmp(32'h0000_5000);
        idle_n(3);                          // bmp 的扇区刚开始读
        pulse_aud(32'h0000_6000);           // 音频插进来
        idle_n(80);
        if (rd_cnt < 2) begin
            errs = errs + 1; $display("  [ERR] only %0d reads (exp 2)", rd_cnt);
        end else if (rd_addr_log[0] !== 32'h0000_5000 || rd_addr_log[1] !== 32'h0000_6000) begin
            errs = errs + 1;
            $display("  [ERR] read order 0x%h,0x%h (exp 0x5000 then 0x6000)",
                     rd_addr_log[0], rd_addr_log[1]);
        end else $display("        bmp's sector finished, then audio (granularity = 1 sector)  OK");

        // ============ 4) 单播：音频占用时 bmp/mc 收不到 ============
        $display("  [4] unicast while audio owns the bus");
        bmp_dv_cnt=0; mc_dv_cnt=0; mc_end_cnt=0; bmp_end_cnt=0; aud_dv_cnt=0;
        txt_dv_cnt=0; txt_end_cnt=0; aud_end_cnt=0;
        pulse_aud(32'h0000_7000);
        idle_n(40);
        if (aud_dv_cnt == 0) begin
            errs = errs + 1; $display("  [ERR] audio got no data");
        end
        if (bmp_dv_cnt != 0 || mc_dv_cnt != 0 || bmp_end_cnt != 0 || mc_end_cnt != 0 ||
            txt_dv_cnt != 0 || txt_end_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] leaked to bmp/mc/txt while audio owned the bus");
        end else $display("        audio saw it, bmp/mc/txt saw nothing  OK");

        // ============ 7) [M9b] 只有 txt：响应只到 txt ============
        $display("  [7] [M9b] only txt requests -> txt served, and ONLY txt sees the response");
        rd_cnt = 0;
        mc_dv_cnt=0; bmp_dv_cnt=0; aud_dv_cnt=0; txt_dv_cnt=0;
        mc_end_cnt=0; bmp_end_cnt=0; aud_end_cnt=0; txt_end_cnt=0;
        pulse_txt(32'h0000_9000);
        idle_n(40);
        if (rd_cnt != 1 || rd_addr_log[0] !== 32'h0000_9000) begin
            errs = errs + 1;
            $display("  [ERR] rd_cnt=%0d addr0=0x%h (exp 1 / 0x9000)", rd_cnt, rd_addr_log[0]);
        end
        if (txt_dv_cnt == 0 || txt_end_cnt == 0) begin
            errs = errs + 1; $display("  [ERR] txt didn't see data/end (%0d/%0d)", txt_dv_cnt, txt_end_cnt);
        end
        if (mc_dv_cnt != 0 || bmp_dv_cnt != 0 || aud_dv_cnt != 0 ||
            mc_end_cnt != 0 || bmp_end_cnt != 0 || aud_end_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] response LEAKED: mc=%0d/%0d bmp=%0d/%0d aud=%0d/%0d (exp all 0)",
                     mc_dv_cnt, mc_end_cnt, bmp_dv_cnt, bmp_end_cnt, aud_dv_cnt, aud_end_cnt);
        end else $display("        1 read, txt saw it, mc/bmp/aud saw nothing  OK");

        // ============ 8) [M9b] txt 脉冲不丢：忙的时候连打 3 个 ============
        $display("  [8] [M9b] txt pulses must be QUEUED, not dropped");
        rd_cnt = 0;
        for (i = 0; i < 3; i = i + 1) pulse_txt(32'h0000_A000 + i);
        idle_n(200);
        if (rd_cnt != 3) begin
            errs = errs + 1;
            $display("  [ERR] only %0d sectors served for 3 txt pulses (exp 3) -- a dropped pulse HANGS the reader",
                     rd_cnt);
        end else $display("        3 pulses -> 3 sector reads  OK");

        // ============ 9) [M9b] txt 优先于 bmp + 粒度 = 1 扇区 ============
        //   为什么 txt 要在 bmp 前面：切图那一刻 bmp_loader 常常正在预取整帧，
        //   文本要是排在它后面，字得等最长 ≈0.9s 才出来。
        $display("  [9] [M9b] txt outranks bmp, 1-sector preemption granularity");
        rd_cnt = 0;
        pulse_bmp(32'h0000_B000);
        idle_n(3);                          // bmp 的扇区刚开始读
        pulse_txt(32'h0000_C000);           // 文本插进来
        idle_n(80);
        if (rd_cnt < 2) begin
            errs = errs + 1; $display("  [ERR] only %0d reads (exp 2)", rd_cnt);
        end else if (rd_addr_log[0] !== 32'h0000_B000 || rd_addr_log[1] !== 32'h0000_C000) begin
            errs = errs + 1;
            $display("  [ERR] read order 0x%h,0x%h (exp 0xB000 then 0xC000)",
                     rd_addr_log[0], rd_addr_log[1]);
        end else $display("        bmp's sector finished, then txt (txt > bmp)  OK");

        // ============ 10) [M9b] txt 低于音频：两者**同拍**竞争时音频必须赢 ============
        //   ⚠ 必须同拍。要是先打 txt 再打 aud，先来的当然先服务 ——
        //     那样测的是"先来先服务"，**证明不了优先级**（判据会变成空转）。
        $display("  [10] [M9b] audio outranks txt (both requested in the SAME cycle)");
        rd_cnt = 0;
        idle_n(10);                         // 等总线彻底空闲，保证两个脉冲落在同一拍
        @(negedge clk);
        txt_addr = 32'h0000_D000; txt_req = 1'b1;
        aud_addr = 32'h0000_E000; aud_req = 1'b1;
        @(negedge clk);
        txt_req = 1'b0; aud_req = 1'b0;
        idle_n(80);
        if (rd_cnt < 2) begin
            errs = errs + 1; $display("  [ERR] only %0d reads (exp 2)", rd_cnt);
        end else if (rd_addr_log[0] !== 32'h0000_E000 || rd_addr_log[1] !== 32'h0000_D000) begin
            errs = errs + 1;
            $display("  [ERR] read order 0x%h,0x%h (exp 0xE000 then 0xD000: audio first)",
                     rd_addr_log[0], rd_addr_log[1]);
        end else $display("        audio served first, then txt (audio > txt)  OK");

        // ============ 6) [M7-2] 卡不在：不碰卡 + 请求当场"空结束" ============
        //   板上实测（2026-10-11）拔卡后"花屏 + 按键失灵"的根因就是这里：
        //   卡没了却还一直去要扇区 ⇒ ①噪声被当数据（花屏）②引脚持续翻转（串扰按键）。
        $display("  [6] [M7-2] card_lost: no access to the card, requester gets an empty end");
        card_lost = 1'b1;
        idle_n(4);
        rd_cnt = 0; bmp_dv_cnt = 0; bmp_end_cnt = 0; aud_dv_cnt = 0; aud_end_cnt = 0;
        txt_dv_cnt = 0; txt_end_cnt = 0;
        pulse_bmp(32'h0000_8000);
        idle_n(20);
        if (rd_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] a sector read was still issued to the card while card_lost  *** the card must NOT be touched ***");
        end
        if (bmp_end_cnt != 1) begin
            errs = errs + 1;
            $display("  [ERR] requester got %0d ends (exp exactly 1 empty end)", bmp_end_cnt);
        end
        if (bmp_dv_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] the empty end carried data (dv pulsed %0d times)", bmp_dv_cnt);
        end
        if (errs == 0) $display("        card untouched (%0d reads), bmp got one DATA-LESS end  OK", rd_cnt);

        // [M9b] 同一件事对 txt 再来一遍（拔卡后切图 ⇒ txt_reader 也得拿到"空结束"而不是挂住）
        $display("  [6b] [M9b] card_lost: txt also gets a DATA-LESS end, card untouched");
        rd_cnt = 0;
        pulse_txt(32'h0000_F000);
        idle_n(20);
        if (rd_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] txt still hit the dead card (rd_cnt=%0d, exp 0)", rd_cnt);
        end
        if (txt_end_cnt != 1) begin
            errs = errs + 1;
            $display("  [ERR] txt got %0d ends (exp exactly 1 empty end)", txt_end_cnt);
        end
        if (txt_dv_cnt != 0) begin
            errs = errs + 1;
            $display("  [ERR] txt's empty end carried data (dv pulsed %0d times)", txt_dv_cnt);
        end
        if (errs == 0) $display("        card untouched, txt got one DATA-LESS end  OK");
        card_lost = 1'b0;
        idle_n(4);

        $display("");
        if (errs == 0) $display("tb_sd_arb : PASS");
        else           $display("tb_sd_arb : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("tb_sd_arb : FAIL (timeout)");
        $finish;
    end

endmodule
