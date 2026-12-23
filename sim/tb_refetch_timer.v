// ============================================================================
//  tb_refetch_timer.v —— [M10e] 老化重装节拍的判据（media/refetch_timer.v）
//
//  【要钉住的语义（这是规格，不是实现）】
//    ① **空闲满 TICKS 拍 ⇒ 给恰好一拍 `o_tick`**，然后重新数
//    ② **`i_busy` 拉高 ⇒ 计数立刻清零**（冷却**重新开始**）
//    ③ ★★ 核心：**两次 tick 之间的"空闲窗口"恒等于 TICKS，与"忙了多久"无关**
//       —— 用户 2026-10-16 要的就是这个：大图（重装 ~6.1s）也要留出**一样的切图时间**
//    ④ `i_busy` **一直高** ⇒ **永远不出 tick**（别在人家重装的时候再踹一脚）
//    ⑤ 不空转
//
//  ⚠ 判据里 TICKS 调得很小（几拍）⇒ 不用真跑 2.5 亿拍。
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_refetch_timer;

    localparam integer TICKS = 5;               // 判据里用 5 拍当"冷却"

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg  busy = 1'b0;
    wire tick;

    refetch_timer #(.TICKS(TICKS)) dut (
        .clk(clk), .rst(rst), .i_busy(busy), .o_tick(tick)
    );

    integer errs = 0;
    integer n_tick = 0;                          // 一共多少拍 tick
    integer t_first = -1, t_last = -1;           // 第 1 / 最后一拍 tick 的时刻
    integer cyc = 0;                             // 拍数（从 rst 放开算起）
    reg     tick_d;

    // 边沿检测 + 计时（在"拍数"这个统一时基上数，好算间隔）
    always @(posedge clk) begin
        if (!rst) begin
            cyc = cyc + 1;
            tick_d <= tick;
            if (tick && !tick_d) begin
                n_tick = n_tick + 1;
                if (t_first < 0) t_first = cyc;
                t_last = cyc;
            end
        end else begin
            cyc = 0;
        end
    end

    task adv; input integer n; begin repeat (n) @(posedge clk); end endtask

    initial begin
        rst = 1; adv(6); rst = 0; adv(2);

        // ================================================================
        // [1] 空闲满 TICKS ⇒ 恰好一拍 tick；周期 = TICKS+1（判据里 = 6）
        // ================================================================
        begin : c1
            integer c0, c1, d0, d1;
            d0 = n_tick; c0 = cyc;
            // 等两个 tick
            while (n_tick < d0 + 1 && cyc - c0 < 100) @(posedge clk);
            c1 = cyc;
            while (n_tick < d0 + 2 && cyc - c0 < 100) @(posedge clk);
            d1 = cyc - c1;
            if (d1 != TICKS + 1) begin errs = errs + 1;
                $display("  [ERR] [1] idle period = %0d cycles (exp %0d)", d1, TICKS + 1); end
            else $display("  test [1] (idle for %0d cycles => one tick every %0d cycles): OK",
                          TICKS, TICKS + 1);
        end

        // ================================================================
        // [2] busy 一直高 ⇒ 长时间**一拍都不给**
        // ================================================================
        begin : c2
            integer d0;
            busy = 1'b1; adv(2);
            d0 = n_tick;
            adv(200);                                  // 远比 TICKS 长
            if (n_tick != d0) begin errs = errs + 1;
                $display("  [ERR] [2] ticked %0d times while busy was held high", n_tick - d0); end
            else $display("  test [2] (busy held high => never ticks): OK");
            busy = 1'b0; adv(2);
        end

        // ================================================================
        // [3] ★★ 核心：**忙多久不影响空闲窗口**
        //     忙 M 拍 ⇒ 每两次 tick 的间隔 = M + (TICKS+1)，空闲部分**恒为 TICKS+1**
        //     用小图（忙 3 拍）和大图（忙 60 拍）各测一遍，比"空闲部分"
        // ================================================================
        begin : c3
            integer d0, c0, idle_s, idle_big;
            // ---- "小图"：忙 3 拍 ----
            busy = 1'b1; adv(3); busy = 1'b0;
            c0 = cyc; d0 = n_tick;
            while (n_tick == d0 && cyc - c0 < 100) @(posedge clk);
            idle_s = cyc - c0;
            adv(20);                                     // 先跑一段，别和下一段贴在一起
            // ---- "大图"：忙 60 拍（重装久得多）----
            busy = 1'b1; adv(60); busy = 1'b0;
            c0 = cyc; d0 = n_tick;
            while (n_tick == d0 && cyc - c0 < 200) @(posedge clk);
            idle_big = cyc - c0;
            if (idle_s !== idle_big) begin errs = errs + 1;
                $display("  [ERR] [3] idle window differs: short-busy=%0d long-busy=%0d -- MUST be equal",
                         idle_s, idle_big); end
            else if ((idle_s < TICKS) || (idle_s > TICKS + 2)) begin errs = errs + 1;
                $display("  [ERR] [3] idle window = %0d (exp ~%0d)", idle_s, TICKS + 1); end
            else $display("  test [3] (same idle window for a 3-cycle and a 60-cycle busy): OK  (%0d cycles)",
                          idle_s);
        end

        // ================================================================
        // [4] busy 打断 ⇒ 冷却**重新开始**（不是接着数）
        // ================================================================
        begin : c4
            integer c0, d0, el;
            busy = 1'b0; adv(TICKS - 1);        // 数到差一点
            busy = 1'b1; adv(1);                // ★ 打断一拍
            busy = 1'b0;
            c0 = cyc; d0 = n_tick;
            while (n_tick == d0 && cyc - c0 < 100) @(posedge clk);
            el = cyc - c0;
            if (el < TICKS + 1) begin errs = errs + 1;
                $display("  [ERR] [4] after being interrupted the cooldown did NOT restart (waited only %0d)", el); end
            else $display("  test [4] (an interruption restarts the whole cooldown): OK  (%0d cycles)", el);
        end

        // ================================================================
        // [5] 不空转
        // ================================================================
        if (n_tick == 0) begin errs = errs + 1;
            $display("  [ERR] [5] no tick ever seen"); end

        adv(10);
        $display("");
        if (errs == 0) $display("==== tb_refetch_timer : PASS ====");
        else           $display("==== tb_refetch_timer : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_refetch_timer : FAIL (global timeout) ====");
        $finish;
    end

endmodule
