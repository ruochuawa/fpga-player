// ============================================================================
//  tb_audio_led.v —— [M11a25] **音频电平灯**的判据（audio/audio_led.v）
//
//  【判据】
//    [1] 4 个门限（高 8 位幅度）：2 / 8 / 32 / 80
//        ⇒ 温度计：0001 / 0011 / 0111 / 1111
//    [2] 左右取大：只有右声道响时也要亮
//    [3] 峰值保持：给一个大峰后立刻降为 0 ⇒ 电平**不会立刻掉**
//    [4] 缓慢回落：持续静音 ⇒ 最终回到 0（不会卡住）
//    [5] 不空转：至少真比过 4 个门限
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_audio_led;

    reg clk = 0, rst = 1;
    always #20 clk = ~clk;                 // 25MHz（与 video_clk 同频）

    reg         i_valid = 0;
    reg  [23:0] i_left  = 24'd0;
    reg  [23:0] i_right = 24'd0;
    wire [3:0]  o_level;

    audio_led dut (
        .clk(clk), .rst(rst),
        .i_valid(i_valid), .i_left(i_left), .i_right(i_right),
        .o_level(o_level)
    );

    integer errs = 0, checks = 0;

    task expect4; input [255:0] n; input [3:0] got; input [3:0] exp; begin
        checks = checks + 1;
        if (got !== exp) begin
            errs = errs + 1;
            $display("  [ERR] %0s : got %b exp %b", n, got, exp);
        end
    end endtask

    // 送一个采样：m8 = 高 8 位幅度（模块只看 i_left[23:16]）
    task send_pair; input [7:0] ml; input [7:0] mr;
        begin
            @(negedge clk);
            i_left  = {ml, 16'd0};
            i_right = {mr, 16'd0};
            i_valid = 1'b1;
            @(negedge clk);
            i_valid = 1'b0;
            repeat (3) @(posedge clk);
        end
    endtask

    task do_reset; begin
        @(negedge clk); rst = 1'b1;
        repeat (5) @(posedge clk);
        @(negedge clk); rst = 1'b0;
        repeat (5) @(posedge clk);
    end endtask

    integer i;
    initial begin
        $display("---- tb_audio_led ----");
        rst = 1; repeat (5) @(posedge clk);
        @(negedge clk) rst = 0; repeat (5) @(posedge clk);

        // ---- [1] 4 个门限 ----
        do_reset; send_pair(8'd0,   8'd0);   expect4("[1] 0",    o_level, 4'b0000);
        do_reset; send_pair(8'd1,   8'd0);   expect4("[1] <T1", o_level, 4'b0000);
        do_reset; send_pair(8'd3,   8'd0);   expect4("[1] T1",   o_level, 4'b0001);
        do_reset; send_pair(8'd9,   8'd0);   expect4("[1] T2",   o_level, 4'b0011);
        do_reset; send_pair(8'd33,  8'd0);   expect4("[1] T3",   o_level, 4'b0111);
        do_reset; send_pair(8'd81,  8'd0);   expect4("[1] T4",   o_level, 4'b1111);
        // 负峰也按绝对值算（-100 的 8 位补码 = 0x9C）
        do_reset; send_pair(8'h9C,  8'd0);   expect4("[1] negative", o_level, 4'b1111);
        $display("  test [1] (4 thresholds -> thermometer bar): OK");

        // ---- [2] 右声道也参与取大 ----
        do_reset; send_pair(8'd0, 8'd81);    expect4("[2] right only", o_level, 4'b1111);
        $display("  test [2] (max of L/R): OK");

        // ---- [3] 峰值保持 + [4] 缓慢回落 ----
        do_reset;
        send_pair(8'd120, 8'd120);
        expect4("[3] peak latched", o_level, 4'b1111);
        // 2000 拍（< 一个 32768 的下落节拍）⇒ 必须还保持
        repeat (2000) @(posedge clk);
        expect4("[3] still held shortly after", o_level, 4'b1111);
        // 长时间静音（12000×1024 = 12.3M 拍，约 375 个下落节拍）⇒ 必须到 0
        for (i = 0; i < 12000; i = i + 1) repeat (1024) @(posedge clk);
        expect4("[4] decayed to zero", o_level, 4'b0000);
        $display("  test [3][4] (peak hold -> slow decay to zero): OK");

        // ---- [5] 不空转 ----
        if (checks < 10) begin errs = errs + 1;
            $display("  [ERR] too few checks (%0d)", checks); end

        $display("");
        if (errs == 0) $display("tb_audio_led : PASS");
        else           $display("tb_audio_led : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000_000;
        $display("tb_audio_led : FAIL (timeout)");
        $finish;
    end

endmodule
