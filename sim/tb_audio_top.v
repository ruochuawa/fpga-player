// ============================================================================
//  tb_audio_top.v —— audio/audio_top.v 的模块级仿真（ModelSim SE-64 10.1c）
//
//  检查项（对应《阶段2 方案》§3.5 决策 1、3）：
//   1) 采样输出严格按 48kHz 节拍走：O_audio_valid 的个数 = 时长 × 48kHz，
//      **与音源有没有在给数无关**
//   2) 音源来了 → 下一次节拍送出该采样（L/R 各自独立跟随）
//   3) 音源断供 → 保持上一个采样（不是清零），节拍照走
//   4) 一个采样都还没来时 → 输出 0（静音）
//   5) ACR 从 audio_top 原样透传：事件数、CTS=25000、N=6144、自检位恒 0
//
//  激励：源采样只在"观察到 valid 后第 200 拍"投递（远离下一次节拍），
//        避免激励与节拍同拍造成判定歧义。同拍只会让数据晚一个采样周期，
//        该情形由 tb_acr_gen 与黄金模型覆盖，这里不做断言。
//
//  ⚠ $display 一律用英文：ModelSim 在中文 Windows 上按 GBK 写控制台，
//    源码里的 UTF-8 中文会被它替换成 '?'，日志就没法读了（注释不受影响）。
//
//  跑法见 sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps

