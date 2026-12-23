// ============================================================================
//  tb_osd_text.v —— [M9] 图层字幕的判据（**阶段③ 中文版：16x16 格子 / 字形序号**）
//
//  【为什么要它】文字层是**新做的一层**，它跟帧缓存/SDRAM **完全无关**
//    ⇒ **纯仿真能自闭环**（跟 M6 转场一样：不用板子就能把判据钉死）。
//
//  【⚠ 阶段③ 改了什么】
//    · 格子从 "8x8 点阵 × 2 倍" 改成 "**16x16 点阵 × 1 倍**"（几何尺寸一模一样）
//    · 行缓冲里存的**不再是 ASCII 码，而是字形序号**；字模换成 `osd_font16`（16 位一行）
//    · 判据里的**黄金字形表跟着换**：现在是 **Unifont 的原始点阵**
//      （用 `python tools/font_probe.py 中 A` 打出来抄进来的 —— **不是从生成物抄的**）
//
//  【七条判据】
//    ① **字模查表**：`osd_font16` 对 3 个已知字形必须逐行返回**tb 自己那张表的 16 位**
//    ② **渲染逐像素**：喂一行 [ 'A' , 字单里的头一个汉字 ]，整帧带内逐像素对拍
//    ③ ★ **判据不空转**：点亮数必须 > 0（"全黑"也能过的话判据就是假的）
//    ④ **居中起点**（`i_x_off`）：起点左边一个亮点都不许有、起点那格必须有亮点
//       —— 2026-10-13 板上"一条字都没有"就是这条抓出来的
//    ⑤ **滚动位移的黄金模型**：起点/滚动各种组合，逐像素对拍（阶段② 的判据）
//    ⑥ **调色板**：按字符序号取彩虹色 ⇒ 第 0 格青(00FFFF)、第 1 格绿(00FF00)
//    ⑦ **零回归**：`i_en=0` 或 `i_has_text=0` ⇒ `o_rgb` **逐位等于** `i_rgb`
//
//  ⚠ $display 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
module tb_osd_text;

