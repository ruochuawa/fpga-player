// ============================================================================
//  tb_acr_gen.v —— audio/acr_gen.v 的模块级仿真（ModelSim SE-64 10.1c）
//
//  检查项：
//   1) 首个节拍落在复位释放后第 521 个像素钟（25e6/48000 = 520.833… 非整数，
//      故首拍必定晚于 520、且不晚于 521）
//   2) 节拍数 = 时长 × 48kHz（长期无累积误差），相邻间隔只能是 520 或 521 拍
//   3) ACR 事件数 = 时长 × 1kHz；每个事件的 CTS 恒为 25000、N 恒为 6144
//   4) O_acr_valid 是单拍脉冲（不会连高两拍）；自检位 O_cts_anomaly 恒 0
//
//  计时口径：cyc 只在复位释放后计数（复位期置 -1，第一拍记 0），
//            所以"第 N 个像素钟"= cyc 值 N-1，期望值可直接用 floor(N×FS/PIX) 表达。
//
//  ⚠ $display 一律用英文：ModelSim 在中文 Windows 上按 GBK 写控制台，
//    源码里的 UTF-8 中文会被它替换成 '?'，日志就没法读了（注释不受影响）。
//
//  跑法见 sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps

module tb_acr_gen;

    localparam integer PIX      = 25_000_000;   // 像素钟 25MHz
    localparam integer FS       = 48_000;       // 采样率 48kHz
    localparam integer ACR_N    = 6144;
    localparam real    TCLK     = 40.0;         // 25MHz 周期
    localparam integer CYCLES   = 250_000;      // 10 ms
    // 期望拍数 = CYCLES × FS/PIX。写成 CYCLES*48/25000 是等价的约分形式，
    // 避免 CYCLES*FS 在 32 位 integer 上溢出（250000*48000 = 1.2e10）
    localparam integer EXP_TICK = CYCLES * 48 / 25_000;        // 480
    localparam integer EXP_EVT  = EXP_TICK / (ACR_N >> 7);     // 10
    localparam [19:0]  EXP_CTS  = 20'd25_000;   // = PIX*ACR_N/(128*FS)
    localparam integer FIRST_TICK = 520;        // 0 基计数下的首个节拍

    reg  clk = 1'b0;
    reg  rst = 1'b1;

    wire        tick;
    wire        acr_valid;
    wire [19:0] acr_cts;
    wire [19:0] acr_n;
    wire        anomaly;

    integer cyc;            // 复位释放后已跑周期数（0 基）
    integer tick_cnt;
    integer evt_cnt;
    integer errs;
    integer anomaly_cnt;
    integer av_prev;
    integer last_tick;
    integer gap_min;
    integer gap_max;
    integer first_tick;
    integer cts_bad;

    acr_gen #(
        .PIX_CLK_HZ (PIX),
        .AUDIO_FS   (FS),
        .ACR_N      (ACR_N)
    ) dut (
        .I_clk         (clk),
        .I_rst         (rst),
        .O_tick        (tick),
        .O_acr_valid   (acr_valid),
        .O_acr_cts     (acr_cts),
        .O_acr_n       (acr_n),
        .O_cts_anomaly (anomaly)
    );

    always #(TCLK/2) clk = ~clk;

    // ------------------------------------------------------------------
    // 监视器：计数 + 逐项判据
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            cyc = -1;                       // 复位期不计入
        end else begin
            cyc = cyc + 1;

            // ---- 节拍 ----
            if (tick) begin
                tick_cnt = tick_cnt + 1;
                if (first_tick < 0) begin
                    first_tick = cyc;
                    if (cyc != FIRST_TICK) begin
                        errs = errs + 1;
                        $display("  [ERR] first tick at cyc=%0d (exp %0d)", cyc, FIRST_TICK);
                    end
                end
                if (last_tick >= 0) begin
                    if (cyc - last_tick < gap_min) gap_min = cyc - last_tick;
                    if (cyc - last_tick > gap_max) gap_max = cyc - last_tick;
                end
                last_tick = cyc;
            end

            // ---- ACR 事件（O_acr_* 与 O_acr_valid 同为寄存器输出，同拍有效）----
            if (acr_valid) begin
                evt_cnt = evt_cnt + 1;
                if (acr_cts !== EXP_CTS) begin
                    cts_bad = cts_bad + 1;
                    errs = errs + 1;
                    $display("  [ERR] CTS=%0d (exp %0d) at cyc=%0d", acr_cts, EXP_CTS, cyc);
                end
                if (acr_n !== ACR_N[19:0]) begin
                    errs = errs + 1;
                    $display("  [ERR] N=%0d (exp %0d)", acr_n, ACR_N);
                end
                if (av_prev == 1) begin
                    errs = errs + 1;
                    $display("  [ERR] O_acr_valid high for 2 cycles at cyc=%0d", cyc);
                end
            end
            av_prev = acr_valid;

            if (anomaly) begin
                anomaly_cnt = anomaly_cnt + 1;
                errs = errs + 1;
                $display("  [ERR] O_cts_anomaly set at cyc=%0d", cyc);
            end
        end
    end

    // ------------------------------------------------------------------
    initial begin
        cyc = -1; tick_cnt = 0; evt_cnt = 0; errs = 0; anomaly_cnt = 0;
        av_prev = 0; last_tick = -1; gap_min = 99999; gap_max = 0;
        first_tick = -1; cts_bad = 0;

        repeat (5) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        wait (cyc >= CYCLES);
        rst = 1'b1;

        $display("");
        $display("==== tb_acr_gen: %0d pixel clocks (%0.1f ms @25MHz) ====",
                 CYCLES, CYCLES * TCLK / 1e6);
        $display("  first tick : cyc=%0d (exp %0d => 521st pixel clock after reset release)",
                 first_tick, FIRST_TICK);
        $display("  ticks      : %0d (exp %0d)", tick_cnt, EXP_TICK);
        $display("  tick gap   : %0d ~ %0d pixel clocks (exp 520 ~ 521)", gap_min, gap_max);
        $display("  ACR events : %0d (exp %0d)", evt_cnt, EXP_EVT);
        $display("  CTS        : bad %0d times (exp 0, value must be %0d)", cts_bad, EXP_CTS);
        $display("  N          : %0d (exp %0d)", acr_n, ACR_N);
        $display("  anomaly    : %0d times (exp 0)", anomaly_cnt);

        if (tick_cnt != EXP_TICK) begin errs = errs + 1; $display("  [ERR] tick count mismatch"); end
        if (evt_cnt  != EXP_EVT ) begin errs = errs + 1; $display("  [ERR] ACR event count mismatch"); end
        if (gap_min != 520 || gap_max != 521) begin
            errs = errs + 1;
            $display("  [ERR] tick gap mismatch (exp min=520 max=521)");
        end

        $display("");
        if (errs == 0) $display("tb_acr_gen : PASS");
        else           $display("tb_acr_gen : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

endmodule