module tb_audio_top;

    localparam real    TCLK      = 40.0;        // 25MHz
    localparam integer CYCLES    = 25_000;      // 1 ms
    localparam integer EXP_VALID = CYCLES * 48 / 25_000;   // 48
    localparam integer EXP_EVT   = EXP_VALID / 48;         // 1（1kHz 事件）
    localparam [19:0]  EXP_CTS   = 20'd25_000;
    localparam integer SRC_ON    = 2_000;       // 源开始供数的周期
    localparam integer SRC_OFF   = 15_000;      // 源停止供数的周期
    localparam integer SRC_LAG   = 200;         // 观察到 valid 后多久投递一个源采样

    reg clk = 1'b0;
    reg rst = 1'b1;

    reg         src_valid = 1'b0;
    reg  [23:0] src_left  = 24'd0;
    reg  [23:0] src_right = 24'd0;

    wire        O_audio_valid;
    wire [23:0] O_left;
    wire [23:0] O_right;
    wire        O_acr_valid;
    wire [19:0] O_acr_cts;
    wire [19:0] O_acr_n;
    wire        O_cts_anomaly;

    audio_top #(
        .PIX_CLK_HZ (25_000_000),
        .AUDIO_FS   (48_000),
        .ACR_N      (6144)
    ) dut (
        .I_pix_clk     (clk),
        .I_rst         (rst),
        .I_src_valid   (src_valid),
        .I_src_left    (src_left),
        .I_src_right   (src_right),
        .O_audio_valid (O_audio_valid),
        .O_left        (O_left),
        .O_right       (O_right),
        .O_acr_valid   (O_acr_valid),
        .O_acr_cts     (O_acr_cts),
        .O_acr_n       (O_acr_n),
        .O_cts_anomaly (O_cts_anomaly)
    );

    always #(TCLK/2) clk = ~clk;

    integer cyc;
    integer valid_cnt;
    integer evt_cnt;
    integer src_cnt;
    integer errs;
    integer hold_changes;                   // 断供阶段数据变化的次数（期望 ≤1）
    reg [23:0] last_l, last_r;              // 最近投递的源采样
    reg [23:0] prev_l;
    reg        delivered;

    reg        src_pending;
    integer    src_cyc;

    // ------------------------------------------------------------------
    // 源激励在 negedge 投递：保证 DUT 在下一个 posedge 采到稳定值（避免竞争）
    // ------------------------------------------------------------------
    always @(negedge clk) begin
        src_valid = 1'b0;
        if (src_pending && (cyc == src_cyc)) begin
            src_valid   = 1'b1;
            src_left    = 24'd1000 + src_cnt;       // 单调递增，便于判"保持"
            src_right   = 24'h100000 + src_cnt;
            src_cnt     = src_cnt + 1;
            src_pending = 1'b0;
        end
    end

    // ------------------------------------------------------------------
    // 监视 + 判定
    // ------------------------------------------------------------------
    always @(posedge clk) begin
        if (rst) begin
            cyc = -1;
        end else begin
            cyc = cyc + 1;

            if (src_valid) begin
                last_l    = src_left;
                last_r    = src_right;
                delivered = 1'b1;
            end

            if (O_audio_valid) begin
                valid_cnt = valid_cnt + 1;

                if (!delivered) begin
                    if (O_left !== 24'd0 || O_right !== 24'd0) begin
                        errs = errs + 1;
                        $display("  [ERR] cyc=%0d: no source yet but L/R=%h/%h (exp 0/0)",
                                 cyc, O_left, O_right);
                    end
                end else begin
                    if (O_left !== last_l || O_right !== last_r) begin
                        errs = errs + 1;
                        $display("  [ERR] cyc=%0d: L/R=%h/%h (exp %h/%h)",
                                 cyc, O_left, O_right, last_l, last_r);
                    end
                    if (cyc > SRC_OFF && O_left !== prev_l) hold_changes = hold_changes + 1;
                end
                prev_l = O_left;

                // 安排下一次源投递
                if (cyc >= SRC_ON && cyc <= SRC_OFF) begin
                    src_pending = 1'b1;
                    src_cyc     = cyc + SRC_LAG;
                end
            end

            // ACR 透传
            if (O_acr_valid) begin
                evt_cnt = evt_cnt + 1;
                if (O_acr_cts !== EXP_CTS) begin
                    errs = errs + 1;
                    $display("  [ERR] ACR CTS=%0d (exp %0d)", O_acr_cts, EXP_CTS);
                end
                if (O_acr_n !== 20'd6144) begin
                    errs = errs + 1;
                    $display("  [ERR] ACR N=%0d (exp 6144)", O_acr_n);
                end
            end
            if (O_cts_anomaly) begin
                errs = errs + 1;
                $display("  [ERR] cyc=%0d: O_cts_anomaly set", cyc);
            end
        end
    end

    // ------------------------------------------------------------------
    initial begin
        cyc = -1; valid_cnt = 0; evt_cnt = 0; src_cnt = 0; errs = 0; hold_changes = 0;
        src_pending = 1'b0; src_cyc = 0; delivered = 1'b0;
        last_l = 24'd0; last_r = 24'd0; prev_l = 24'd0;

        repeat (5) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        wait (cyc >= CYCLES);
        rst = 1'b1;

        $display("");
        $display("==== tb_audio_top: %0d pixel clocks (%0.2f ms @25MHz) ====",
                 CYCLES, CYCLES * TCLK / 1e6);
        $display("  samples out : %0d (exp %0d = duration x 48kHz, independent of source)",
                 valid_cnt, EXP_VALID);
        $display("  src beats   : %0d (window cyc %0d~%0d)", src_cnt, SRC_ON, SRC_OFF);
        $display("  hold change : %0d times after src stops (exp <=1 = holds last sample)",
                 hold_changes);
        $display("  ACR events  : %0d (exp %0d), CTS=%0d N=%0d", evt_cnt, EXP_EVT,
                 O_acr_cts, O_acr_n);

        if (valid_cnt != EXP_VALID) begin errs = errs + 1; $display("  [ERR] sample count mismatch"); end
        if (evt_cnt   != EXP_EVT  ) begin errs = errs + 1; $display("  [ERR] ACR event count mismatch"); end
        if (src_cnt < 20) begin
            errs = errs + 1; $display("  [ERR] too few source beats - stimulus not running");
        end
        if (hold_changes > 1) begin
            errs = errs + 1; $display("  [ERR] output did not hold the last sample");
        end

        $display("");
        if (errs == 0) $display("tb_audio_top : PASS");
        else           $display("tb_audio_top : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

endmodule
