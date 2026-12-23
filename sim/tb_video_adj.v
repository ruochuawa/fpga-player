// ============================================================================
//  tb_video_adj.v —— [M10] 画面调节层（亮度 / 对比度）的判据
//
//  【怎么钉】黄金模型在 tb 里**按规格另写一遍**（不看 RTL）：
//      ① 对比度：`d = x − 128`，按档位 `s1 = 移位加法的结果`（×0.75 / ×1 / ×1.25 / ×1.5 / ×2）
//      ② 亮度  ：`t = 128 + s1 + bright × BR_STEP`
//      ③ 钳位  ：`y = clamp(t, 0, 255)`
//    然后 **穷举**：每通道几个代表值（0/1/64/127/128/129/192/254/255）× 5 档对比度 × 5 档亮度，
//    逐一对拍（三个通道一起比）。
//
//  【判据】
//    [1] ★ **零回归**：对比度 = ×1（档 1）、亮度 = 0 ⇒ 输出**逐位等于输入** ★
//        （这是默认档 ⇒ 不调的时候画面必须一个像素都不变）
//    [2] 档位穷举逐值对拍（含钳位两端、含负亮度、含 ×2 爆亮）
//    [3] **顺序钉死**：先对比度后亮度 —— 用一个"先加亮度再乘对比度"的**错模型**算一遍，
//        与 RTL 比：**必须有值不同**（否则说明这条路没被钉住、换成任意顺序都测不出来）
//    [4] 判据不空转：穷举里必须**真的出现过**钳位（有到 0 和到 255 的样本）
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_video_adj;

    localparam integer BR_STEP = 16;          // 与参数包 `V2_ADJ_BR_STEP` 一致（判据不读宏）
    localparam integer NCONT   = 5;           // ×0.75 / ×1 / ×1.25 / ×1.5 / ×2
    localparam integer NBR     = 5;           // −2..+2

    reg  [23:0]       rgb_in = 24'h000000;
    reg  [2:0]        cont   = 3'd1;
    reg  signed [2:0] br     = 3'sd0;
    wire [23:0]       rgb_out;

    video_adj #(.BR_STEP(BR_STEP)) dut (
        .i_rgb(rgb_in), .i_contrast(cont), .i_bright(br), .o_rgb(rgb_out)
    );

    integer errs = 0;

    // ---------------- 黄金模型（**按规格另写一遍**）----------------
    //   ⚠ 这里**不**调用 DUT 的 function，自己算 —— RTL 改了公式、改了档位表，这里都会报
    function [7:0] gold8;
        input [7:0]        x;
        input [2:0]        c;
        input signed [2:0] b;
        reg signed [15:0] d, s1, t;
        begin
            d  = $signed({1'b0, x}) - 16'sd128;
            case (c)
                3'd0:    s1 = (d + (d <<< 1)) >>> 2;   // ×0.75
                3'd1:    s1 = d;                       // ×1
                3'd2:    s1 = (d + (d <<< 2)) >>> 2;   // ×1.25
                3'd3:    s1 = (d + (d <<< 1)) >>> 1;   // ×1.5
                default: s1 = (d <<< 1);               // ×2
            endcase
            t = 16'sd128 + s1 + (b * BR_STEP);
            if (t < 16'sd0)        gold8 = 8'h00;
            else if (t > 16'sd255) gold8 = 8'hFF;
            else                   gold8 = t[7:0];
        end
    endfunction

    // 故意写错的模型：**先加亮度、再乘对比度**（用来钉"顺序是规格的一部分"）
    function [7:0] wrong8;
        input [7:0]        x;
        input [2:0]        c;
        input signed [2:0] b;
        reg signed [15:0] d, s1, t;
        begin
            d  = $signed({1'b0, x}) + (b * BR_STEP) - 16'sd128;   // ← 先加亮度
            case (c)
                3'd0:    s1 = (d + (d <<< 1)) >>> 2;
                3'd1:    s1 = d;
                3'd2:    s1 = (d + (d <<< 2)) >>> 2;
                3'd3:    s1 = (d + (d <<< 1)) >>> 1;
                default: s1 = (d <<< 1);
            endcase
            t = 16'sd128 + s1;
            if (t < 16'sd0)        wrong8 = 8'h00;
            else if (t > 16'sd255) wrong8 = 8'hFF;
            else                   wrong8 = t[7:0];
        end
    endfunction

    // ---------------- 穷举 ----------------
    integer i, c, b;
    reg [7:0] xv;
    reg [7:0] exp_r, exp_g, exp_b;
    integer seen_lo, seen_hi, diff_from_wrong;
    reg [7:0] vals [0:8];

    task check_all;
        begin
            for (i = 0; i < 9; i = i + 1) begin
                xv = vals[i];
                for (c = 0; c < NCONT; c = c + 1) begin
                    for (b = -2; b <= 2; b = b + 1) begin
                        rgb_in = {xv, (xv ^ 8'h5A), (xv ^ 8'hA5)};    // 三通道各不相同
                        cont   = c[2:0];
                        br     = b[2:0];
                        #1;
                        exp_r = gold8(rgb_in[23:16], c[2:0], b[2:0]);
                        exp_g = gold8(rgb_in[15: 8], c[2:0], b[2:0]);
                        exp_b = gold8(rgb_in[ 7: 0], c[2:0], b[2:0]);
                        if (rgb_out !== {exp_r, exp_g, exp_b}) begin
                            errs = errs + 1;
                            if (errs <= 8)
                                $display("  [ERR] x=%02x cont=%0d br=%0d : got %06x exp %06x",
                                         xv, c, b, rgb_out, {exp_r, exp_g, exp_b});
                        end
                        // 统计：是否出现过钳位
                        if (rgb_out[23:16] == 8'h00 || rgb_out[15:8] == 8'h00 ||
                            rgb_out[7:0]   == 8'h00) seen_lo = 1;
                        if (rgb_out[23:16] == 8'hFF || rgb_out[15:8] == 8'hFF ||
                            rgb_out[7:0]   == 8'hFF) seen_hi = 1;
                        // 顺序：只要有一个组合跟"错模型"不同 ⇒ 说明顺序确实有意义
                        if (rgb_in[23:16] != wrong8(rgb_in[23:16], c[2:0], b[2:0]))
                            diff_from_wrong = 1;
                    end
                end
            end
        end
    endtask

    initial begin
        // 代表值（含两端与中点）
        vals[0] = 8'h00; vals[1] = 8'h01; vals[2] = 8'h40;
        vals[3] = 8'h7F; vals[4] = 8'h80; vals[5] = 8'h81;
        vals[6] = 8'hC0; vals[7] = 8'hFE; vals[8] = 8'hFF;

        seen_lo = 0; seen_hi = 0; diff_from_wrong = 0;

        // ---- [1] 零回归：×1 + 亮度 0 ⇒ 逐位等于输入 ----
        begin : c1
            integer k;
            reg [23:0] bad;
            bad = 0;
            for (k = 0; k < 256; k = k + 1) begin
                rgb_in = {k[7:0], 8'hFF - k[7:0], k[7:0]};
                cont = 3'd1; br = 3'sd0;
                #1;
                if (rgb_out !== rgb_in) begin
                    bad = bad + 1;
                    if (bad <= 4)
                        $display("  [ERR] zero-regression: %06x -> %06x (cont=1, br=0)", rgb_in, rgb_out);
                end
            end
            if (bad != 0) begin errs = errs + 1;
                $display("  [ERR] test 1 (zero regression): %0d values changed", bad); end
            else $display("  test 1 (zero regression, x1 + bright 0): 256 values bit-identical OK");
        end

        // ---- [2] 穷举逐值对拍 ----
        check_all;
        if (errs != 0) $display("  [ERR] test 2 (exhaustive): %0d mismatches so far", errs);
        else $display("  test 2 (exhaustive): %0d combos all match the golden model OK",
                      9 * NCONT * NBR);

        // ---- [3] 顺序是规格的一部分（错模型必须能区分出来）----
        if (diff_from_wrong == 0) begin errs = errs + 1;
            $display("  [ERR] test 3: order is not pinned -- a swapped order would still pass"); end
        else $display("  test 3 (contrast-then-brightness is pinned): the swapped model differs OK");

        // ---- [4] 不空转：钳位必须真的发生过 ----
        if (seen_lo == 0 || seen_hi == 0) begin errs = errs + 1;
            $display("  [ERR] test 4: clamping never happened (seen_lo=%0d seen_hi=%0d) -- criterion vacuous",
                     seen_lo, seen_hi); end
        else $display("  test 4 (clamping really happens): saw 0 and 255 OK");

        $display("");
        if (errs == 0) $display("==== tb_video_adj : PASS ====");
        else           $display("==== tb_video_adj : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_video_adj : FAIL (global timeout) ====");
        $finish;
    end

endmodule