// ★ 黄金表（测试字形的**序号 + 逐行点阵**）由 `tools/gen_font16.py` 生成 ⇒ **别手改**。
//   ⚠ 换字单（改 `DEMO_CJK`）之后必须重跑生成器；`run_sim.sh` 会自动补生成。
//   ⚠ 真值源是 **GNU Unifont 的原始点阵表**，不是 `osd_font16.v` 生成物。
//   ⚠ **必须在 module 里 include**：文件里带着一个 `function`（Verilog-2001 不许全局函数）。
`include "font_expect.vh"

    // ⚠ 面板宽**故意不是 MAX_CH 的整数倍**：PW=80 = **5 格**，而 `MAXC=4`
    //   ⇒ 屏幕里**有一格是"越界格"**，用来钉住"超出 MAX_CH 不许画"那条
    //   （原来 PW=64 正好 4 格 ⇒ 越界格落在屏幕外，判据**咬不到**那个 bug）
    localparam integer PW  = 80;         // 迷你面板（判据放小只是为了跑得快）
    localparam integer PH  = 48;
    localparam integer CWR = 16;         // 字符格宽（= 点阵宽，1 倍）
    localparam integer CHR = 16;         // 字符格高
    localparam integer SCL = 1;
    localparam integer MAXC= 4;          // 一行最多 4 个字符（64 像素 / 16）
    localparam integer BROW= 2;          // 带底边距画面底 2 行
    localparam integer BH  = CHR*SCL;    // 带高 16
    localparam integer BTOP= PH - BROW - BH;   // 带顶边 y

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;               // 50MHz 够用（只验像素规则，不验真实时序）

    // ---------------- DUT ----------------
    reg  [9:0] x;  reg [9:0] y;
    reg        de = 0, vs = 1;
    reg [23:0] rgb_in = 24'h123456;      // 随便一个底色，用来验"透传"

    reg        en = 1, has_text = 1;
    reg [15:0] scroll = 16'd0;
    reg [9:0]  x_off  = 10'd0;   // ★[M9b] 居中用的文字起点
    reg        wr_en = 0; reg [6:0] wr_idx = 7'd0;
    reg [9:0]  wr_glyph = 10'd0;  // ★[阶段③] 写进去的是**字形序号**
    reg        line_clr = 0;

    wire [23:0] o_rgb;
    wire        o_cover, o_in_band, o_clr_busy;

    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(24'hFFFFFF)
    ) dut (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(rgb_in),
        .i_en(en), .i_has_text(has_text), .i_scroll_x(scroll), .i_x_off(x_off),
        .i_wr_en(wr_en), .i_wr_idx(wr_idx), .i_wr_glyph(wr_glyph), .i_line_clr(line_clr),
        .o_rgb(o_rgb), .o_cover(o_cover), .o_in_band(o_in_band), .o_clr_busy(o_clr_busy)
    );

    // ---------------- ★[M9-d] 单色实例：`COLOR_ONE = 1` 必须**一律**用 `TEXT_RGB` ----------------
    //   时间戳那条带就是靠这个参数走单色的（字幕那条保持彩虹）。
    //   判据：同一个输入下，它盖住的像素**每个都是** `TEXT_RGB`（不是彩虹）。
    localparam [23:0] MONO_RGB = 24'h123456;
    wire [23:0] mono_rgb;
    wire        mono_cover;
    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(MONO_RGB), .COLOR_ONE(1), .BOLD(1)     // ★ 同时也验"加粗"
    ) u_mono (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(rgb_in),
        .i_en(en), .i_has_text(has_text), .i_scroll_x(scroll), .i_x_off(x_off),
        .i_wr_en(wr_en), .i_wr_idx(wr_idx), .i_wr_glyph(wr_glyph), .i_line_clr(line_clr),
        .o_rgb(mono_rgb), .o_cover(mono_cover), .o_in_band(), .o_clr_busy()
    );

    // ---- 「单色 + 加粗」判据用的变量：**声明必须在这儿**（Verilog 不许先用后声明）----
    integer     mono_bad = 0, mono_lit = 0, bold_bad = 0;
    reg         cov_mono [0:BH-1][0:PW-1];
    reg  [15:0] mono_word;
    reg  [9:0]  mono_gi;
    integer     mono_col;


    // ---------------- 黄金字形表：见 `font_expect.vh`（**由生成器产出**）------------
    //   · 里面是 **测试字形的序号 + 逐行 16 位点阵**，真值源 = **GNU Unifont 原始点阵表**
    //     （不是从 `osd_font16.v` 抄的 ⇒ 生成器错、或 ROM 初值没进位流，它都会报出来）
    //   · ⚠ **序号会随字单变**（用户随时改 `DEMO_CJK`）⇒ tb 里**不许写死** `10'd130` 这种数，
    //     一律用宏：`` `FE_GI_A ``（'A'，永远在）、`` `FE_GI1 `` / `` `FE_GI2 ``（字单里的头两个汉字）
    //   · 函数 `fe_gold(gi, row)` ⇒ 该行 16 位（bit15 = 最左列；ASCII 只画左边 8 列 = 半角）
    //   · 序号 0 = 空格 = 全 0（"没写过的格子"天然就是它）

    // ---------------- 判据 ①：字模查表 ----------------
    //   用**第二个 osd_font16 实例**直接读（和 DUT 里面那个是同一份生成物，
    //   但期望值来自上面 tb 自己的表 ⇒ 生成器错、或 ROM 初值没进位流，都会报出来）。
    reg  [13:0] f_addr = 14'd0;
    wire [15:0] f_data;
    osd_font16 u_font_chk (.clk(clk), .addr(f_addr), .data(f_data));

    integer errs = 0;
    integer i, r;
    reg [9:0] chk_gi;
    reg [3:0] chk_row;
    initial begin
        #5;
        for (i = 0; i < 3; i = i + 1) begin
            chk_gi = (i == 0) ? `FE_GI_A : (i == 1) ? `FE_GI1 : 10'd0;
            for (r = 0; r < 4; r = r + 1) begin
                // 多查几行（0 / 4 / 9 / 13）—— 汉字上中下都有笔画，别只查全 0 的行
                // ⚠ 地址里的行号**必须就是**期望值取的那一行（一开始这里写岔了：
                //   地址用 r、期望用映射后的行 ⇒ 自己把自己判错，报了一堆假 FAIL）
                chk_row = (r == 0) ? 4'd0 : (r == 1) ? 4'd4 : (r == 2) ? 4'd9 : 4'd13;
                @(negedge clk); f_addr = {chk_gi, chk_row};
                @(posedge clk); @(negedge clk);
                if (f_data !== fe_gold(chk_gi, chk_row)) begin
                    errs = errs + 1;
                    $display("  [ERR] font lookup: gi=%0d row=%0d got=%04x exp=%04x",
                             chk_gi, chk_row, f_data, fe_gold(chk_gi, chk_row));
                end
            end
        end
        // 判据① 不空转：必须有**非 0 的行**被查到，否则"ROM 全 0"也能过
        if (fe_gold(`FE_GI1, 4'd4) == 16'h0000) begin errs = errs + 1;
            $display("  [ERR] test 1: golden table itself is empty -- criterion is vacuous"); end
        $display("  test 1 (font lookup): 12 checks");
    end

    // ---------------- 驱动：喂一行 [A 中]，跑一帧，抓"被覆盖的像素" ----------------
    //  捕获缓冲：covered[y][x]，y 只用带内那 BH 行
    reg       probe_on = 1'b0;    // 临时探针（**声明必须在使用它的 always 之前**）
    reg cov [0:BH-1][0:PW-1];
    reg [23:0] cov_rgb [0:BH-1][0:PW-1];   // ★同时采颜色（验彩色字幕调色板）
    integer cx, cy;
    reg [23:0] c_rgb0, c_rgb1;
    initial begin
        for (cy = 0; cy < BH; cy = cy + 1)
            for (cx = 0; cx < PW; cx = cx + 1) cov[cy][cx] = 1'b0;
    end

    // 每拍采一次（o_cover 是组合输出，与 de 同相）
    always @(posedge clk) begin
        if (!rst && de && (y >= BTOP) && (y < BTOP+BH) && (x < PW)) begin
            if (o_cover) begin
                cov[y - BTOP][x]     <= 1'b1;
                cov_rgb[y - BTOP][x] <= o_rgb;      // ★采颜色
            end
        end
    end

    // 扫一帧
    task run_frame;
        begin
            // 帧首
            vs = 0; de = 0; @(posedge clk); @(posedge clk);
            vs = 1; @(posedge clk);
            for (y = 0; y < PH; y = y + 1) begin
                @(posedge clk);
                de = 1;
                for (x = 0; x < PW; x = x + 1) begin
                    @(posedge clk);
                end
                de = 0;
            end
            @(posedge clk);
        end
    endtask

    // ---------------- 判据 ②③：渲染逐像素 + 不空转 ----------------
    integer bad, expect_any;
    integer match_cnt;
    reg [15:0] exp_word;

    // ---------------- 判据 ⑤ 用：滚动位移的黄金模型 ----------------
    //   独立按**规格公式**把"每个像素该不该亮"算出来，再跟实际覆盖逐像素比。
    localparam integer CELLSH_T = 4;                    // log2(CWR*SCL) = log2(16)
    integer g_ch, g_incell, g_fcol, g_bad, g_lit;
    reg [9:0] g_glyph;
    task chk_shift;
        input [9:0]  stx;
        input [15:0] scr;
        begin
            x_off  = stx;
            scroll = scr;
            for (cy = 0; cy < BH; cy = cy + 1)
                for (cx = 0; cx < PW; cx = cx + 1) cov[cy][cx] = 1'b0;
            repeat (5) @(posedge clk);
            run_frame;
            g_bad = 0; g_lit = 0;
            for (cy = 0; cy < BH; cy = cy + 1) begin
                for (cx = 0; cx < PW; cx = cx + 1) begin
                    expect_any = 0;
                    // ⚠ 这里**不能写 `+1`**：RTL 里的 `x1 = x + 1 + scroll` 那个 `+1`
                    //   已经被"fcol 打一拍"的流水补偿掉了 —— 而 tb 是在**输出那一拍**采的
                    //   `o_cover`（非阻塞赋值取的是边沿前的值）⇒ 有效地址比 `x` 晚一拍。
                    //   一开始按 RTL 字面写了 `+1`，判据在 (起点0,滚动0) 就报 92 个像素不符
                    //   —— 而 test 2 用 cx/16 那种"不带 +1"的写法是**对的**（它 0 error）。
                    //   守卫同理：`x_in` 也打了一拍 ⇒ 起点**那一格本身**还是空的，
                    //   真正能亮的从 `起点+1` 开始。
                    if (cx > stx) begin
                        g_ch     = ((cx - stx) + scr) >> CELLSH_T;
                        g_incell = ((cx - stx) + scr) - (g_ch << CELLSH_T);
                        g_fcol   = g_incell;          // SCALE=1 ⇒ 格内像素就是格内列
                        g_glyph  = (g_ch == 0) ? `FE_GI_A  :
                                   (g_ch == 1) ? `FE_GI1  :
                                   (g_ch == 3) ? `FE_GI2  : 10'd0;
                        exp_word = fe_gold(g_glyph, cy[3:0]);
                        if (g_ch < MAXC) expect_any = exp_word[15 - g_fcol];
                    end
                    if (cov[cy][cx] !== expect_any[0]) begin
                        g_bad = g_bad + 1;
                        if (g_bad <= 4)
                            $display("  [ERR] test 5: xoff=%0d scroll=%0d x=%0d ch=%0d fcol=%0d cy=%0d cov=%b exp=%b",
                                     stx, scr, cx, g_ch, g_fcol, cy, cov[cy][cx], expect_any[0]);
                    end else if (cov[cy][cx]) g_lit = g_lit + 1;
                end
            end
            if (g_bad != 0) begin errs = errs + 1;
                $display("  [ERR] test 5 (scroll): xoff=%0d scroll=%0d => %0d pixels differ from golden model",
                         stx, scr, g_bad); end
            else $display("  test 5 (scroll): xoff=%0d scroll=%0d => pixel-exact vs golden model (%0d lit)",
                          stx, scr, g_lit);
        end
    endtask

    initial begin
        rst = 1;
        repeat (30) @(posedge clk);
        rst = 0;
        repeat (80) @(posedge clk);        // 等上电清行跑完（MAX_CH=4 拍）
        if (o_clr_busy !== 1'b0) begin
            errs = errs + 1;
            $display("  [ERR] power-on clear never finished (o_clr_busy still 1)");
        end

        // 写一行 [ 'A'(33) , '中'(130) ]，其余留空
        line_clr = 1; @(posedge clk); line_clr = 0;
        repeat (20) @(posedge clk);
        wr_idx = 7'd0; wr_glyph = `FE_GI_A;  wr_en = 1; @(posedge clk); wr_en = 0;
        wr_idx = 7'd1; wr_glyph = `FE_GI1; wr_en = 1; @(posedge clk); wr_en = 0;
        // ★ 第 3 格放个"有笔画"的字（`FE_GI2`）—— 这样"越界格重复画最后一格"才看得出来
        //   （若最后一格是空白，画错也看不出来，判据就是空的）
        wr_idx = 7'd3; wr_glyph = `FE_GI2; wr_en = 1; @(posedge clk); wr_en = 0;
        repeat (5) @(posedge clk);

        run_frame;

        // 逐像素对：带内每个像素都应当 == "该格字模的对应位"
        bad = 0; match_cnt = 0;
        for (cy = 0; cy < BH; cy = cy + 1) begin
            for (cx = 0; cx < PW; cx = cx + 1) begin
                chk_gi = (cx / (CWR*SCL) == 0) ? `FE_GI_A  :
                         (cx / (CWR*SCL) == 1) ? `FE_GI1  :
                         (cx / (CWR*SCL) == 3) ? `FE_GI2  : 10'd0;
                // 格内：列 = (cx % 16)；行 = cy（SCALE=1）
                exp_word = fe_gold(chk_gi, cy[3:0]);
                expect_any = exp_word[15 - (cx % (CWR*SCL))];
                // ★ 行首（cx=0）恒空白：像素流水晚一拍，行首那一下手里是**上一行**的数据
                //   ⇒ RTL 用 `de_r` 挡掉（见 osd_text 的 `cover`）。判据跟着钉死这条。
                if (cx == 0) expect_any = 1'b0;
                if (cov[cy][cx] !== expect_any[0]) begin
                    bad = bad + 1;
                    if (bad <= 6)
                        $display("  [ERR] render x=%0d y=%0d cov=%b exp=%b (gi=%0d row=%0d)",
                                 cx, BTOP+cy, cov[cy][cx], expect_any[0], chk_gi, cy);
                end else if (expect_any[0])
                    match_cnt = match_cnt + 1;
            end
        end
        // ★ [M9b] 调色板：**按字符序号取彩虹色** ⇒ 第 0 格必须是青(00FFFF)、第 1 格必须是绿(00FF00)
        //   （判据②只比"覆盖没覆盖"，比不出颜色；这条专门盯配色）
        c_rgb0 = 24'hxxxxxx; c_rgb1 = 24'hxxxxxx;
        for (cy = 0; cy < BH; cy = cy + 1)
            for (cx = 0; cx < PW; cx = cx + 1) begin
                if (cov[cy][cx]) begin
                    if (cx < CWR*SCL)                     c_rgb0 = cov_rgb[cy][cx];
                    else if ((cx < 2*CWR*SCL) && (c_rgb1 === 24'hxxxxxx)) c_rgb1 = cov_rgb[cy][cx];
                end
            end
        if (c_rgb0 !== 24'h00FFFF) begin errs = errs + 1;
            $display("  [ERR] palette: char 0 color = %06x (exp 00FFFF cyan)", c_rgb0); end
        if (c_rgb1 !== 24'h00FF00) begin errs = errs + 1;
            $display("  [ERR] palette: char 1 color = %06x (exp 00FF00 green)", c_rgb1); end

        // ---- 判据 ④：**居中起点** ----
        //   ⚠ 这条是补上的：2026-10-13 把"左边距"错塞进 `i_scroll_x`（那是**加**、方向是往左）
        //     ⇒ 文字被推出屏幕左边缘 ⇒ **板上一条字都没有**，而当时所有判据都是绿的。
        //   ⇒ 这里把起点设成 20，断言：① 20 左边**一个亮点都没有** ② 第 0 个字符出现在 20 附近。
        x_off = 10'd20;
        for (cy = 0; cy < BH; cy = cy + 1)
            for (cx = 0; cx < PW; cx = cx + 1) cov[cy][cx] = 1'b0;
        repeat (5) @(posedge clk);
        run_frame;
        begin : chk_center
            integer bad_left, lit_at_off;
            bad_left = 0; lit_at_off = 0;
            for (cy = 0; cy < BH; cy = cy + 1)
                for (cx = 0; cx < PW; cx = cx + 1) begin
                    if (cov[cy][cx] && (cx < 20)) bad_left = bad_left + 1;
                    if (cov[cy][cx] && (cx >= 20) && (cx < 20+CWR*SCL)) lit_at_off = lit_at_off + 1;
                end
            if (bad_left != 0) begin errs = errs + 1;
                $display("  [ERR] test 4 (centering): %0d lit pixels LEFT of the start point", bad_left); end
            if (lit_at_off == 0) begin errs = errs + 1;
                $display("  [ERR] test 4 (centering): no lit pixel in the first cell after start"); end
            if (bad_left == 0 && lit_at_off != 0)
                $display("  test 4 (centering): xoff=20, nothing left of it, %0d lit in first cell  OK", lit_at_off);
        end
        x_off = 10'd0;   // 复位回去，别影响别的用例

        // ---- 判据 ⑤：**滚动位移的黄金模型**（阶段②）----
        //   任务定义点名要的："同一张**逐帧对拍黄金模型**（每帧文字位置 = 规格公式）"。
        //   ⚠ 比"看有没有亮"强得多：位移算错一个像素、或方向反了，它都会报出来。
        chk_shift(10'd0,  16'd0);     // 不滚、左对齐
        chk_shift(10'd20, 16'd0);     // 起点右移（居中那条路）
        chk_shift(10'd0,  16'd20);    // ★滚出左边之后：起点回 0、靠"再往左滚"表达
        chk_shift(10'd8,  16'd5);     // 两个量同时非零

        if (bad != 0) begin
            errs = errs + 1;
            $display("  [ERR] test 2 (render): %0d/%0d pixels wrong", bad, BH*PW);
        end else
            $display("  test 2 (render): all %0d band pixels match, %0d lit",
                     BH*PW, match_cnt);

        // 判据 ③：**判据不空转** —— 点亮数必须 > 0（否则"全黑"也能过）
        if (match_cnt == 0) begin
            errs = errs + 1;
            $display("  [ERR] test 3: NO pixel got covered -- this criterion is vacuous");
        end else
            $display("  test 3 (non-vacuous): %0d pixels lit -- nonzero OK", match_cnt);

        // 判据 ⑦：零回归
        en = 0; repeat (3) @(posedge clk);
        if (o_rgb !== rgb_in) begin
            errs = errs + 1;
            $display("  [ERR] test 7a: i_en=0 -- o_rgb=%06x exp=%06x", o_rgb, rgb_in);
        end
        en = 1; has_text = 0; repeat (3) @(posedge clk);
        if (o_rgb !== rgb_in) begin
            errs = errs + 1;
            $display("  [ERR] test 7b: i_has_text=0 -- o_rgb=%06x exp=%06x", o_rgb, rgb_in);
        end
        if (errs == 0) $display("  test 7 (zero-regression): passthrough OK");

        // ---- ★[M9-d] 判据：`COLOR_ONE = 1` 单色实例 ----
        // ---- 判据 ⑨：加粗（单色实例 BOLD=1）逐像素对"加粗黄金模型" ----
        //   ⚠ 前面的 chk_shift 会把 x_off/scroll 停在最后一组值上（8/5）⇒ 这里**必须归零**，
        //     否则黄金模型（假设起点 0、不滚动）跟画面对不上（第一版就栽在这）
        //   ⚠ 判据⑦（零回归）把 `en`/`has_text` 停在 0 上 ⇒ 这里**必须打开**，否则整幅不画
        en = 1'b1; has_text = 1'b1;
        x_off  = 10'd0;
        scroll = 16'd0;
        for (cy = 0; cy < BH; cy = cy + 1)
            for (cx = 0; cx < PW; cx = cx + 1) cov_mono[cy][cx] = 1'b0;
        repeat (5) @(posedge clk);
        run_frame;
        chk_bold;

        if (mono_bad != 0) begin errs = errs + 1;
            $display("  [ERR] COLOR_ONE test: %0d bad pixels", mono_bad); end
        if (mono_lit == 0) begin errs = errs + 1;
            $display("  [ERR] COLOR_ONE test: no pixel covered -- criterion is vacuous"); end
        if (mono_bad == 0 && mono_lit != 0)
            $display("  test 8 (COLOR_ONE single colour): %0d lit pixels all == %06x  OK",
                     mono_lit, MONO_RGB);

        $display("");
        if (errs == 0) $display("==== tb_osd_text : PASS ====");
        else           $display("==== tb_osd_text : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== tb_osd_text : FAIL (global timeout) ====");
        $finish;
    end


    // ★ 单色实例「单色 + 加粗」要同时满足两条：
    //   ① 颜色一律是 `MONO_RGB`（验 `COLOR_ONE`）
    //   ② 盖住的像素 == **加粗后的黄金模型**（验 `BOLD`）：
    //      加粗 = 每个笔画往右多占一列 ⇒ 该点亮 ⟺ 点阵在**本列**或**左边一列**有点
    //      ⚠ 只在本格内部加粗（最右列右移后自己掉出去）⇒ 第 0 列**不许**吃到上一格
    always @(posedge clk) begin
        if (!rst && de && (y >= BTOP) && (y < BTOP+BH) && (x < PW)) begin
            if (mono_cover) begin
                mono_lit = mono_lit + 1;
                if (mono_rgb !== MONO_RGB) begin
                    mono_bad = mono_bad + 1;
                    if (mono_bad <= 3)
                        $display("  [ERR] COLOR_ONE: pixel color = %06x (exp %06x)",
                                 mono_rgb, MONO_RGB);
                end
            end
        end
    end

    // 逐像素比"加粗后的黄金模型"（单独扫一帧）
    task chk_bold;
        integer by, bx;                 // ⚠ 用局部变量（tb 的 cx/cy 声明在下面）
        begin
            bold_bad = 0;
            for (by = 0; by < BH; by = by + 1) begin
                for (bx = 0; bx < PW; bx = bx + 1) begin
                    mono_gi = (bx / (CWR*SCL) == 0) ? `FE_GI_A  :
                              (bx / (CWR*SCL) == 1) ? `FE_GI1  :
                              (bx / (CWR*SCL) == 3) ? `FE_GI2  : 10'd0;
                    mono_col = bx % (CWR*SCL);
                    mono_word = fe_gold(mono_gi, by[3:0]);
                    expect_any = mono_word[15 - mono_col];
                    if (mono_col > 0)                       // 加粗：或上左边一列
                        expect_any = expect_any | mono_word[15 - (mono_col-1)];
                    if (bx == 0) expect_any = 1'b0;         // 行首恒空（de_r）
                    if (cov_mono[by][bx] !== expect_any[0]) begin
                        bold_bad = bold_bad + 1;
                        if (bold_bad <= 4)
                            $display("  [ERR] BOLD: x=%0d y=%0d got=%b exp=%b (gi=%0d col=%0d)",
                                     bx, by, cov_mono[by][bx], expect_any[0], mono_gi, mono_col);
                    end
                end
            end
            if (bold_bad != 0) begin errs = errs + 1;
                $display("  [ERR] test 9 (BOLD): %0d pixels differ from the boldened golden model",
                         bold_bad); end
            else
                $display("  test 9 (BOLD boldened golden model): pixel-exact OK");
        end
    endtask

    // 单色实例的覆盖采集（`cov_mono` 已在上面声明）
    always @(posedge clk) begin
        if (!rst && de && (y >= BTOP) && (y < BTOP+BH) && (x < PW))
            if (mono_cover) cov_mono[y - BTOP][x] <= 1'b1;
    end

    initial begin : clr_cov_mono
        integer my, mx;
        for (my = 0; my < BH; my = my + 1)
            for (mx = 0; mx < PW; mx = mx + 1) cov_mono[my][mx] = 1'b0;
    end

endmodule
