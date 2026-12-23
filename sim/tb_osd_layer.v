// ============================================================================
//  tb_osd_layer.v —— [M5.5] 通用图层叠加层判据（osd_overlay + 三个子模块）
//
//  【判什么】照工作包 §M5.5 R4 的原话："某列表值 == 该列采样窗口的峰值"，外加像素级判据。
//
//   A. 表判据（写手 → 表）
//      A1 帧0 全 0 采样                 ⇒ 表全 0
//      A2 帧1 第 c 列灌 min(c,127)*256  ⇒ 表 == min(c,80)（**逐列**对拍，含末列夹住）
//      A3 帧2 满幅                      ⇒ 表全 80
//      A4 帧3 i_src=1（参数图标）       ⇒ 表 == info_h(c)：档位块/模式块/图号块 + 底衬
//      A5 帧5 切回 i_src=0              ⇒ 表又变回波形（切回来也对）
//   B. 像素判据（表 → 覆盖）：帧2 显示帧1 的表、帧4 显示帧3 的表
//      B1 帧2：行 479 只有 x>=4 覆盖（**列边界每列 4 像素**）；行 400 只有 x>=320；
//              行 399 全不覆盖
//      B2 帧2 行 479 前 100 像素把 i_en 拉低 ⇒ **逐位透传**（零回归）
//      B3 帧5：按 info_h 逐行验块状覆盖的**上下边界**（行 431/432 = 档位块顶沿，
//              行 467/468 = 图号块顶沿，行 400 = 只有模式块覆盖）
//      B4 帧1（表全 0 = 静音）：**一行都不该覆盖**（画面原样）
//      B5 帧7（整帧 i_en=0）：**整帧逐位透传** ⇒ "SW4 关掉时画面与没这一层完全相同"
//   C. 不撕裂：帧2/帧4 期间 front 半区必须一字不变
//   D. 帧首只认 vs **下降沿**：负极性 vs 每帧两个沿，若误用"任意沿"⇒ front_buf 翻两次
//      互相抵消 ⇒ 双缓冲失效 ⇒ C 会挂（这条 tb 就是为此设计的，实测能抓住）
//
//  ⚠ $display 一律英文（中文 Windows 下 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps


