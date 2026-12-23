// ============================================================================
//  tb_logo_anim.v —— [M11a29] LOGO 逐帧推进的判据（ui/logo_anim.v）
//
//  【要钉住的语义（规格）】
//    [1] i_active=0 ⇒ **一个脉冲都不许有**
//    [2] i_active 从 0→1 后，先等一个 **GAP**，再发 **PULSE_MS 宽的低电平**
//    [3] 周期 = GAP + PULSE（名义 10fps）
//    [4] ★ i_pending=1 时**不推进**，并且把间隔计数按住；
//          pending 落下后**再等完整 GAP** 才发下一拍（大图只变慢、不跳帧）
//    [5] i_active 落下 ⇒ 立即停止，不遗留脉冲
//    [6] 不空转：至少真的发过 3 个脉冲
//
//  ⚠ 时钟/时长都调小：CLK=60000 ⇒ 1ms = 60 拍；GAP=2ms=120 拍；PULSE=1ms=60 拍。
//  ⚠ 时间一律用 `$time/20`（时钟周期 20ns）取，**不要读 always 里更新的 cyc**：
//     边沿事件和时钟沿同拍时，always 块可能还没执行 ⇒ 读到旧值（第一版就栽在这）。
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_logo_anim;

    localparam integer CLK_HZ    = 60000;
    localparam integer GAP_CYC   = (CLK_HZ / 1000) * 2;   // 120
    localparam integer PULSE_CYC = (CLK_HZ / 1000) * 1;   // 60
    localparam integer TOL       = 3;                     // 允许 ±3 拍

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg  active  = 1'b0;
    reg  pending = 1'b0;
    wire key_low;

    logo_anim #(
        .CLK_FREQ_HZ (CLK_HZ),
        .GAP_MS      (2),
        .PULSE_MS    (1)
    ) dut (
        .clk       (clk),
        .rst       (rst),
        .i_active  (active),
        .i_pending (pending),
        .o_key_low (key_low)
    );

    integer errs = 0;
    integer pulses = 0;
    always @(posedge key_low) pulses = pulses + 1;

    task chk_quiet; input integer n; input [8*32-1:0] why;
        integer p0;
        begin
            p0 = pulses;
            repeat (n) @(posedge clk);
            if (pulses != p0) begin
                errs = errs + 1;
                $display("  [ERR] %0s: got %0d pulse(s) (exp 0)", why, pulses-p0);
            end
        end
    endtask

    integer t0, t1, t2, w;
    reg [8*8-1:0] dummy;

    initial begin
        rst = 1; repeat (8) @(posedge clk); rst = 0; repeat (8) @(posedge clk);

        // [1] active=0 ⇒ 不许有脉冲
        active = 0; pending = 0;
        chk_quiet(500, "inactive");
        if (pulses != 0) begin errs = errs + 1; $display("  [ERR] pulses while inactive"); end
        else $display("  test [1] (no pulse while inactive): OK");

        // [2][3] active 上升 ⇒ 先 GAP，再 PULSE 宽
        t0 = $time / 20;
        active = 1;
        @(posedge key_low); t1 = $time / 20;
        if ((t1 - t0 < GAP_CYC - TOL) || (t1 - t0 > GAP_CYC + TOL + 2)) begin
            errs = errs + 1;
            $display("  [ERR] first pulse after %0d cycles (exp %0d +/- %0d)",
                     t1 - t0, GAP_CYC, TOL);
        end
        @(negedge key_low); t2 = $time / 20;
        w = t2 - t1;
        if ((w < PULSE_CYC - TOL) || (w > PULSE_CYC + TOL)) begin
            errs = errs + 1;
            $display("  [ERR] pulse width = %0d cycles (exp %0d +/- %0d)", w, PULSE_CYC, TOL);
        end
        // 第二拍：从上一个下降沿再等 GAP
        @(posedge key_low); t1 = $time / 20;
        if ((t1 - t2 < GAP_CYC - TOL) || (t1 - t2 > GAP_CYC + TOL)) begin
            errs = errs + 1;
            $display("  [ERR] gap = %0d cycles (exp %0d +/- %0d)", t1 - t2, GAP_CYC, TOL);
        end else begin
            $display("  test [2][3] (first delay=%0d, gap=%0d, pulse=%0d): OK",
                     t1 - t0, t1 - t2, PULSE_CYC);
        end
        @(negedge key_low);

        // [4] pending=1 ⇒ 不推进；pending 落下后重新等完整 GAP
        pending = 1;
        chk_quiet(GAP_CYC * 3, "pending=1");
        t0 = $time / 20;
        pending = 0;
        @(posedge key_low); t1 = $time / 20;
        if (t1 - t0 < GAP_CYC - TOL) begin
            errs = errs + 1;
            $display("  [ERR] advanced %0d cycles after pending cleared (exp >= %0d)",
                     t1 - t0, GAP_CYC - TOL);
        end else begin
            $display("  test [4] (pending holds the gap: %0d cycles): OK", t1 - t0);
        end
        @(negedge key_low);

        // [5] active 落下 ⇒ 停止
        active = 0;
        chk_quiet(GAP_CYC * 3, "active dropped");
        $display("  test [5] (stops when active drops): OK");

        // [6] 不空转
        if (pulses < 3) begin
            errs = errs + 1;
            $display("  [ERR] only %0d pulses — the test never exercised the DUT", pulses);
        end else begin
            $display("  test [6] (pulses=%0d, not empty): OK", pulses);
        end

        repeat (10) @(posedge clk);
        if (errs == 0) $display("==== tb_logo_anim : PASS ====");
        else           $display("==== tb_logo_anim : FAIL (%0d errors) ====", errs);
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_logo_anim : FAIL (global timeout) ====");
        $finish;
    end

endmodule
