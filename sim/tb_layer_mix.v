// ============================================================================
//  tb_layer_mix.v —— [M9 阶段③] **层序（谁压谁）** 的判据
//
//  【为什么要有它】任务定义 §2 阶段③ 点名要的"**混合帧逐像素对拍**"。
//    以前 `tb_osd_text` / `tb_osd_layer` **各测各的**，没有一条判据盯"两层同时开、
//    谁压谁"。层序原来是"在 top 里串出来的"（top 没法仿真）⇒ 抽成 `video/layer_mix.v`
//    之后才验得了。
//
//  【怎么搭】**全是真模块**：
//    · 叠加层 = 真 `osd_overlay`（里面是 `osd_layer` + 参数图标写手 `osd_info`）
//      —— 用 `i_src = 1`（参数图标）：它**不需要音频**就有固定的高度 ⇒ 一定会盖住像素，
//        正好用来验"两层重叠"。
//    · 文字层 = 真 `osd_text`（写一行 'A'）。
//    · **两个图层都拿同一张原始画面当底**（`layer_mix` 的用法，见它文件头）。
//    · 参考路 = **原来的串联**（`osd_overlay → osd_text`），用来钉"零回归"。
//
//  【判据】
//    [1] `order = 0`（默认）⇒ **逐位等于参考路**（原来的串联）——**零回归**
//    [2] `order = 1` ⇒ 按 cover 组合逐像素对（重叠处必须是**叠加层**的颜色）
//    [4] `order = 0` 也按 cover 组合逐像素对一遍
//    [5] **判据不空转**：四种 cover 组合都要出现过，**"两层重叠"必须真的出现**
//        （否则层序这条根本测不到 —— 上一版就是因为两条带不重叠才看不出效果）
//
//  ⚠ 面板故意开高（PH=120）：叠加层那条带是底部 **80 行**（宏 `V2_OSD_BAND_H`），
//    文字带放在它**里面** ⇒ 才会重叠。
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_layer_mix;

    // ⚠⚠ **行数必须是真实面板高（480）**：`osd_overlay` 里面的 `osd_layer` 用的是
    //    宏 `V2_H_ACTIVE/V2_V_ACTIVE`（**不能从外面传参数**），覆盖判据是
    //    `y + h >= PANEL_H(480)` ⇒ 面板矮了（比如 120 行）**永远不覆盖**。
    //    ⇒ 用一个"又窄又高"的面板：宽 64、高 480（帧小、跑得快，几何又是真的）。
    localparam integer PW = 64, PH = 480;
    localparam integer CWR = 16, CHR = 16, SCL = 1, MAXC = 4;
    localparam integer BROW = 4;                       // 文字带底边距画面底 4 行（⇒ 落在底部 80 行里）
    localparam integer BH   = CHR*SCL;
    localparam integer BTOP = PH - BROW - BH;          // = 460 ⇒ 落在叠加层那 80 行（400..479）**里面**

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg  [9:0] x, y;
    reg        de = 0, vs = 1;
    reg [23:0] base = 24'h204060;         // 原始画面（固定色，便于逐位比）
    reg        order = 0;

    // ---- 文字层写口 ----
    reg        wr_en = 0, line_clr = 0;
    reg [6:0]  wr_idx = 0;
    reg [9:0]  wr_glyph = 0;

    wire [23:0] txt_out, ovl_out, mix_out, ser_out;
    wire        txt_cover, ovl_cover;

    // ★ 两个图层都拿**同一张原始画面**当底（layer_mix 的要求）
    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(24'hFF0000)
    ) u_txt (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(base),
        .i_en(1'b1), .i_has_text(1'b1), .i_scroll_x(16'd0), .i_x_off(10'd0),
        .i_wr_en(wr_en), .i_wr_idx(wr_idx), .i_wr_glyph(wr_glyph), .i_line_clr(line_clr),
        .o_rgb(txt_out), .o_cover(txt_cover), .o_in_band(), .o_clr_busy()
    );

    // ---- 叠加层：真 osd_overlay，用"参数图标"那一路（不需要音频就会盖住像素）----
    osd_overlay u_ovl (
        .clk           (clk),
        .rst           (rst),
        .i_de          (de),
        .i_vs          (vs),
        .i_rgb         (base),
        .i_en          (1'b1),
        .i_src         (1'b1),            // 1 = 参数图标（固定高度 ⇒ 一定覆盖）
        .i_gear        (2'd1),
        .i_mode        (1'b0),
        .i_img         (5'd0),
        .i_adj_item    (4'd0),          // ★ [M11a13] 4 位
                                        // ★ [M10g] **必须写 3 位**（口是 3 位）：写 `2'd0` 的话
                                        //   ModelSim 会把第 3 位填 **Z**（不是零扩展）⇒ 一路 X
                                        //   （同族坑见 tb_osd_layer 那里的注释）
        .i_adj_val     (3'd1),
        .i_audio_valid (1'b0),
        .i_audio_l     (24'h000000),
        .o_rgb         (ovl_out),
        .o_front_buf   (),
        .o_cover       (ovl_cover)
    );

    layer_mix u_mix (
        .i_base      (base),
        .i_ovl_rgb   (ovl_out),
        .i_ovl_cover (ovl_cover),
        .i_txt_rgb   (txt_out),
        .i_txt_cover (txt_cover),
        .i_order     (order),
        .o_rgb       (mix_out)
    );

    // ---- 参考路：**原来的串联**（叠加层先、文字后）----
    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(24'hFF0000)
    ) u_txt_ser (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(ovl_out),   // ← 底图 = 叠加层输出
        .i_en(1'b1), .i_has_text(1'b1), .i_scroll_x(16'd0), .i_x_off(10'd0),
        .i_wr_en(wr_en), .i_wr_idx(wr_idx), .i_wr_glyph(wr_glyph), .i_line_clr(line_clr),
        .o_rgb(ser_out), .o_cover(), .o_in_band(), .o_clr_busy()
    );

    // ------------------------------------------------------------------
    integer errs = 0;
    integer cx, cy, i;
    integer both_c, only_txt, only_ovl, none_c, bad;
    reg [23:0] got;
    reg        got_txt_c, got_ovl_c;

    // 扫一帧：既跟参考路比（opt_ser=1），也按 cover 组合逐像素对
    task scan_frame;
        input opt_ser;
        begin
            both_c = 0; only_txt = 0; only_ovl = 0; none_c = 0; bad = 0;
            vs = 0; de = 0; @(posedge clk); @(posedge clk);
            vs = 1; @(posedge clk);
            for (y = 0; y < PH; y = y + 1) begin
                @(posedge clk); de = 1;
                for (x = 0; x < PW; x = x + 1) begin
                    @(negedge clk);                        // 在 negedge 采组合输出（当拍值）
                    got       = mix_out;
                    got_txt_c = txt_cover;
                    got_ovl_c = ovl_cover;
                    if (opt_ser && (mix_out !== ser_out)) begin
                        bad = bad + 1;
                        if (bad <= 4)
                            $display("  [ERR] vs legacy series: x=%0d y=%0d mix=%06x ser=%06x",
                                     x, y, mix_out, ser_out);
                    end
                    if (got_txt_c && got_ovl_c) begin
                        both_c = both_c + 1;
                        // 重叠处：文字在上 ⇒ 文字色；文字在下 ⇒ 叠加层色
                        if (got !== (order ? ovl_out : txt_out)) begin
                            bad = bad + 1;
                            if (bad <= 4)
                                $display("  [ERR] both-covered: x=%0d y=%0d got=%06x exp=%06x (order=%0d)",
                                         x, y, got, order ? ovl_out : txt_out, order);
                        end
                    end else if (got_txt_c) begin
                        only_txt = only_txt + 1;
                        if (got !== txt_out) begin bad = bad + 1;
                            if (bad <= 4) $display("  [ERR] txt-only: x=%0d y=%0d got=%06x exp=%06x",
                                                   x, y, got, txt_out); end
                    end else if (got_ovl_c) begin
                        only_ovl = only_ovl + 1;
                        if (got !== ovl_out) begin bad = bad + 1;
                            if (bad <= 4) $display("  [ERR] ovl-only: x=%0d y=%0d got=%06x exp=%06x",
                                                   x, y, got, ovl_out); end
                    end else begin
                        none_c = none_c + 1;
                        if (got !== base) begin bad = bad + 1;
                            if (bad <= 4) $display("  [ERR] none-covered: x=%0d y=%0d got=%06x exp=%06x",
                                                   x, y, got, base); end
                    end
                end
                de = 0;
            end
            @(posedge clk);
        end
    endtask

    integer prev_both, prev_txt;

    initial begin
        rst = 1; line_clr = 0;
        repeat (20) @(posedge clk);
        rst = 0;
        // ⚠ 等**上电清表**跑完（`V2_OSD_RAM_DEPTH`=1024 拍）+ 至少两帧 —— 清表期间的
        //   "写"是**清 0**，这时候去读表拿到的全是 0（第一版就栽在这）
        repeat (1400) @(posedge clk);
        repeat (2) @(posedge clk);

        // 写一行 'A'（序号 33）
        line_clr = 1; @(posedge clk); line_clr = 0;
        repeat (20) @(posedge clk);
        wr_idx = 7'd0; wr_glyph = 10'd33; wr_en = 1; @(posedge clk); wr_en = 0;
        repeat (10) @(posedge clk);

        // ---- [1] order = 0：逐位等于"原来的串联"（零回归）----
        order = 0;
        repeat (8) @(posedge clk);
        scan_frame(1'b1);
        if (bad != 0) begin errs = errs + 1;
            $display("  [ERR] test 1 (order=0 vs legacy series): %0d pixels differ", bad); end
        else $display("  test 1 (order=0 vs legacy series): bit-identical OK");
        prev_both = both_c; prev_txt = only_txt;

        // ---- [2] order = 1：按 cover 组合逐像素对 ----
        order = 1;
        repeat (8) @(posedge clk);
        scan_frame(1'b0);
        if (bad != 0) begin errs = errs + 1;
            $display("  [ERR] test 2 (order=1 priority): %0d pixels wrong", bad); end
        else $display("  test 2 (order=1 priority): pixel-exact OK");

        // ---- [4] order = 0 也按组合对一遍 ----
        order = 0;
        repeat (8) @(posedge clk);
        scan_frame(1'b0);
        if (bad != 0) begin errs = errs + 1;
            $display("  [ERR] test 4 (order=0 combos): %0d pixels wrong", bad); end
        else $display("  test 4 (order=0 combos): pixel-exact OK");

        // ---- [5] 不空转 ----
        $display("  cover combos seen: both=%0d txt-only=%0d ovl-only=%0d none=%0d",
                 both_c, only_txt, only_ovl, none_c);
        if (both_c == 0) begin errs = errs + 1;
            $display("  [ERR] test 5: no pixel is covered by BOTH layers -- priority untested"); end
        // ⚠ 本 tb 里文字带**整个落在波形带里** ⇒ 文字像素**应该全部**是"两层都有"
        //   （`txt-only` 本来就是 0，别拿它当"文字没画"的证据 —— 第一版就误判了）
        if ((both_c + only_txt) == 0) begin errs = errs + 1;
            $display("  [ERR] test 5: text layer drew nothing at all"); end
        if (none_c == 0) begin errs = errs + 1;
            $display("  [ERR] test 5: no uncovered pixel -- passthrough untested"); end

        $display("  [probe] layer_ram[0]=%0d [1]=%0d [512]=%0d [513]=%0d front_buf=%b",
                 u_ovl.u_layer.layer_ram[0], u_ovl.u_layer.layer_ram[1],
                 u_ovl.u_layer.layer_ram[512], u_ovl.u_layer.layer_ram[513],
                 u_ovl.u_layer.front_buf);
        repeat (20) @(posedge clk);
        $display("");
        if (errs == 0) $display("==== tb_layer_mix : PASS ====");
        else           $display("==== tb_layer_mix : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== tb_layer_mix : FAIL (global timeout) ====");
        $finish;
    end

endmodule
