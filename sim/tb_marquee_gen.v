// ============================================================================
//  tb_marquee_gen.v —— [M9 阶段③] **跑马灯位移生成（含方向）** 的判据
//
//  【为什么要有它】"滚动方向可配"是阶段③ 要交的东西，而这段逻辑原来写在 `top_sp2.v`
//    里（**top 没法仿真**）⇒ 抽成 `video/marquee_gen.v` 之后才验得了。
//
//  【怎么钉】把"**规格公式**"在 tb 里**另写一遍**（不看 RTL），逐像素比对：
//      `px` = 这一轮已经挪了多少像素（0 .. span），`span` = 面板宽 + 文字宽
//      · `dir = 0`（右→左，默认）：
//          ① `px < W`      ⇒ `x_off = W - px`、`scroll = 0`
//          ② `px ≥ W`      ⇒ `x_off = 0`、`scroll = px - W`
//      · `dir = 1`（左→右）：
//          `px < W` ⇒ `x_off = px`、`scroll = 0`；`px ≥ W` ⇒ `x_off = 0`
//    ⚠ 两个方向**故意不对称**：`x_off` 是无符号的、表示不了"屏外左边"
//      ⇒ 左→右是"从左边缘开始往右走"，不是"从屏外左边进场"（设计如此，见模块头注释）。
//
//  【判据】
//    [1] dir=0 全程（px = 0..span）逐值 == 规格公式
//    [2] dir=1 全程逐值 == 规格公式
//    [3] **换行复位**：拉一拍 `i_restart` ⇒ px 立刻回 0（切图/换文案要"重新从边上进"）
//    [4] **无缝循环**：px 到 span 自动回 0，且中间**不跳**（每个 px 都出现过）
//    [5] 判据不空转：两个方向都**真的动过**（px 到过 span 附近），不是停着不动
//
//  ⚠ 把分频做小（`CLK_FREQ/PX_PER_SEC`=5）⇒ 不必真跑 25MHz/60Hz 的节奏。
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_marquee_gen;

    localparam integer W    = 16;          // 面板宽（迷你）
    localparam integer TEXT = 6;           // 文字宽
    localparam integer SPAN = W + TEXT;    // 一轮 = 22 像素

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg        restart = 0;
    reg        dir = 0;
    wire [9:0] x_off;
    wire [15:0] scroll;
    wire [11:0] px;

    marquee_gen #(
        .PANEL_W    (W),
        .CLK_FREQ   (250),                 // ★ 判据里把分频做小：250/50 = 5 拍挪 1 像素
        .PX_PER_SEC (50)
    ) dut (
        .clk(clk), .rst(rst),
        .i_restart(restart),
        .i_span   (SPAN[11:0]),
        .i_dir    (dir),
        .o_x_off  (x_off),
        .o_scroll (scroll),
        .o_px     (px)
    );

    integer errs = 0;
    integer k, last_px;
    integer seen_dir0, seen_dir1;
    reg [9:0]  x_before, x_after;

    // 规格公式（**另写一遍，不看 RTL**）
    task chk;
        input integer p;
        input        d;
        reg [9:0]  ex_off;
        reg [15:0] ex_scr;
        begin
            if (d) begin
                // ⚠ 左→右跑出右边之后必须**停在屏外**（不是回 0 —— 回了 0 就是"停在左边缘卡一会"）
                ex_off = (p >= W) ? (W + 1) : p[9:0];
                ex_scr = 16'd0;
            end else begin
                if (p >= W) begin ex_off = 10'd0; ex_scr = p - W; end
                else        begin ex_off = W - p; ex_scr = 16'd0; end
            end
            if ((x_off !== ex_off) || (scroll !== ex_scr)) begin
                errs = errs + 1;
                if (errs < 12)
                    $display("  [ERR] dir=%0d px=%0d got(x_off=%0d scr=%0d) exp(x_off=%0d scr=%0d)",
                             d, p, x_off, scroll, ex_off, ex_scr);
            end
        end
    endtask

    // 让 px 走到某个值（等它自己走）
    task wait_px;
        input integer target;
        integer g;
        begin
            g = 0;
            while ((px !== target) && (g < 10000)) begin @(posedge clk); g = g + 1; end
            if (g >= 10000) begin errs = errs + 1;
                $display("  [ERR] timeout waiting for px=%0d (now %0d, dir=%0d)", target, px, dir); end
        end
    endtask

    initial begin
        rst = 1; dir = 0;
        repeat (5) @(posedge clk);
        rst = 0;
        repeat (2) @(posedge clk);

        // ---- [1] dir = 0（右→左）：px = 0..SPAN 逐值对 ----
        seen_dir0 = 0; last_px = -1;
        dir = 0;
        for (k = 0; k <= SPAN; k = k + 1) begin
            wait_px(k);
            chk(k, 0);
            if (k == SPAN - 1 || k == W) seen_dir0 = seen_dir0 + 1;
            last_px = k;
        end
        $display("  test [1] (dir=0 right->left): px 0..%0d matches the spec formula", SPAN);

        // ---- [4] 无缝循环：到 span 自动回 0 ----
        wait_px(0);
        if (px !== 0) begin errs = errs + 1; $display("  [ERR] wrap failed"); end

        // ---- [3] 换行复位：正走着的时候拉一拍 restart ⇒ 立刻回 0 ----
        wait_px(5);
        restart = 1; @(posedge clk); restart = 0;
        repeat (2) @(posedge clk);
        if (px > 12'd1) begin errs = errs + 1;
            $display("  [ERR] restart did not reset px (now %0d)", px); end
        else $display("  test [3] (line restart): px reset to 0 OK");

        // ---- [2] dir = 1（左→右）：px = 0..SPAN 逐值对 ----
        dir = 1;
        wait_px(0);
        repeat (2) @(posedge clk);     // ⚠ 换方向后等两拍再比（组合输出有 delta 竞争）
        seen_dir1 = 0;
        for (k = 0; k <= SPAN; k = k + 1) begin
            wait_px(k);
            chk(k, 1);
            if (k == W) seen_dir1 = seen_dir1 + 1;
        end
        $display("  test [2] (dir=1 left->right): px 0..%0d matches the spec formula", SPAN);

        // ---- [5] 两个方向都得真的动过 ----
        if (seen_dir0 == 0) begin errs = errs + 1;
            $display("  [ERR] test [5]: dir=0 never reached the interesting px values"); end
        if (seen_dir1 == 0) begin errs = errs + 1;
            $display("  [ERR] test [5]: dir=1 never reached the interesting px values"); end

        // ---- [6] ★ **原地换方向**（用户板上报的）★ ----
        //   现象：正跑着翻一下方向，字**跳到最左/最右**再跑 ✗
        //   根因：两个方向共用 `px` 但映射不同（dir=0 起点 = W-px；dir=1 起点 = px）
        //   ⇒ 要求：翻方向后**屏幕上的位置不变**、只是运动反向
        dir = 0;
        wait_px(0);  repeat (2) @(posedge clk);
        wait_px(6);  repeat (2) @(posedge clk);       // 走到屏内某个位置
        x_before = x_off;
        dir = 1;     repeat (2) @(posedge clk);
        if (x_off !== x_before) begin errs = errs + 1;
            $display("  [ERR] dir flip jumped: x_off %0d -> %0d (must stay put)",
                     x_before, x_off); end
        else $display("        dir flip: position kept at x_off=%0d  OK", x_before);
        // 换向后要往**右**走（x_off 变大）
        x_after = x_off;
        repeat (3 * 5) @(posedge clk);                // DIV=5 ⇒ 大约走 3 个像素
        if (x_off <= x_after) begin errs = errs + 1;
            $display("  [ERR] after flipping to dir=1 the position did not move right (%0d -> %0d)",
                     x_after, x_off); end
        else $display("        after flip: moving right (%0d -> %0d)  OK", x_after, x_off);
        // 再翻回 dir=0 ⇒ 位置同样不许跳
        x_before = x_off;
        dir = 0;     repeat (2) @(posedge clk);
        if (x_off !== x_before) begin errs = errs + 1;
            $display("  [ERR] flip back jumped: x_off %0d -> %0d", x_before, x_off); end
        else $display("        flip back: position kept at x_off=%0d  OK", x_before);

        repeat (10) @(posedge clk);
        $display("");
        if (errs == 0) $display("==== tb_marquee_gen : PASS ====");
        else           $display("==== tb_marquee_gen : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_marquee_gen : FAIL (global timeout) ====");
        $finish;
    end

endmodule
