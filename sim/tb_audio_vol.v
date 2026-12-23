// ============================================================================
//  tb_audio_vol.v —— [M11a22] **数字音量**的判据（audio/audio_vol.v）
//
//  【判据】
//    [1] 4 档 × 正/负/0 采样，**逐值对拍**（1/8、1/4、1/2、直通）
//    [2] **档 4（i_gain=3）必须逐位等于输入** —— 零回归（默认档）
//    [3] 档 1 = 算术右移 3、档 3 = 算术右移 1（负数也要对）
//    [4] `i_valid=0` 时**保持上一采样**；`o_valid` 跟随 `i_valid`
//    [5] 不空转：至少真的比过 4 档 × 多个采样
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_audio_vol;

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg         i_valid = 0;
    reg  [23:0] i_left  = 24'd0;
    reg  [23:0] i_right = 24'd0;
    reg  [2:0]  i_gain  = 3'd3;
    wire        o_valid;
    wire [23:0] o_left, o_right;

    audio_vol dut (
        .clk(clk), .rst(rst),
        .i_valid(i_valid), .i_left(i_left), .i_right(i_right), .i_gain(i_gain),
        .o_valid(o_valid), .o_left(o_left), .o_right(o_right)
    );

    integer errs = 0;
    integer checks = 0;

    task expect24; input [255:0] n; input [23:0] got; input [23:0] exp; begin
        checks = checks + 1;
        if (got !== exp) begin
            errs = errs + 1;
            $display("  [ERR] %0s : got %06x exp %06x", n, got, exp);
        end
    end endtask

    // 送一个采样（valid 一拍），下一拍检查两声道
    task send_chk;
        input [23:0] sl;
        input [23:0] sr;
        input [2:0]  gg;
        reg signed [31:0] el, er;
        begin
            @(negedge clk);
            i_gain = gg; i_left = sl; i_right = sr; i_valid = 1'b1;
            // 期望值：1/8、1/4、1/2、直通（纯移位）
            case (gg)
            3'd0: begin el = $signed({{8{sl[23]}}, sl}) >>> 3; er = $signed({{8{sr[23]}}, sr}) >>> 3; end
            3'd1: begin el = $signed({{8{sl[23]}}, sl}) >>> 2; er = $signed({{8{sr[23]}}, sr}) >>> 2; end
            3'd2: begin el = $signed({{8{sl[23]}}, sl}) >>> 1; er = $signed({{8{sr[23]}}, sr}) >>> 1; end
            default: begin el = $signed({{8{sl[23]}}, sl});    er = $signed({{8{sr[23]}}, sr});     end
            endcase
            @(negedge clk);                       // 寄存器已更新
            i_valid = 1'b0;
            expect24("L", o_left,  el[23:0]);
            expect24("R", o_right, er[23:0]);
            expect24("valid", {23'd0, o_valid}, 24'd1);
        end
    endtask

    integer g;
    reg signed [23:0] sgn;
    initial begin
        $display("---- tb_audio_vol ----");
        rst = 1; repeat (5) @(posedge clk);
        @(negedge clk) rst = 0; repeat (3) @(posedge clk);

        // ---- [1] 4 档 × 正/负/0 ----
        for (g = 0; g < 4; g = g + 1) begin
            send_chk(24'h0F4200, 24'hF0BD00, g[2:0]);   // +1000192 / -1000192（左对齐）
            send_chk(24'h000000, 24'h000000, g[2:0]);
            send_chk(24'h7FFF00, 24'h800100, g[2:0]);   // 接近满幅（16bit 左对齐）
        end
        $display("  test [1] (4 gains x +/-/0: exact): %0d checks", checks);

        // ---- [2] 档 4（i_gain=3）逐位等于输入 ----
        begin : t2
            integer jj;
            for (jj = 0; jj < 6; jj = jj + 1) begin
                case (jj)
                0: sgn = 24'h123400;
                1: sgn = 24'hEDCC00;
                2: sgn = 24'h000100;
                3: sgn = 24'hFFFF00;
                4: sgn = 24'h7FFF00;
                default: sgn = 24'h800100;
                endcase
                @(negedge clk); i_gain = 3'd3; i_left = sgn; i_right = ~sgn + 24'd1; i_valid = 1'b1;
                @(negedge clk); i_valid = 1'b0;
                expect24("[2] unity L", o_left,  sgn);
                expect24("[2] unity R", o_right, ~sgn + 24'd1);
            end
        end
        $display("  test [2] (gain 4 is bit-identical): OK");

        // ---- [3] 档 1 = 1/8（右移 3）、档 3 = 1/2（右移 1）----
        @(negedge clk); i_gain = 3'd0; i_left = 24'hFFFFFF; i_right = 24'h000008; i_valid = 1'b1;
        @(negedge clk); i_valid = 1'b0;
        expect24("[3] -1 >> 3", o_left,  24'hFFFFFF);   // -1 >>> 3 = -1（算术）
        expect24("[3] +8 >> 3", o_right, 24'h000001);
        @(negedge clk); i_gain = 3'd2; i_left = 24'hFFFFF0; i_right = 24'h000010; i_valid = 1'b1;
        @(negedge clk); i_valid = 1'b0;
        expect24("[3] -16 >> 1", o_left,  24'hFFFFF8);
        expect24("[3] +16 >> 1", o_right, 24'h000008);
        $display("  test [3] (gain 1 = >>3, gain 3 = >>1, arithmetic): OK");

        // ---- [4] invalid ⇒ 保持 ----
        @(negedge clk); i_valid = 1'b0; i_left = 24'h000000; i_right = 24'h000000;
        @(negedge clk);
        expect24("[4] hold L", o_left,  24'hFFFFF8);    // 仍是上一次的值（-16 >>> 1）
        expect24("[4] hold R", o_right, 24'h000008);
        expect24("[4] o_valid follows", {23'd0, o_valid}, 24'd0);
        $display("  test [4] (invalid holds the last sample): OK");

        // ---- [5] 不空转 ----
        if (checks < 4 * 3 * 3 + 12 + 3) begin
            errs = errs + 1;
            $display("  [ERR] too few checks (%0d) -- test may be vacuous", checks);
        end

        $display("");
        if (errs == 0) $display("tb_audio_vol : PASS");
        else           $display("tb_audio_vol : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("tb_audio_vol : FAIL (timeout)");
        $finish;
    end

endmodule
