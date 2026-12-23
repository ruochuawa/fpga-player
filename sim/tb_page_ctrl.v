// ============================================================================
//  tb_page_ctrl.v —— KEY3 切页 / 长按 的判据（ui/page_ctrl.v）
//
//  【为什么要有它】**同一类坑连踩三次**（KEY4 两次、KEY3 一次）：
//    `key_press_debounce` 的 **`press_pulse` 是"按下沿就给一拍、不区分短/长"**
//    ⇒ 谁用它、谁就不能再有长按语义，否则**一次长按干两件事**。
//    板上现象（2026-10-15 用户报的）：**长按 KEY3 关时间戳，页号也被翻了一下**。
//
//  【判据】
//    [1] 短按（按住 < 长按阈值）松手 ⇒ 页号 **+1**，且**没有长按脉冲**
//    [2] ★ 长按（按住 ≥ 长按阈值）松手 ⇒ **页号一动不动**，且**给出一拍长按脉冲** ★
//    [3] 长按**不许**在按住期间反复给脉冲（一次按住只给一次）
//    [4] 页号循环：数满 `N_PAGE` 次短按回到 P0
//    [5] 判据不空转：短按至少真的切过一次页、长按至少真的给过一次脉冲
//
//  ⚠ 时钟/时长都调小（`CLK_FREQ_HZ` 取 60000 ⇒ 每 ms = 60 拍；`LONG_MS` = 1 ⇒ 阈值 60 拍）
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_page_ctrl;

    localparam integer CLK_HZ   = 60000;
    localparam integer LONG_CYC = (CLK_HZ / 1000) * 1;      // 长按阈值 = 60 拍
    localparam integer NPAGE    = 3;    // ★ [M11a27] 与 params/display_params.vh 的 `V2_NUM_PAGES` 保持一致
                                        //   （2026-10-17 起只留 P0/P1/P2 三页）

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg        key = 1'b1;                   // KEY3：松开 = 1、按下 = 0
    reg        hold = 1'b0;                  // ★ [M11a21] 1 = 菜单开着（短按不切页）
    wire [3:0] page;
    wire       key_long, key_short;

    integer long_cnt = 0, short_cnt = 0;
    always @(posedge clk) if (!rst && key_long)  long_cnt  = long_cnt  + 1;
    always @(posedge clk) if (!rst && key_short) short_cnt = short_cnt + 1;

    page_ctrl #(
        .N_PAGE(NPAGE), .CLK_FREQ_HZ(CLK_HZ), .DEBOUNCE_MS(0), .LONG_MS(1), .INST_ID(0)
    ) dut (
        .clk(clk), .rst(rst), .i_key(key), .i_hold(hold),
        .o_page(page), .o_key_long(key_long), .o_key_short(key_short)
    );

    integer errs = 0, i;
    integer short_ok, long_ok;

    task do_press;                  // 按住 n 拍再松手，等防抖过去
        input integer n;
        begin
            @(negedge clk); key = 1'b0;
            repeat (n) @(posedge clk);
            @(negedge clk); key = 1'b1;
            repeat (30) @(posedge clk);
        end
    endtask

    initial begin
        rst = 1;
        repeat (5) @(posedge clk);
        rst = 0;
        repeat (5) @(posedge clk);

        // ---- [1] 短按 ⇒ 页号 +1、无长按脉冲 ----
        begin : c1
            reg [3:0] p0;
            integer l0;
            p0 = page; l0 = long_cnt;
            do_press(LONG_CYC - 20);            // 40 拍 < 60 拍 ⇒ 短按
            if (page !== p0 + 4'd1) begin errs = errs + 1;
                $display("  [ERR] short press did not advance the page (%0d -> %0d)", p0, page); end
            else short_ok = 1;
            if (long_cnt != l0) begin errs = errs + 1;
                $display("  [ERR] short press also emitted a long pulse"); end
            else $display("  test [1] (short = page+1, no long pulse): OK");
        end

        // ---- [2][3] ★ 长按 ⇒ 页号不许动、只给一拍长按脉冲 ★ ----
        begin : c2
            reg [3:0] p0;
            integer l0;
            p0 = page; l0 = long_cnt;
            do_press(LONG_CYC + 40);            // 100 拍 > 60 拍 ⇒ 长按
            if (page !== p0) begin errs = errs + 1;
                $display("  [ERR] LONG press changed the page (%0d -> %0d) -- press_pulse must NOT be used",
                         p0, page); end
            else $display("  test [2] (long = page unchanged): OK");
            if (long_cnt != l0 + 1) begin errs = errs + 1;
                $display("  [ERR] long press gave %0d long pulses (exp exactly 1)", long_cnt - l0); end
            else long_ok = 1;
        end

        // ---- [4] 循环：再短按 (N_PAGE-1) 次应当回到 P0 ----
        begin : c4
            reg [3:0] p0;
            p0 = page;
            for (i = 0; i < (NPAGE - 1); i = i + 1) do_press(LONG_CYC - 20);
            // ⚠ 期望值 = (起点 + 按的次数) mod 页数（不是"回到起点" —— 起点不是 0 页）
            if (page !== ((p0 + (NPAGE - 1)) % NPAGE)) begin errs = errs + 1;
                $display("  [ERR] page wrap: %0d short presses from %0d landed on %0d (exp %0d)",
                         NPAGE - 1, p0, page, (p0 + (NPAGE - 1)) % NPAGE); end
            else $display("  test [4] (wrap after %0d short presses): OK", NPAGE - 1);
            // 再按一次 ⇒ 正常 +1（验证钳位没卡死）
            begin : c4b
                reg [3:0] p1;
                p1 = page;
                do_press(LONG_CYC - 20);
                if (page !== ((p1 + 4'd1) % NPAGE)) begin errs = errs + 1;
                    $display("  [ERR] page stuck after wrap (%0d -> %0d)", p1, page); end
            end
        end

        // ---- [6] ★ [M11a21] 菜单开着（i_hold=1）⇒ 短按**不切页**，但**短按脉冲照给** ----
        //   （菜单要用这一拍做"反切"；如果把它吞掉，菜单里就没有反切了）
        begin : c6
            reg [3:0] p0;
            integer s0;
            hold = 1'b1;
            p0 = page; s0 = short_cnt;
            do_press(LONG_CYC - 20);
            if (page !== p0) begin errs = errs + 1;
                $display("  [ERR] hold=1: short press still moved the page (%0d -> %0d)", p0, page); end
            if ((short_cnt != s0 + 1)) begin errs = errs + 1;
                $display("  [ERR] hold=1: the short pulse was swallowed (menus lose reverse)"); end
            else $display("  test [6] (hold: page frozen, short pulse still emitted): OK");
            hold = 1'b0;
            p0 = page;
            do_press(LONG_CYC - 20);
            if (page !== ((p0 + 4'd1) % NPAGE)) begin errs = errs + 1;
                $display("  [ERR] hold released: page did not resume (%0d -> %0d)", p0, page); end
            else $display("  test [6b] (hold released: page advances again): OK");
        end

        // ---- [5] 不空转 ----
        if (short_ok != 1) begin errs = errs + 1; $display("  [ERR] test [5]: no short press ever worked"); end
        if (long_ok  != 1) begin errs = errs + 1; $display("  [ERR] test [5]: no long press ever worked"); end

        repeat (10) @(posedge clk);
        $display("");
        if (errs == 0) $display("==== tb_page_ctrl : PASS ====");
        else           $display("==== tb_page_ctrl : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_page_ctrl : FAIL (global timeout) ====");
        $finish;
    end

endmodule
