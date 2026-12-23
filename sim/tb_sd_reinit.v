// ============================================================================
//  tb_sd_reinit.v —— [M7-2c] "重初始化"入口判据（common/sd_card_sec_read_write.v）
//
//  【为什么需要它】卡被热拔后，SD 底层状态机停在"初始化已完成"的状态，**只有上电才会
//  回到 S_IDLE 重跑初始化**；而重新插回的卡处于 SD 模式 ⇒ 不发 CMD0 它永远不理我们
//  ⇒ 拔卡再插回来**不会自动恢复**。M7-2c 加了 `i_reinit`：拉高一拍就打回 S_IDLE。
//
//  【判据】用一个"什么都答应的假命令层"让初始化能跑完：
//    A1 复位后初始化能跑完 ⇒ `sd_init_done == 1`
//    A2 拉一拍 `i_reinit` ⇒ `sd_init_done` 立刻回 0（＝回到 S_IDLE 重跑初始化）
//    A3 之后再让命令层继续应答 ⇒ 初始化**能再次跑完**（`sd_init_done` 又回 1）
//       ⇒ 证明"重初始化"是**可重复**的，不是一次性的
//
//  ⚠ $display 一律用英文（中文 Windows 下 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_sd_reinit;

    reg clk = 1'b0, rst = 1'b1;
    always #10 clk = ~clk;                       // 50MHz

    // ---- DUT 口 ----
    reg         sd_sec_read = 1'b0;
    reg  [31:0] sd_sec_read_addr = 32'd0;
    wire [7:0]  sd_sec_read_data;
    wire        sd_sec_read_data_valid, sd_sec_read_end;
    wire        sd_init_done;
    reg         i_reinit = 1'b0;
    wire [15:0] spi_clk_div;
    wire        cmd_req;
    reg         cmd_req_ack = 1'b0;
    reg         cmd_req_error = 1'b0;
    wire [47:0] cmd;
    wire [7:0]  cmd_r1;
    wire [15:0] cmd_data_len;
    wire        block_read_req;
    reg         block_read_valid = 1'b0;
    reg  [7:0]  block_read_data = 8'h00;
    reg         block_read_req_ack = 1'b0;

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
        .cmd                    (cmd                   ),
        .cmd_r1                 (cmd_r1                ),
        .cmd_data_len           (cmd_data_len          ),
        .block_read_req         (block_read_req         ),
        .block_read_valid       (block_read_valid      ),
        .block_read_data        (block_read_data       ),
        .block_read_req_ack     (block_read_req_ack    ),
        .i_reinit               (i_reinit              )
    );

    // ---- 假命令层：见到 cmd_req 就"成功"应答（让初始化一路走完）----
    integer cmd_cnt = 0;
    reg [2:0] ackd = 3'd0;
    always @(posedge clk) begin
        cmd_req_ack <= 1'b0;
        if (!rst && cmd_req) begin
            if (ackd == 3'd2) begin ackd <= 3'd0; cmd_req_ack <= 1'b1; cmd_cnt = cmd_cnt + 1; end
            else ackd <= ackd + 3'd1;
        end else ackd <= 3'd0;
    end

    // ---- 假块读：见到 block_read_req 就给 4 字节 + 一拍 read_end ----
    reg [2:0] brd = 3'd0;
    always @(posedge clk) begin
        block_read_req_ack <= 1'b0;
        block_read_valid   <= 1'b0;
        if (!rst && block_read_req) begin
            if (brd == 3'd2) begin
                brd <= 3'd0;
                block_read_req_ack <= 1'b1;
                block_read_valid   <= 1'b1;
                block_read_data    <= 8'h5A;
            end else brd <= brd + 3'd1;
        end else brd <= 3'd0;
    end

    integer errs = 0, i;
    integer cmd_cnt_at_reinit;

    task wait_init;                              // 等 sd_init_done 变 1（带超时）
        input integer limit;
        integer t;
        begin
            t = 0;
            while (sd_init_done !== 1'b1 && t < limit) begin @(posedge clk); t = t + 1; end
        end
    endtask

    initial begin
        $display("---- tb_sd_reinit ----");
        $display("  [A1] init completes -> sd_init_done = 1");
        rst = 1'b1;
        repeat (20) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        wait_init(200000);
        if (sd_init_done !== 1'b1) begin
            errs = errs + 1;
            $display("  [ERR] sd_init_done never went high (init could not finish)");
        end else begin
            $display("        sd_init_done = 1 after %0d cmd acks  OK", cmd_cnt);
        end

        $display("  [A2] one i_reinit pulse -> back to S_IDLE (sd_init_done = 0)");
        cmd_cnt_at_reinit = cmd_cnt;
        @(negedge clk) i_reinit = 1'b1;
        @(negedge clk) i_reinit = 1'b0;
        repeat (2) @(posedge clk);
        if (sd_init_done !== 1'b0) begin
            errs = errs + 1;
            $display("  [ERR] sd_init_done still high after i_reinit  *** reinit did nothing ***");
        end else begin
            $display("        back to S_IDLE, sd_init_done = 0  OK");
        end

        $display("  [A3] init can run AGAIN (reinit is repeatable)");
        wait_init(200000);
        if (sd_init_done !== 1'b1) begin
            errs = errs + 1;
            $display("  [ERR] init did not complete a second time");
        end else if (cmd_cnt <= cmd_cnt_at_reinit) begin
            errs = errs + 1;
            $display("  [ERR] no new commands were issued after reinit (cnt %0d)", cmd_cnt);
        end else begin
            $display("        init ran again (%0d more cmd acks) and finished  OK",
                     cmd_cnt - cmd_cnt_at_reinit);
        end

        $display("");
        if (errs == 0) $display("tb_sd_reinit : PASS");
        else           $display("tb_sd_reinit : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #10_000_000;
        $display("tb_sd_reinit : FAIL (timeout)");
        $finish;
    end

endmodule
