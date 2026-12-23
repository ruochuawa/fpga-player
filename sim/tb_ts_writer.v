// ============================================================================
//  tb_ts_writer.v —— [M9-d] 时间戳带"计时 + 写手"的判据（video/ts_writer.v）
//
//  【怎么钉】RTL 里计时用的是 **BCD 进位链**（个位/十位各一个 0~9 的寄存器）；
//    判据这边**故意换一种实现**：tb 自己数**总秒数**，再用 **整除** 算
//      `HH = (总秒/3600) mod 24`、`MM = (总秒/60) mod 60`、`SS = 总秒 mod 60`
//    ⇒ 两边是完全不同的算法，**进位写错、十位/个位接反、'0' 的序号算错**都会被抓出来。
//    （真值源是"时间戳就是时分秒"这条**规格公式**，不是从 RTL 抄的。）
//
//  【判据】
//    [1] 上电第一笔必须是 `00:00:00`（不能等 1 秒才出现）
//    [2] ★ **`i_clr_busy = 1` 期间一个字都不许写** ★ ——
//        这是 2026-10-13 板上"字幕一个字都没有"的根因（写完被上电清行擦掉）
//    [3] 每来一次秒脉冲（`TICK_DIV` 拍）**恰好写一整行 8 个字符**，且**按 0..7 的顺序**写
//    [4] 每一行的 8 个字符**逐字符等于黄金模型**（含 `:` 两个冒号）
//    [5] 跨进位点逐行对：9→10、59→60、3599→3600、86399 之后**封住不动**（23:59:59）
//    [6] `o_has_text` 恒 1（这条带一直显示）；`o_secs` 的诊断秒数对得上
//
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_ts_writer;

    // ⚠ 判据里把"1 秒"缩成 32 拍（真值是 2500 万）。**不能太短**：
    //   一次写入要 ~11 拍（快照 + 8 个字），秒脉冲要是落在写入中间，
    //   那一行就是"半个旧半个新"——RTL 有快照顶着不会错，但 tb 的
    //   逐字符比较会跟测试节奏打架（第一版就是栽在这）。32 > 11 ✓
    localparam integer TDIV = 32;
    localparam integer MAXC = 8;           // HH:MM:SS

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;                 // 20ns 一拍（只验逻辑，不验真实频率）

    // ---- 模拟 osd_text 的 `o_clr_busy`：上电头 25 拍还在清行 ----
    reg clr_busy = 1'b1;
    integer clr_cnt = 0;

    wire        wr_en, has_text;
    wire [6:0]  wr_idx;
    wire [`V2_M9_GLYPH_W-1:0] wr_glyph;
    wire [17:0] secs;
    wire [1:0]  st;

    ts_writer #(.TICK_DIV(TDIV), .MAX_CH(MAXC)) dut (
        .clk(clk), .rst(rst), .i_clr_busy(clr_busy),
        .o_wr_en(wr_en), .o_wr_idx(wr_idx), .o_wr_glyph(wr_glyph),
        .o_has_text(has_text), .o_secs(secs), .o_state(st)
    );

    // ------------------------------------------------------------------
    //  [7] 两份字模表（**时间戳小表** / **大字库**）对拍
    //    小表的 `0`~`9`、`:` 必须与大字库里同一批字**逐行相同** ——
    //    不同的只是**编号**（小表 0~9/10；大字库里数字在 16~25、`:` 在 26）。
    //    ⚠ 这就是"成对模块"的判据：小表漏字、或两份表的点阵不是同源，都会被抓出来。
    // ------------------------------------------------------------------
    reg  [13:0] ts_addr  = 14'd0;
    reg  [13:0] big_addr = 14'd0;
    wire [15:0] ts_data, big_data;
    osd_font_ts u_tsf  (.clk(clk), .addr(ts_addr),  .data(ts_data));
    osd_font16  u_bigf (.clk(clk), .addr(big_addr), .data(big_data), .nglyph());

    integer pair_errs = 0;
    initial begin : chk_pair
        integer g, rr;
        reg [9:0]  gi_big;
        reg [15:0] ts_row, big_row;
        repeat (5) @(posedge clk);
        for (g = 0; g < 11; g = g + 1) begin
            for (rr = 0; rr < 16; rr = rr + 1) begin
                ts_addr  = {6'd0, g[3:0], rr[3:0]};                  // {10 位序号, 4 位行号}
                gi_big   = (g < 10) ? (10'd16 + g[9:0]) : 10'd26;    // 大字库里的编号
                big_addr = {gi_big, rr[3:0]};
                @(posedge clk); @(posedge clk);                      // 同步读：等 2 拍
                ts_row = ts_data; big_row = big_data;
                if (ts_row !== big_row) begin
                    pair_errs = pair_errs + 1;
                    if (pair_errs <= 6)
                        $display("  [ERR] pair: glyph %0d row %0d  ts=%04x big=%04x",
                                 g, rr, ts_row, big_row);
                end
            end
        end
        if (pair_errs == 0)
            $display("  test [7] (two font tables agree): 11 glyphs x 16 rows OK");
        else
            $display("  [ERR] test [7]: %0d rows differ between the two font tables", pair_errs);
    end

    // ------------------------------------------------------------------
    //  黄金模型：总秒数 → 8 个字形序号
    //    ★ 序号按**时间戳专用小表** `osd_font_ts` 的约定：**0~9 = 数字本身，10 = `:`**
    //      （不是大字库那套"16+数字"—— 两份表的编号不一样，这正是下面 [7] 要盯的）
    // ------------------------------------------------------------------
    reg [`V2_M9_GLYPH_W-1:0] exp_g [0:7];
    task calc_expect;
        input integer total;
        integer hh, mm, ss;
        begin
            if (total > 86399) total = 86399;          // 封顶（规格：23:59:59 之后不动）
            hh = (total / 3600) % 24;
            mm = (total / 60) % 60;
            ss = total % 60;
            exp_g[0] = hh / 10;
            exp_g[1] = hh % 10;
            exp_g[2] = 10'd10;                          // ':'（小表第 10 号）
            exp_g[3] = mm / 10;
            exp_g[4] = mm % 10;
            exp_g[5] = 10'd10;                          // ':'
            exp_g[6] = ss / 10;
            exp_g[7] = ss % 10;
        end
    endtask

    // ------------------------------------------------------------------
    //  收集写口：攒满一行（8 个）就跟黄金模型比
    // ------------------------------------------------------------------
    integer     errs     = 0;
    integer     wi       = 0;          // 这一行收到第几个
    integer     rows     = 0;          // 已经对过的行数（= 一共写了几行）
    integer     total_t  = 0;          // tb 自己数出来的"总秒数"（每 tick +1）
    reg  [17:0] last_secs;
    integer     wr_during_clr = 0;     // [2] clr_busy 期间的写入次数（必须 0）
    integer     bad_rows = 0;

    integer k;
    always @(posedge clk) begin
        if (!rst) begin
            if (wr_en) begin
                if (clr_busy) wr_during_clr = wr_during_clr + 1;
                if (wr_idx !== wi[6:0]) begin
                    errs = errs + 1;
                    $display("  [ERR] write out of order: idx=%0d (exp %0d)", wr_idx, wi);
                end
                calc_expect(total_t);
                if (wr_glyph !== exp_g[wi]) begin
                    errs = errs + 1;
                    if (bad_rows < 6)
                        $display("  [ERR] row %0d char %0d: glyph=%0d exp=%0d (total=%0d)",
                                 rows, wi, wr_glyph, exp_g[wi], total_t);
                    bad_rows = bad_rows + 1;
                end
                wi = wi + 1;
                if (wi == MAXC) begin
                    wi    = 0;
                    rows  = rows + 1;
                    if (has_text !== 1'b1) begin
                        errs = errs + 1;
                        $display("  [ERR] o_has_text should stay 1");
                    end
                end
            end
        end
    end

    // 秒脉冲计数（tb 侧按 TICK_DIV 数拍；与 RTL 的分频器是两套独立实现）
    integer divc = 0;
    always @(posedge clk) begin
        if (rst) begin
            divc <= 0;
        end else begin
            if (divc == (TDIV - 1)) begin
                divc <= 0;
                total_t <= total_t + 1;
            end else begin
                divc <= divc + 1;
            end
        end
    end

    // 跑到某个总秒数就停
    task run_until_total;
        input integer target;
        begin
            while (total_t < target) @(posedge clk);
        end
    endtask

    integer rows_before;

    initial begin
        // ---- 上电：先让 `rst` 起来，再让 clr_busy 模拟 osd_text 的上电清行 ----
        rst      = 1'b1;
        clr_busy = 1'b1;
        repeat (3) @(posedge clk);
        rst      = 1'b0;
        // ⚠ clr_busy 保持高 **8 拍**（< TICK_DIV=32）⇒ 第一笔（00:00:00）
        //   必须在**没有任何秒脉冲**的时候就写出来
        repeat (8) @(posedge clk);
        clr_busy = 1'b0;

        // ---- [1][2] 第一笔 = 00:00:00，而且清行期间一个字都没写 ----
        repeat (20) @(posedge clk);
        if (rows < 1) begin errs = errs + 1;
            $display("  [ERR] no row written right after power-on (exp 00:00:00)"); end
        if (wr_during_clr != 0) begin errs = errs + 1;
            $display("  [ERR] wrote %0d chars while o_clr_busy=1 (they would be erased)",
                     wr_during_clr); end
        else $display("  test [1][2] (first row 00:00:00 / no write during clear): OK");

        // ---- [3][4][5] 逐行对黄金模型，跨几个进位点 ----
        //   每秒一行，跨过：个位进位、十位进位(09->10)、分进位(00:59->01:00)、时进位(0:59:59->1:00:00)
        run_until_total(10);    repeat (40) @(posedge clk);
        run_until_total(70);    repeat (40) @(posedge clk);
        run_until_total(3600);  repeat (40) @(posedge clk);
        $display("  test [3][4] (row-by-row vs golden model): %0d rows checked", rows);
        if (rows < total_t) begin errs = errs + 1;
            $display("  [ERR] rows=%0d < ticks=%0d (每一秒都该写一行)", rows, total_t); end

        // ---- [6] 诊断秒数（允许 ±2 拍的流水差）----
        if ((secs > total_t[17:0] + 18'd2) || (secs + 18'd2 < total_t[17:0])) begin
            errs = errs + 1;
            $display("  [ERR] o_secs=%0d vs tb total=%0d", secs, total_t);
        end

        // ---- [5] 封顶：跑到 23:59:59 之后**一行都不许再写** ----
        run_until_total(86405);
        repeat (200) @(posedge clk);
        if (rows != 86400) begin errs = errs + 1;
            $display("  [ERR] rows=%0d (exp exactly 86400 -- it must FREEZE at 23:59:59)",
                     rows); end
        else $display("  test [5] (freeze at 23:59:59): exactly 86400 rows written");

        repeat (20) @(posedge clk);
        errs = errs + pair_errs;      // ⚠ [7] 那组是独立 initial 块跑的，别漏了并进来
        $display("");
        if (errs == 0) $display("==== tb_ts_writer : PASS ====");
        else           $display("==== tb_ts_writer : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #120_000_000;
        $display("==== tb_ts_writer : FAIL (global timeout) ====");
        $finish;
    end

endmodule