module tb_osd_layer;

    localparam integer PANEL_W = 640;
    localparam integer PANEL_H = 480;
    localparam integer COLS    = 320;
    // ★ [M10] 参数图标的"当前菜单项 / 当前值"（本 tb 取一组固定值来对拍）
    localparam [3:0] ADJ_ITEM = 4'd1;    // ★ [M11a13] 4 位；1 = 亮度
                                         // ★ [M10g] **位宽必须和 `osd_overlay.i_adj_item`（3 位）一样**：
                                         //   ⚠⚠ ModelSim 在"连的字比口窄"时**不是零扩展，多出来的高位填 Z**！
                                         //     原来写 `[1:0] ... = 2'd1` 接 3 位口 ⇒ `i_item` = 3'b**ZZ1**
                                         //     ⇒ `h_of` 里 `{…, item}` 带 Z ⇒ `o_wr_h` = X
                                         //     ⇒ 表里全是 X（`frame3 table col N = X`，1272 条错）。
                                         //   项目里同一个坑的另一形态见 [[anlu-fpga-tb-must-cover-paired-module]]
                                         //   （"tb 变量位宽没写全 ⇒ 高位悬空成 Z ⇒ 全线 X"）。
    localparam [2:0] ADJ_VAL  = 3'd3;    // 值 3 ⇒ 中段 64                  // ★ 2026-10-14：160 → 320（每列 2 像素）
    localparam integer BAND_H  = 80;
    localparam integer SMP_PER_FRAME = 807;            // 一帧大约几个采样（分数列推进的分母）

    localparam integer LINE    = PANEL_W + 4;          // 640 有效 + 4 行消隐
    localparam integer AFRAME  = PANEL_H * LINE;       // 有效区 + 行消隐
    localparam integer TAIL    = 800;                  // 场消隐尾巴（vs 低脉冲 + 图标扫表 **320** 拍 ← COLS 翻倍了）
    localparam integer FRAME   = AFRAME + TAIL;
    localparam integer SAMP_DIV = 383;                 // ★ 调到「每帧 ≥805 个采样」⇒ 320 列**全部**都写得到
                                                       //   （列 319 要 805 个采样才轮到；原来 386 只给 802 个 ⇒ 末两列写不到）
    localparam integer NFRAME  = 8;

    localparam [23:0] RGB_ID = 24'h11_22_33;           // 测试用图像色（不撞覆盖色）
    // 叠加色：与 osd_layer.v 的 col_rgb 逐字一致（按行的彩虹刻度）

    // 参数图标那一路的输入（准静态）
    localparam [1:0] GEAR = 2'd2;                      // 档 2 ⇒ 高 (2+1)*16 = 48
    localparam       MODE = 1'b1;                      // 滑动 ⇒ 高 80
    localparam [4:0] IMG  = 5'd5;                      // 图 5 ⇒ 高 (5+1)*2 = 12

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    integer cyc = 0;
    integer fno = 0;

    // ------------------------------------------------------------------
    //  像素时序（全部由 cyc 组合推出）
    //  ⚠ vs 按**真实极性**发：每帧末尾一个 10 拍的低脉冲（⇒ 每帧两个沿）
    // ------------------------------------------------------------------
    wire [11:0] px    = cyc % LINE;
    wire        inact = (cyc < AFRAME);
    wire        de_w  = inact && (px < PANEL_W);
    // ⚠ 消隐必须 **> COLS 拍**：图标写手要在场消隐里**扫满 320 列**（160 列时只要 160 拍，
    //   COLS 翻倍后 300 拍的消隐就不够了 —— 扫到一半跨帧 ⇒ 图标表写不全、判据报"帧4 还是波形"）。
    wire        vs_w  = !(cyc >= FRAME-400);   // 低脉冲起点 = 帧首（400 拍 > 320 列，扫得完）
    wire [11:0] tick  = cyc / SAMP_DIV;
    // ⚠ 场消隐那 300 拍（`vs` 低脉冲期间）**一律不给采样** —— 否则最后一个采样会落在
    //   `vs` 沿之后（写手刚被复位、col=0），把那个刚翻转的半区**污染成一格**。
    //   （2026-10-14 列数改 320 时正是这么炸的：`half1[0]=80` 就是那个"漏网"的采样。）
    wire        av_w  = inact && (cyc < FRAME-400) && ((cyc % SAMP_DIV) == 0);

    // 采样值：帧0 全 0 / 帧1 第 c 列 = min(c,127)*256 / 其余帧 满幅
    function [23:0] smp_of;
        input integer f;
        input integer t;
        integer c;
        begin
            // ★ 分数列推进的**等价闭式**：第 t 个采样落在第 floor(t*COLS/SMP_PER_FRAME) 列
            //   （RTL 用累加器实现：`acc += COLS`，满 `SMP_PER_FRAME` 进一列 —— 两者等价）
            c = (t * COLS) / SMP_PER_FRAME;
            if (c > COLS-1) c = COLS-1;
            if (f <= 0)        smp_of = 24'd0;
            else if (f == 1) begin
                if (c > 127) c = 127;
                smp_of = {c[7:0], 16'd0};              // 16bit 样本 = c*256，放在 [23:8]
            end else           smp_of = 24'h7FFF_00;   // 满幅正
        end
    endfunction

    wire [23:0] al_w = smp_of(fno, tick);

    // 图层来源：帧3/4 = 参数图标，其余 = 波形
    // ⚠ 图标扫表发生在 **vs 沿**（= 本 tb 帧的末尾 FRAME-400 起、扫 320 拍）
    //   ⇒ `i_src` 必须在**那一刻**就是 1，否则扫出来的图标被 mux 掉、写不进去。
    wire src_w = ((fno >= 3) && (fno <= 4)) || ((fno == 2) && (cyc >= FRAME-400))
                                          || ((fno == 3) && (cyc >= FRAME-400));

    // i_en：平时开；行 479 前 100 个像素拉低（做"透传"回归）
    reg  [9:0] sx;  reg [8:0] sy;
    reg        sde_d, svs_d;
    // 帧7：整帧把 i_en 拉低 —— 验「SW4 关掉 ⇒ 画面逐位透传」
    wire       en_w = (fno != 7) && !((sy == 9'd479) && (sx < 10'd100));
    wire       en_used = (fno == 7) ? en_w : !((sy == 9'd479) && (sx < 10'd100));

    // ------------------------------------------------------------------
    //  期望值
    // ------------------------------------------------------------------
    // 波形表：第 c 列 = min(c,80)
    function [7:0] wave_h;
        input integer c;
        begin wave_h = (c > BAND_H) ? BAND_H : c; end
    endfunction

    // 叠加色：★ 2026-10-14 改成"**按该列自身高度归一化**"（与 RTL 逐字一致）
    //   q = max(1, h/5) 是"一段占几行"（RTL 用 `(h*13)>>6` 近似、无除法器）
    //   lv = 该像素在这根柱子里的第几段 ⇒ **柱越高、每段也越长**
    // ★ 2026-10-14 晚：配色改成**连续渐变**（偏暖色），黄金模型按同一套数学重算：
    //   g = up*256/h（h 量化到 h>>1、用倒数表绕开除法器）⇒ 16 级调色板。
    //   **纯暖色渐变：黄 → 橙 → 红**（R 恒 255、B 恒 0、只有 G 线性下坡）
    function [23:0] m9_pal;
        input integer k;           // 0..15
        integer R, G, B;
        begin
            // ⚠ 与 RTL 逐字一致：**冷色渐变 青→蓝→紫**（**B 恒 255**、只有 R/G 在变）
            //   ⚠ 四舍五入（`+den/2` 再整除），不能用朴素截断 —— 差 1 会被判据抓住
            B = 255;
            if (k <= 7) begin R = 0;                   G = (255*7 - 145*k + 3)/7;     end
            else        begin R = (170*(k-8) + 3)/7;   G = (110*7 - 110*(k-8) + 3)/7; end
            m9_pal = {R[7:0], G[7:0], B[7:0]};
        end
    endfunction

    // ★ 透明度：叠加层与底图混合，系数 3/4（= 参数包 V2_OSD_ALPHA_SH=2）。
    //   ⚠ **写死 3/4，不引用参数包的宏** —— 黄金模型要钉规格（读配置源就变成自证了）。
    function [23:0] blend_id;
        input [23:0] c;
        integer r, g, b;
        begin
            r = ((c[23:16] * 3) + RGB_ID[23:16]) / 4;
            g = ((c[15: 8] * 3) + RGB_ID[15: 8]) / 4;
            b = ((c[ 7: 0] * 3) + RGB_ID[ 7: 0]) / 4;
            blend_id = {r[7:0], g[7:0], b[7:0]};
        end
    endfunction

    function [23:0] color_of;
        input integer yy;
        input integer hh;          // 该列的高度
        integer up, lv, hq, rcp, g;
        begin
            // ★ 2026-10-14：分界改成**按柱子高度的百分比**（暖色占得多），与 RTL 逐字一致
            //   青 0~12% / 绿 12~30% / 黄 30~50% / 橙 50~72% / 红 72~100%
            up = PANEL_H - yy;
            hq  = hh >> 1;                       // 与 RTL 同口径：h 量化到 h>>1
            rcp = (hq < 1) ? 2048 : (4096 / (2*hq));   // ≈ 4096/h′
            g   = (up * rcp) >> 4;
            if (g > 255) g = 255;
            lv  = g >> 4;                        // 16 级索引
            if (lv > 15) lv = 15;
            color_of = m9_pal(lv);
        end
    endfunction

    // 参数图标表（与 video/osd_info.v 的 h_of 逐字一致）
    function [7:0] info_h;
        input integer c;
        reg [7:0] h;
        begin
            // ★ 2026-10-14：三段分界改成**按列数算**（各占 1/3），与 RTL 逐字一致
            // ★ [M10 2026-10-15] 左段改成"**当前菜单项**"、中段改成"**当前值**"（右段仍是图号）
            if (c < COLS/3)          begin h = {4'd0, ADJ_ITEM} + 8'd1; h = h << 4; end  // 16/32/48
            else if (c < (COLS/3)*2) begin h = {5'd0, ADJ_VAL} + 8'd1;  h = h << 4; end  // 16..80
            else              begin h = {3'd0, IMG} + 8'd1;  h = h << 1;  end   // 2..64
            if (h > BAND_H) h = BAND_H;
            if (h < 8'd2)   h = 8'd2;                                            // 底衬
            info_h = h;
        end
    endfunction

    // 帧 f 正在**显示**的表（半区交换的推导见文件头；图标比波形多滞后一帧）
    function [7:0] disp_h;
        input integer f;
        input integer c;
        begin
            if      (f == 1) disp_h = 8'd0;        // 显示帧0 的表（全 0 = 静音，应完全不盖）
            else if (f == 2) disp_h = wave_h(c);   // 显示帧1 写的波形
            else if (f == 5) disp_h = info_h(c);   // 显示帧3 边缘扫的图标
            else if (f == 6) disp_h = BAND_H[7:0]; // 显示帧5 写的波形（满幅）
            else if (f == 7) disp_h = BAND_H[7:0]; // 显示帧6 的波形，但整帧 i_en=0
            else             disp_h = 8'd0;
        end
    endfunction

    // 该帧该不该做像素判据
    function chk_row;
        input integer f;
        input integer y;
        begin
            if      (f == 1) chk_row = (y == 400) || (y == 479);   // 静音：一行都不该盖
            else if (f == 2) chk_row = (y == 399) || (y == 400) || (y == 479);
            else if (f == 5) chk_row = (y == 400) || (y == 431) || (y == 432)
                                    || (y == 467) || (y == 468);
            else if (f == 6) chk_row = (y == 399) || (y == 400);
            else if (f == 7) chk_row = (y == 400) || (y == 479);   // SW4 关：整帧透传
            else             chk_row = 1'b0;
        end
    endfunction

    // ------------------------------------------------------------------
    //  DUT：整层（wrapper + 三个子模块）
    // ------------------------------------------------------------------
    wire [23:0] o_rgb; wire o_front, o_cover;

    osd_overlay #(.PANEL_W(PANEL_W), .PANEL_H(PANEL_H), .COLS(COLS), .BAND_H(BAND_H))
    u_ovl (
        .clk(clk), .rst(rst),
        .i_de(de_w), .i_vs(vs_w), .i_rgb(RGB_ID), .i_en(en_w),
        .i_src(src_w), .i_gear(GEAR), .i_mode(MODE), .i_img(IMG),
        .i_adj_item(ADJ_ITEM), .i_adj_val(ADJ_VAL),   // ★ [M10] 参数图标左/中两段
        .i_audio_valid(av_w), .i_audio_l(al_w),
        .o_rgb(o_rgb), .o_front_buf(o_front), .o_cover(o_cover)
    );

    wire [7:0] ram_probe = u_ovl.u_layer.layer_ram[{u_ovl.u_layer.front_buf, 9'd40}];  // ★ 列号 8→9 位（漏改会读到隔壁半区 ⇒ 撕裂误报）

    // ------------------------------------------------------------------
    //  驱动 & 影子计数
    // ------------------------------------------------------------------
    always @(negedge clk) begin
        if (rst) begin
            cyc <= 0; fno <= 0;
        end else if (cyc >= FRAME-1) begin
            cyc <= 0; fno <= fno + 1;
        end else begin
            cyc <= cyc + 1;
        end
    end

    always @(posedge clk or posedge rst) begin
        if (rst) begin sx <= 10'd0; sy <= 9'd0; sde_d <= 1'b0; svs_d <= 1'b0; end
        else begin
            sde_d <= de_w; svs_d <= vs_w;
            if (svs_d & ~vs_w)      sy <= 9'd0;               // 与 DUT 同口径：只认下降沿
            else if (sde_d & ~de_w) sy <= sy + 9'd1;
            if (!de_w)              sx <= 10'd0;
            else if (sx != PANEL_W-1) sx <= sx + 10'd1;
        end
    end

    // ------------------------------------------------------------------
    //  检查
    // ------------------------------------------------------------------
    integer errs = 0;
    integer npx  = 0;

    // kind: 0=全0  1=wave_h(波形衰减)  2=全80(满幅波形)  3=info_h(参数图标)
    task check_tbl;
        input integer f;            // 当前跑在帧号（仅用于打印）
        input integer kind;
        input         use_front;    // 1=读 front 半区 0=读 back 半区
        integer c, exp, got;
        reg [8:0] addr;
        begin
            for (c = 0; c < COLS; c = c + 1) begin
                case (kind)
                    0: exp = 0;
                    1: exp = wave_h(c);
                    2: exp = BAND_H;
                    default: exp = info_h(c);
                endcase
                addr = use_front ? {u_ovl.u_layer.front_buf, c[8:0]}
                                 : {~u_ovl.u_layer.front_buf, c[8:0]};
                got = u_ovl.u_layer.layer_ram[addr];
                if (got !== exp) begin
                    errs = errs + 1;
                    if (errs < 12)
                        $display("  [ERR] frame%0d table col %0d = %0d (exp %0d, %s half)",
                                 f, c, got, exp, use_front ? "front" : "back");
                end
            end
            $display("        frame%0d table checked: 320 cols (kind %0d, %s)",
                     f, kind, use_front ? "front" : "back");
        end
    endtask

    always @(posedge clk) begin
        if (!rst && de_w && ((fno == 1) || (fno == 2) || (fno == 5) || (fno == 6) || (fno == 7)) && chk_row(fno, sy)) begin
            begin : chk
                integer c, h, expc, exp_ok;
                c = sx >> 1;                    // ★ 每列 2 像素（原 >>2）
                if (c > COLS-1) c = COLS-1;
                h = disp_h(fno, c);
                expc = (en_used && ((sy + h) >= PANEL_H)) ? 1 : 0;
                npx = npx + 1;
                if (o_rgb !== (expc ? blend_id(color_of(sy, h)) : RGB_ID)) begin
                    errs = errs + 1;
                    if (errs < 12)
                        $display("  [ERR] pixel x=%0d y=%0d rgb=%h (exp %h, col %0d h %0d en %0b)",
                                 sx, sy, o_rgb, expc ? blend_id(color_of(sy, h)) : RGB_ID, c, h, en_used);
                end
            end
        end
    end

    // ---- 不撕裂：帧2/帧4 期间 front 半区必须一字不变 ----
    reg [7:0] snap;
    reg       snap_ok = 1'b0;
    integer   tear = 0;

    // ------------------------------------------------------------------
    //  主流程
    // ------------------------------------------------------------------
    integer k;
    initial begin
        $display("---- tb_osd_layer ----");
        $display("  [A] writer->table  [B] table->pixels  [C] no tearing  [D] vs falling edge  [E] src switch");
        rst = 1'b1;
        repeat (20) @(posedge clk);
        @(negedge clk) rst = 1'b0;

        for (k = 0; k < NFRAME*FRAME; k = k + 1) begin
            @(posedge clk);
            // 撕裂：帧内在 cyc=200 与 cyc=FRAME-40 各采一次 front 半区，必须一致
            //      （两端都在场消隐之前，中途不该换半区；换半区只在 vs 下降沿那一拍）
            if (cyc == 200 && ((fno == 2) || (fno == 5) || (fno == 6))) snap = ram_probe;
            if (cyc == FRAME-450 && ((fno == 2) || (fno == 5) || (fno == 6))) begin   // ⚠ 必须在 vs 沿(FRAME-400)**之前**
                if (ram_probe !== snap) begin
                    errs = errs + 1; tear = 1;
                    $display("  [ERR] front half changed during frame%0d *** TEARING ***", fno);
                end
            end
            // 表判据（半区/期望值按下面的推导显式写死，别猜）

            if (cyc == 200 && fno == 1) check_tbl(1, 0, 1'b1);   // front(帧0)=全0
            if (cyc == 200 && fno == 2) check_tbl(2, 1, 1'b1);   // front(帧1)=wave_h
            // ★ 图标表：**扫表刚结束就查那一半**（不依赖"帧滞后几帧"那套模型 —— 那套在
            //   消隐从 300 拍改成 400 拍之后就不准了，2026-10-14 踩过）。
            //   扫表在 vs 沿（= FRAME-400）起、扫 COLS(320) 拍 ⇒ FRAME-80 扫完。
            if (cyc == FRAME-50 && fno == 3) check_tbl(3, 3, 1'b0);   // fno=3 尾部扫的那一遍
            if (cyc == FRAME-50 && fno == 4) check_tbl(4, 3, 1'b0);   // fno=4 尾部扫的那一遍
            if (cyc == 200 && fno == 6) check_tbl(6, 2, 1'b1);   // front(帧5)=满幅波形
        end
        snap_ok = 1'b0;

        $display("  [B] pixels checked = %0d", npx);
        if (npx < 8000) begin errs = errs + 1; $display("  [ERR] too few pixel checks"); end
        if (!tear) $display("  [C] front half stable within frame2/frame5/frame6  OK");
        if (errs == 0) $display("  [D][E] vs falling edge + source switching all consistent  OK");

        $display("");
        if (errs == 0) $display("tb_osd_layer : PASS");
        else           $display("tb_osd_layer : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #400_000_000;
        $display("tb_osd_layer : FAIL (timeout) cyc=%0d fno=%0d", cyc, fno);
        $finish;
    end

endmodule
