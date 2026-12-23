// ============================================================================
//  tb_sd_probe.v —— [M7e] "卡插回来 ⇒ 真的能重新谈通" 判据（整条 SD 底层）
//
//  【为什么必须再有这个 tb —— 它补的是 tb_sd_reinit 的盲区】
//    tb_sd_reinit 只仿真了 sd_card_sec_read_write **一个模块**，把真正跟它对接的
//    common/sd_card_cmd.v 换成了"见到 cmd_req 就无条件 ack"的假命令层
//    ⇒ 它只证明了"信号时序上重初始化可重复"，**证明不了"卡真的会理我们"**。
//
//    板上实测（2026-10-11，M7d 烧进去之后）：拔卡→插回来，图片只能切 1~3 张（那是
//    M3-b 的缓冲池预存的）、**音频完全没有**、P9 页 SEL0 = E
//    ⇒ {card_lost=1, sec_fail=1, underrun=1, probe_ok=0}
//    ⇒ 卡丢失状态一直没解除、**探针一笔数据都没读回来**。重初始化这条路在板上没谈通。
//
//  【本 tb 做什么】把 sd_card_cmd + sd_card_sec_read_write 按 sd_card_top.v 的接法
//    连起来（spi_master 换成**字节级**的假 SPI + 一张讲规矩的假 SD 卡）：
//
//      · 卡不在位 ⇒ 一律不回话（= M7b 加的 sd_miso 上拉 ⇒ MISO 恒 1 = 0xFF）
//      · 卡"重新插上" = 卡自己重新上电 ⇒ 回到**没进 SPI 模式**的状态
//      · ★ 未进 SPI 模式时，只有"合规的 CMD0"才理我们；而合规 =
//          上电后 CMD0 之前先给 ≥74 个时钟、CS 拉高（本模型按"CS=高的空闲字节数
//          ≥ 10"近似；sd_card_cmd 的 S_INIT 灌 11 个 0xFF = 88 个时钟）★
//        —— 这是 SD 规范的硬要求。sd_card_cmd 只在**复位**时走一次 S_INIT；
//           如果重初始化不把它也打回 S_IDLE，这一步就被跳过 ⇒ CMD0 石沉大海。
//
//  【判据】
//    A1 上电       ：初始化跑得完（sd_init_done = 1）
//    A2 正常读     ：扇区读回数据（data_valid 有脉冲、read_end 有脉冲）
//    A3 拔卡       ：卡不在位时读不出数据（data_valid 一拍都没有）
//    A4 ★插回来 + 一拍 i_reinit★ ⇒ **必须能重新初始化、并再读回数据** ★
//       （A4 就是板上失败的那一步：拿掉 sd_card_top.v 里 i_reinit → sd_card_cmd
//         那条线 = M7d 的写法，A4 会 FAIL）
//
//  ⚠ $display 一律用英文（中文 Windows 下 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_sd_probe;

    // ---------- 时钟 / 复位 ----------
    reg clk = 1'b0;
    reg rst = 1'b1;
    always #10 clk = ~clk;                              // 50MHz

    // ---------- sd_card_top 内部那几根线（照 sd_card_top.v 的接法）----------
    wire [15:0] spi_clk_div;
    wire        cmd_req, cmd_req_ack, cmd_req_error;
    wire [47:0] cmd;
    wire [7:0]  cmd_r1;
    wire [15:0] cmd_data_len;
    wire        block_read_req, block_read_valid, block_read_req_ack;
    wire [7:0]  block_read_data;
    wire        block_write_req, block_write_data_rd, block_write_req_ack;
    wire [7:0]  block_write_data;
    wire        nCS_ctrl;
    wire        spi_wr_req;
    reg         spi_wr_ack = 1'b0;
    wire [7:0]  spi_data_in, spi_data_out;
    wire [15:0] clk_div;

    // ---------- 测试口 ----------
    reg         sd_sec_read      = 1'b0;
    reg  [31:0] sd_sec_read_addr = 32'd0;
    reg         i_reinit         = 1'b0;
    wire [7:0]  sd_sec_read_data;
    wire        sd_sec_read_data_valid, sd_sec_read_end, sd_init_done;
    wire        o_ccs_valid, o_card_type;

    // ================= 被测：sd_card_sec_read_write + sd_card_cmd =================
    sd_card_sec_read_write dut (
        .clk                    (clk                   ),
        .rst                    (rst                   ),
        .sd_init_done           (sd_init_done          ),
        .sd_sec_read            (sd_sec_read           ),
        .sd_sec_read_addr       (sd_sec_read_addr      ),
        .sd_sec_read_data       (sd_sec_read_data      ),
        .sd_sec_read_data_valid (sd_sec_read_data_valid),
        .sd_sec_read_end        (sd_sec_read_end       ),
        .sd_sec_write           (1'b0                  ),
        .sd_sec_write_addr      (32'd0                 ),
        .sd_sec_write_data      (8'd0                  ),
        .sd_sec_write_data_req  (                      ),
        .sd_sec_write_end       (                      ),
        .spi_clk_div            (spi_clk_div           ),
        .cmd_req                (cmd_req               ),
        .cmd_req_ack            (cmd_req_ack           ),
        .cmd_req_error          (cmd_req_error         ),
        .i_reinit               (i_reinit              ),
        .cmd                    (cmd                   ),
        .cmd_r1                 (cmd_r1                ),
        .cmd_data_len           (cmd_data_len          ),
        .block_read_req         (block_read_req        ),
        .block_read_valid       (block_read_valid      ),
        .block_read_data        (block_read_data       ),
        .block_read_req_ack     (block_read_req_ack    ),
        .block_write_req        (block_write_req       ),
        .block_write_data       (block_write_data      ),
        .block_write_data_rd    (block_write_data_rd   ),
        .block_write_req_ack    (block_write_req_ack   ),
        .o_ccs_valid            (o_ccs_valid           ),
        .o_card_type            (o_card_type           )
    );

    sd_card_cmd cmd_m0 (
        .sys_clk                (clk                   ),
        .rst                    (rst                   ),
        // [M7e] 与 sd_card_top.v 的接法一致：重初始化必须也打到命令层
        .i_reinit               (i_reinit              ),
        .spi_clk_div            (spi_clk_div           ),
        .cmd_req                (cmd_req               ),
        .cmd                    (cmd                   ),
        .cmd_r1                 (cmd_r1                ),
        .cmd_data_len           (cmd_data_len          ),
        .cmd_req_ack            (cmd_req_ack           ),
        .cmd_req_error          (cmd_req_error         ),
        .block_read_req         (block_read_req        ),
        .block_read_valid       (block_read_valid      ),
        .block_read_data        (block_read_data       ),
        .block_read_req_ack     (block_read_req_ack    ),
        .block_write_req        (block_write_req       ),
        .block_write_data       (block_write_data      ),
        .block_write_data_rd    (block_write_data_rd   ),
        .block_write_req_ack    (block_write_req_ack   ),
        .nCS_ctrl               (nCS_ctrl              ),
        .clk_div                (clk_div               ),
        .spi_wr_req             (spi_wr_req            ),
        .spi_wr_ack             (spi_wr_ack            ),
        .spi_data_in            (spi_data_in           ),
        .spi_data_out           (spi_data_out          )
    );

    // ================= 假 SPI：见 spi_wr_req 就每 4 拍回一个 ack =================
    reg [2:0] ack_cnt = 3'd0;
    always @(posedge clk) begin
        spi_wr_ack <= 1'b0;
        if (!rst && spi_wr_req) begin
            if (ack_cnt == 3'd3) begin ack_cnt <= 3'd0; spi_wr_ack <= 1'b1; end
            else                        ack_cnt <= ack_cnt + 3'd1;
        end else begin
            ack_cnt <= 3'd0;
        end
    end

    // ================= 假 SD 卡（字节级）；spi_data_out 直接拼出来 =================
    localparam T_IDLE = 2'd0, T_RESP = 2'd1, T_TOKEN = 2'd2, T_DATA = 2'd3;

    reg        card_present = 1'b0;      // 1 = 卡在位（板上 = 插着卡）
    reg        card_spi     = 1'b0;      // 1 = 已进 SPI 模式（收到过合规 CMD0）
    reg [15:0] idle_hi      = 16'd0;     // 上电后、CMD0 之前"CS=高的空闲字节"计数
    reg [2:0]  rx_n         = 3'd0;      // 本笔命令已收字节数 0..5
    reg [47:0] cmd_sh       = 48'd0;     // 命令移位寄存器（MSB = 第一个字节）
    reg [1:0]  txn          = T_IDLE;
    reg [7:0]  rsp0,rsp1,rsp2,rsp3,rsp4;
    reg [2:0]  rsp_n        = 3'd0, rsp_i = 3'd0;
    reg [9:0]  dleft        = 10'd0;
    reg [5:0]  cur_idx      = 6'h3F;     // 当前这笔命令的编号（译码后锁存）
    reg [31:0] last_lba     = 32'd0;     // 最近一笔 CMD17 的 LBA
    integer    cmd17_cnt    = 0;

    // 六个命令字节收齐后（rx_n==5 那一拍）的"下一拍"值
    wire [47:0] cmd_next = {cmd_sh[39:0], spi_data_in};
    wire [5:0]  idx_next = cmd_next[47:40] & 6'h3F;

    // 本次字节交换要送给主机的那一位（组合；spi_data_out 直接由它驱动）
    reg [7:0] card_tx;
    always @(*) begin
        if (!card_present)      card_tx = 8'hFF;            // 卡不在 ⇒ MISO 恒高
        else case (txn)
            T_RESP : card_tx = (rsp_i == 3'd0) ? rsp0 :
                               (rsp_i == 3'd1) ? rsp1 :
                               (rsp_i == 3'd2) ? rsp2 :
                               (rsp_i == 3'd3) ? rsp3 : rsp4;
            T_TOKEN: card_tx = 8'hFE;                        // 数据令牌
            T_DATA : card_tx = 8'hA5;                        // 数据（内容不重要）
            default: card_tx = 8'hFF;
        endcase
    end
    assign spi_data_out = card_tx;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            card_spi <= 1'b0; idle_hi <= 16'd0; rx_n <= 3'd0; cmd_sh <= 48'd0;
            txn <= T_IDLE; rsp_n <= 3'd0; rsp_i <= 3'd0; dleft <= 10'd0;
        end else begin
            // ---- 卡被拔掉/插回来：插回来 = 卡重新上电 ⇒ 回到"没进 SPI 模式" ----
            if (!card_present) begin
                card_spi <= 1'b0; idle_hi <= 16'd0; rx_n <= 3'd0; txn <= T_IDLE;
            end else if (spi_wr_ack) begin
                if (nCS_ctrl) begin                     // CS 高 = 空闲时钟
                    if (!card_spi) idle_hi <= idle_hi + 16'd1;
                    rx_n <= 3'd0; txn <= T_IDLE;
                end else begin                          // CS 低 = 命令/数据相位
                    if (txn == T_IDLE) begin
                        cmd_sh <= cmd_next;
                        if (rx_n == 3'd5) begin         // 6 个字节收齐 ⇒ 译码
                            rx_n    <= 3'd0;
                            cur_idx <= idx_next;
                            if (!card_spi) begin
                                // ★ 未进 SPI 模式：只认"合规 CMD0"★
                                //    合规 = CMD0 且此前给过 ≥74 个 CS 高时钟（≥10 字节）
                                if (idx_next == 6'd0 && idle_hi >= 16'd10) begin
                                    card_spi <= 1'b1;
                                    rsp0 <= 8'h01; rsp_n <= 3'd1; rsp_i <= 3'd0;
                                    txn  <= T_RESP;
                                end else begin
                                    txn <= T_IDLE;          // 沉默：卡不理我们
                                end
                            end else begin
                                case (idx_next)
                                    6'd0 : begin rsp0<=8'h01; rsp_n<=3'd1; txn<=T_RESP; end
                                    6'd8 : begin rsp0<=8'h01; rsp1<=8'h00; rsp2<=8'h00;
                                                rsp3<=8'h01; rsp4<=8'hAA; rsp_n<=3'd5; txn<=T_RESP; end
                                    6'd55: begin rsp0<=8'h01; rsp_n<=3'd1; txn<=T_RESP; end
                                    6'd41: begin rsp0<=8'h00; rsp_n<=3'd1; txn<=T_RESP; end
                                    // CMD58 R3 = R1(0x00) + 4 字节 OCR；OCR.bit30 = CCS
                                    //   ⇒ ocr_b0 = OCR[31:24] = 0x40 ⇒ o_card_type = ocr_b0[6] = 1
                                    6'd58: begin rsp0<=8'h00; rsp1<=8'h40; rsp2<=8'h00;
                                                rsp3<=8'h00; rsp4<=8'h00; rsp_n<=3'd5; txn<=T_RESP; end
                                    6'd16: begin rsp0<=8'h00; rsp_n<=3'd1; txn<=T_RESP; end
                                    6'd17: begin rsp0<=8'h00; rsp_n<=3'd1; txn<=T_RESP;
                                                last_lba <= cmd_next[39:8];
                                                cmd17_cnt <= cmd17_cnt + 1; end
                                    default: begin txn <= T_IDLE; end // 不认的命令：沉默
                                endcase
                            end
                        end else begin
                            rx_n <= rx_n + 3'd1;
                        end
                    end else if (txn == T_RESP) begin
                        if (rsp_i == rsp_n - 3'd1) begin
                            rsp_i <= 3'd0;
                            // CMD17：R1 之后还要吐数据令牌 + 512 字节
                            if (cur_idx == 6'd17 && rsp_n == 3'd1) begin
                                txn <= T_TOKEN;
                            end else begin
                                txn <= T_IDLE; rx_n <= 3'd0;
                            end
                        end else rsp_i <= rsp_i + 3'd1;
                    end else if (txn == T_TOKEN) begin
                        txn   <= T_DATA;
                        dleft <= 10'd520;               // 512 数据 + 富余（主机数 513）
                    end else if (txn == T_DATA) begin
                        if (dleft == 10'd0) begin txn <= T_IDLE; rx_n <= 3'd0; end
                        else                dleft <= dleft - 10'd1;
                    end
                end
            end
        end
    end

    // ================= 观测 =================
    integer errs  = 0;
    integer dv_n  = 0, end_n = 0, ack_n = 0;

    always @(posedge clk) begin
        if (sd_sec_read_data_valid) dv_n  = dv_n  + 1;
        if (sd_sec_read_end)        end_n = end_n + 1;
    end

    // 像 sd_host 那样发一笔读：拉高电平，等到 read_end（带预算）
    task do_read;
        input [31:0] addr;
        input integer budget;
        input [127:0] tag;
        integer t;
        integer dv0;
        begin
            dv0 = dv_n;
            t   = 0;
            @(negedge clk) begin sd_sec_read_addr = addr; sd_sec_read = 1'b1; end
            while (end_n == 0 && t < budget) begin @(posedge clk); t = t + 1; end
            @(negedge clk) sd_sec_read = 1'b0;
            $display("        [%0s] read addr=%0d  read_end=%0d  data_valid_pulses=%0d  (%0d cyc)",
                     tag, addr, end_n, dv_n - dv0, t);
        end
    endtask

    integer t1;
    initial begin
        $display("---- tb_sd_probe ----");
        $display("  [A1] power-on: init must complete (card present, CS-high idle bytes >= 10)");
        rst = 1'b1;
        card_present = 1'b1;
        repeat (20) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        t1 = 0;
        while (sd_init_done !== 1'b1 && t1 < 400000) begin @(posedge clk); t1 = t1 + 1; end
        if (sd_init_done !== 1'b1) begin
            errs = errs + 1;
            $display("  [ERR] sd_init_done never went high at power-on");
        end else begin
            $display("        sd_init_done = 1 after %0d cycles  OK", t1);
        end

        // ---- A2：正常读一笔（卡在位）----
        $display("  [A2] normal read with the card present");
        end_n = 0; dv_n = 0;
        do_read(32'd0, 400000, "A2");
        if (end_n == 0 || dv_n == 0) begin
            errs = errs + 1;
            $display("  [ERR] normal read returned no data (end=%0d dv=%0d)", end_n, dv_n);
        end else begin
            $display("        card read worked  OK");
        end

        // ---- A3：拔卡（卡不在位 ⇒ MISO 恒 1）----
        $display("  [A3] card pulled out: reads must come back EMPTY (no data at all)");
        card_present = 1'b0;
        repeat (50) @(posedge clk);
        end_n = 0; dv_n = 0;
        do_read(32'd0, 800000, "A3");
        if (dv_n != 0) begin
            errs = errs + 1;
            $display("  [ERR] a read with no card carried %0d data bytes", dv_n);
        end else begin
            $display("        no card -> no data  OK");
        end

        // ---- A4：★ 卡插回来 + 一拍 i_reinit ⇒ 必须能重新谈通 ★ ----
        $display("  [A4] card re-inserted + ONE i_reinit pulse -> must re-init and read again");
        card_present = 1'b1;                        // 插回来（卡重新上电）
        repeat (50) @(posedge clk);
        @(negedge clk) i_reinit = 1'b1;             // sd_host 的探针就是这么打的
        @(negedge clk) i_reinit = 1'b0;
        end_n = 0; dv_n = 0;
        cmd17_cnt = 0;
        do_read(32'd0, 900000, "A4");
        if (end_n == 0 || dv_n == 0) begin
            errs = errs + 1;
            $display("  [ERR] *** card came back but we could NOT talk to it again ***");
            $display("  [ERR]     (this is exactly the board symptom: card_lost never clears,");
            $display("  [ERR]      P9 SEL0 stays E, probe_ok = 0)");
        end else begin
            $display("        re-init worked, card read again  OK");
        end

        $display("");
        if (errs == 0) $display("tb_sd_probe : PASS");
        else           $display("tb_sd_probe : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    // 兜底：整场不许超过 60ms 仿真时间
    initial begin
        #60_000_000;
        $display("tb_sd_probe : FAIL (global timeout)");
        $finish;
    end

endmodule
