// ============================================================================
//  tb_sd_timeout.v —— [M7] "卡不应答 ⇒ 超时 ⇒ 不卡死"判据（common/sd_card_cmd.v）
//
//  【为什么要有这个 tb】
//    `sd_card_cmd` 的 `S_READ_WAIT` 原来在等数据令牌（0xFE）时**没有任何退出条件**：
//    卡被拔掉 / 命令被拒 / 接触不良 ⇒ 永远停在那儿 ⇒ `block_read_req_ack` 永不脉冲
//    ⇒ `sd_card_sec_read_write` 停在 `S_READ` ⇒ `sd_sec_read_end` 永不来
//    ⇒ `media/sd_arb.v` 永远停在 `G_BUSY` ⇒ **SD 总线锁死，图像和音频一起冻住，只能断电**。
//
//  【判据】
//    A1 假 SPI **永远不吐 0xFE**（= 一张装死的卡）时，FSM 必须**在超时窗内**离开 S_READ_WAIT、
//       并给出 `block_read_req_ack`（单拍）—— 这是上层能收到 read_end、仲裁器能解冻的唯一条件。
//    A2 超时后必须回到 S_WAIT，**能继续接下一笔请求**（总线活着，不是"复位才能活"）。
//    A3 全程 `block_read_valid` 一次都不该拉高（失败的读**没有数据**）——
//       上层据此识别"这次读没数据"（bmp 靠像素数/校验和、wav 靠 sec_wp==0 判据）。
//
//  ⚠ 拿掉 sd_card_cmd 里那段超时（回到"任意沿/无超时"的老代码），本 tb 会挂在 A1 上 ⇒ 判据有牙齿。
//  ⚠ $display 一律用英文（中文 Windows 下 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_sd_timeout;

    localparam integer CYC_BUDGET = 400000;      // 超时窗预算（0xffff 个 ack × ~4 拍 ≈ 262k）

    reg sys_clk = 1'b0;
    reg rst     = 1'b1;
    always #10 sys_clk = ~sys_clk;               // 50MHz

    // ---- DUT 口 ----
    reg  [47:0] cmd             = 48'd0;
    reg  [7:0]  cmd_r1          = 8'h00;
    reg  [15:0] cmd_data_len    = 16'd0;
    reg         cmd_req         = 1'b0;
    reg         block_read_req  = 1'b0;
    reg         block_write_req = 1'b0;
    reg  [7:0]  block_write_data= 8'hff;
    reg  [15:0] spi_clk_div     = 16'd0;

    wire        cmd_req_ack, cmd_req_error;
    wire        block_read_valid, block_write_data_rd, block_write_req_ack;
    wire [7:0]  block_read_data;
    wire        block_read_req_ack;
    wire        nCS_ctrl;
    wire [15:0] clk_div;
    wire        spi_wr_req;
    wire [7:0]  spi_data_in;
    reg         spi_wr_ack     = 1'b0;
    reg  [7:0]  spi_data_out   = 8'hff;          // ★ 永远不是 0xFE

    sd_card_cmd dut (
        .sys_clk            (sys_clk),
        .rst                (rst),
        .i_reinit           (1'b0),          // [M7e] 本 tb 不测重初始化
        .spi_clk_div        (16'd0),
        .cmd_req            (cmd_req),
        .cmd                (cmd),
        .cmd_r1             (cmd_r1),
        .cmd_data_len       (cmd_data_len),
        .cmd_req_ack        (cmd_req_ack),
        .cmd_req_error      (cmd_req_error),
        .block_read_req     (block_read_req),
        .block_read_valid   (block_read_valid),
        .block_read_data    (block_read_data),
        .block_read_req_ack (block_read_req_ack),
        .block_write_req    (block_write_req),
        .block_write_data   (block_write_data),
        .block_write_data_rd(block_write_data_rd),
        .block_write_req_ack(block_write_req_ack),
        .nCS_ctrl           (nCS_ctrl),
        .clk_div            (clk_div),
        .spi_wr_req         (spi_wr_req),
        .spi_wr_ack         (spi_wr_ack),
        .spi_data_in        (spi_data_in),
        .spi_data_out       (spi_data_out)
    );

    // ---- 假 SPI：见 spi_wr_req 就每 4 拍回一个 ack，数据恒 0xff（"装死的卡"）----
    reg [2:0] ack_cnt = 3'd0;
    always @(posedge sys_clk) begin
        spi_wr_ack <= 1'b0;
        if (!rst && spi_wr_req) begin
            if (ack_cnt == 3'd3) begin ack_cnt <= 3'd0; spi_wr_ack <= 1'b1; end
            else                        ack_cnt <= ack_cnt + 3'd1;
        end else begin
            ack_cnt <= 3'd0;
        end
    end

    // ---- 观测 ----
    integer errs   = 0;
    integer cyc    = 0;
    integer rd_ack_seen = 0;
    integer any_valid   = 0;
    integer i;

    always @(posedge sys_clk) begin
        cyc = cyc + 1;
        if (block_read_req_ack) rd_ack_seen = rd_ack_seen + 1;
        if (block_read_valid)   any_valid   = any_valid + 1;
    end

    task issue_read;                              // 像 sec_read_write 那样：电平保持到收到 ack
        integer t;
        begin
            t = 0;
            @(negedge sys_clk) block_read_req = 1'b1;
            while (block_read_req_ack !== 1'b1 && t < CYC_BUDGET) begin
                @(negedge sys_clk); t = t + 1;
            end
            @(negedge sys_clk) block_read_req = 1'b0;
            @(negedge sys_clk);
            if (t >= CYC_BUDGET) begin
                errs = errs + 1;
                $display("  [ERR] read request NEVER acknowledged within %0d cycles  *** FROZEN ***", CYC_BUDGET);
            end else begin
                $display("        read acknowledged after %0d cycles  OK", t);
            end
        end
    endtask

    initial begin
        $display("---- tb_sd_timeout ----");
        $display("  [A] a card that never sends the 0xFE data token: must time out, not freeze");

        rst = 1'b1;
        repeat (20) @(posedge sys_clk);
        @(negedge sys_clk) rst = 1'b0;
        repeat (200) @(posedge sys_clk);          // 让 S_INIT(11 字节) 走完，进 S_WAIT

        // ---- A1：第一笔请求（卡装死）必须被超时"应答"掉 ----
        issue_read;
        if (rd_ack_seen != 1) begin
            errs = errs + 1;
            $display("  [ERR] expected exactly 1 block_read_req_ack, saw %0d", rd_ack_seen);
        end

        // ---- A2：总线还活着 —— 再发一笔，同样要被应答 ----
        rd_ack_seen = 0;
        issue_read;
        if (rd_ack_seen != 1) begin
            errs = errs + 1;
            $display("  [ERR] bus did not recover: 2nd request got %0d acks", rd_ack_seen);
        end else begin
            $display("        bus still alive: 2nd request also served  OK");
        end

        // ---- A3：失败的读不该带任何数据 ----
        if (any_valid != 0) begin
            errs = errs + 1;
            $display("  [ERR] block_read_valid pulsed %0d times on a failed read", any_valid);
        end else begin
            $display("        failed read carried ZERO data bytes  OK");
        end

        $display("");
        if (errs == 0) $display("tb_sd_timeout : PASS");
        else           $display("tb_sd_timeout : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #200_000_000;
        $display("tb_sd_timeout : FAIL (timeout)  *** the SD FSM is stuck = the whole board would freeze ***");
        $finish;
    end

endmodule
