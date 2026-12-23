// ============================================================================
//  tb_param_writer.v —— [M10d] 参数信息带写手的判据（video/param_writer.v）
//
//  【要钉住的语义（这是规格，不是实现）】
//    ① 两行：**第一行 `IMG 1/8`**（图号/总数）、**第二行 `BRIGHT +2`**（参数名 + 值）
//    ② ★★ **图号是 1 起的**（用户 2026-10-15："第几张图图号就是几，第一张就是 1/8 而不是 0/8"）；
//       **总数用实际张数**（写死 8 是错的：8 张 /8、9 张 /9）。
//    ③ ★★ **数字不留前导空格** —— 用户 2026-10-15 报的：
//       "每个图的 [图号]/ 和 8 之间都有一些莫名其妙的空格"（那是右对齐补的空格）
//       ⇒ 现在按实际位数写：`IMG 1/8`、`IMG 12/8`、`IMG 3/12`（位置是**算出来的**）
//    ③ ★ **定长（各自写满自己那一行的宽度）**：值变短时**必须把上一串的尾巴用空格盖掉**
//       （`CONTRAST X1.25` 换回 `DIR R>L` 之后，右边不许残着 `1.25`）
//    ④ ★ **`i_clr_busy1/2` 还高时一个写都不许发**（M9 踩过：写完的字被清行擦掉）；
//       **两条带各自的 busy 都要等**
//    ⑤ 先写完第一行（W1 拍）再写第二行（W2 拍）；值一变就整串重写
//    ⑥ 不空转
//
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps
`include "../user_source/hdl_source/params/display_params.vh"

module tb_param_writer;

// ★★ [M11a] **直接引参数带那套字形号映射**（和 RTL 同一份生成物）⇒ 两边不可能不同步。
//   原来是"字形号 + 0x20 还原 ASCII"的老口径，字模换紧凑表之后就错了。
`include "../user_source/hdl_source/video/osd_param_glyph.vh"
// ★★ [M11a27] 菜单行走中文小字模：映射函数 + `MC_*` 伪码都引同一份生成物。
`include "../user_source/hdl_source/video/osd_menu_glyph.vh"

    localparam integer W1 = `V2_M10D_W1;      // 12
    localparam integer W2 = `V2_M10D_W2;      // 16

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg               busy1 = 1'b1, busy2 = 1'b1;   // 先当"两条带都在清行"
    reg  [4:0]        img_idx = 5'd0;
    reg  [4:0]        img_cnt = 5'd1;
    reg               show_img = 1'b1;       // ★ [M11a53] 静态图=1 / 动图=0（不显示图号前缀）
    reg  [3:0]        item    = 4'd0;        // ★ [M11a13] 4 位：0..8
    reg  [2:0]        val     = 3'd0;
    wire              w1_en, w2_en;
    wire [6:0]        w1_idx, w2_idx;
    wire [`V2_M9_GLYPH_W-1:0] w1_glyph, w2_glyph;
    wire              has_text;

    param_writer dut (
        .clk(clk), .rst(rst), .i_clr_busy1(busy1), .i_clr_busy2(busy2),
        .i_img_idx(img_idx), .i_img_cnt(img_cnt), .i_show_img(show_img),
        .i_item(item), .i_val(val),
        .o_w1_en(w1_en), .o_w1_idx(w1_idx), .o_w1_glyph(w1_glyph),
        .o_w2_en(w2_en), .o_w2_idx(w2_idx), .o_w2_glyph(w2_glyph),
        .o_has_text(has_text)
    );

    // ---- 收字：字形序号 → ASCII，按行/位置存好 ----
    reg [7:0] g1 [0:31], g2 [0:31];
    integer   n1 = 0, n2 = 0, i;
    initial for (i = 0; i < 32; i = i + 1) begin g1[i] = 8'h7F; g2[i] = 8'h7F; end  // 哨兵：不在任何字形号里
    always @(posedge clk) begin
        if (!rst && w1_en) begin g1[w1_idx[4:0]] <= {1'b0, w1_glyph}; n1 = n1 + 1; end
        if (!rst && w2_en) begin g2[w2_idx[4:0]] <= {1'b0, w2_glyph}; n2 = n2 + 1; end
    end

    integer errs = 0, before1, before2;

    task adv; input integer n; begin repeat (n) @(posedge clk); end endtask

    task chk; input [8*32-1:0] s; input [5:0] pos; input integer len; input [8*24-1:0] tag;
        integer j;
        begin
            for (j = 0; j < len; j = j + 1) begin
                                // ★★ [M11a] **先查字单**：`ga_param` 对表外字符回 0（= 空格）⇒
                //   若只比对"两边算出来的值"，漏字符时**两边都是 0、照样 PASS**（判据没牙齿）。
                //   所以这里必须把"期望字符根本没进字单"单独判出来。
                if ((s[(len-j)*8 - 1 -: 8] !== 8'h20) && (ga_menu(s[(len-j)*8 - 1 -: 8]) == 7'd0)) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: 字符 '%c' **不在参数带字单里**（屏幕上会是空白）",
                             tag, s[(len-j)*8 - 1 -: 8]);
                end
if (g1[pos + j[5:0]] !== {1'b0, ga_menu(s[(len-j)*8 - 1 -: 8])}) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: L1 pos %0d got '%c'(%02h) exp '%c'",
                             tag, pos + j, g1[pos + j], g1[pos + j], s[(len-j)*8 - 1 -: 8]);
                end
            end
        end
    endtask

    // ★ [M11a34] 第一行也混了中文 `图片`（伪码 0x80/0x81）⇒ 用码向量对拍
    task chk1v; input [8*16-1:0] codes; input [5:0] pos; input integer len; input [8*24-1:0] tag;
        integer j;
        reg [7:0] c;
        begin
            for (j = 0; j < len; j = j + 1) begin
                c = codes[(len-1-j)*8 +: 8];
                if ((c !== 8'h20) && (ga_menu(c) == {`V2_M9_GLYPH_W{1'b0}})) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: 码 %02h 不在参数带字单里", tag, c);
                end
                if (g1[pos + j[5:0]] !== {1'b0, ga_menu(c)}) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: L1 pos %0d got %02h exp %02h (code %02h)",
                             tag, pos + j, g1[pos + j], ga_menu(c), c);
                end
            end
        end
    endtask

    // ★★ [M11a27] 第二行改成**中文伪码向量**（ASCII 老串没法表示汉字）：
    //   调用方给 `{MC_XX, MC_YY, 8'h20, ...}`（自然顺序，右对齐到 128 位里），
    //   task 从**低位往上**取第 j 个字节 ⇒ 与写法顺序一致。
    function integer p0f; input [4:0] ix; input [4:0] ic;
        begin
            // ★ [M11a53] 动图（show_img=0）没有行首图号 ⇒ 参数名从第 0 格开始
            p0f = show_img ? (3 + (((ix + 5'd1) >= 5'd10) ? 2 : 1) + ((ic >= 5'd10) ? 2 : 1))
                           : 0;
        end
    endfunction

    task chk2; input [8*16-1:0] codes; input [5:0] pos; input integer len; input [8*24-1:0] tag;
        integer j;
        reg [7:0] c;
        reg [5:0] p0;
        begin
            p0 = p0f(img_idx, img_cnt);
            for (j = 0; j < len; j = j + 1) begin
                c = codes[(len-1-j)*8 +: 8];
                // ★ 先查字单：`ga_menu` 对表外码回 0（= 空格）⇒ 漏字必须单独判出来，
                //   否则"两边都是 0、照样 PASS"（判据没牙齿）。
                if ((c !== 8'h20) && (ga_menu(c) == {`V2_M9_GLYPH_W{1'b0}})) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: 码 %02h **不在菜单字单里**（屏幕上会是空白）", tag, c);
                end
                if (g2[p0 + pos + j[5:0]] !== {1'b0, ga_menu(c)}) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: L2 pos %0d got %02h exp %02h (code %02h)",
                             tag, p0 + pos + j, g2[p0 + pos + j], ga_menu(c), c);
                end
            end
        end
    endtask

    task spc; input which; input [5:0] pos; input integer len; input [8*24-1:0] tag;
        integer j;
        begin
            for (j = 0; j < len; j = j + 1) begin
                if (which == 0) begin
                    if (g1[pos + j[5:0]] !== {1'b0, ga_menu(8'h20)}) begin errs = errs + 1;
                        $display("  [ERR] %0s: L1 pos %0d must be SPACE, got '%c'", tag, pos+j, g1[pos+j]); end
                end else begin
                    if ((p0f(img_idx, img_cnt) + pos + j) < W2) begin
                        if (g2[p0f(img_idx, img_cnt) + pos + j[5:0]] !== {1'b0, ga_menu(8'h20)}) begin errs = errs + 1;
                            $display("  [ERR] %0s: L2 pos %0d must be SPACE, got '%c'", tag, p0f(img_idx, img_cnt) + pos+j, g2[p0f(img_idx, img_cnt) + pos+j]); end
                    end
                end
            end
        end
    endtask

    // ★ [M11a53] 行首图号前缀：`图` + "x/y" + 空格
    task chk_pre; input [8*8-1:0] s; input integer len; input [8*24-1:0] tag;
        integer j; reg [7:0] c;
        begin
            if (g2[0] !== {1'b0, ga_menu(MC_TU)}) begin errs = errs + 1;
                $display("  [ERR] %0s: prefix must start with 图", tag); end
            for (j = 0; j < len; j = j + 1) begin
                c = s[(len-1-j)*8 +: 8];
                if (g2[1 + j[5:0]] !== {1'b0, ga_menu(c)}) begin errs = errs + 1;
                    $display("  [ERR] %0s: prefix pos %0d got %02h exp %02h", tag, 1+j, g2[1+j], ga_menu(c)); end
            end
            if (g2[1 + len] !== {1'b0, ga_menu(8'h20)}) begin errs = errs + 1;
                $display("  [ERR] %0s: prefix must end with SPACE", tag); end
        end
    endtask

    task wr; input [4:0] ix; input [4:0] ic; input [3:0] it; input [2:0] v;   // ★ [M11a13] 4 位
        begin
            @(negedge clk); img_idx = ix; img_cnt = ic; item = it; val = v;
            adv(90);
        end
    endtask

    task dump; begin
        $write("  L1=[");
        for (i = 0; i < W1; i = i + 1) $write("%c", g1[i]);
        $write("]  L2=[");
        for (i = 0; i < W2; i = i + 1) $write("%c", g2[i]);
        $write("]\n");
    end endtask

    initial begin
        rst = 1; adv(8); rst = 0; adv(8);

        // ================================================================
        // [1] 两条带的 clr_busy 都高（或只高一个）⇒ **一个写都不许发**
        // ================================================================
        busy1 = 1'b1; busy2 = 1'b1; adv(120);
        if (n1 != 0 || n2 != 0) begin errs = errs + 1;
            $display("  [ERR] [1] wrote while BOTH busy (n1=%0d n2=%0d)", n1, n2); end
        busy1 = 1'b0; busy2 = 1'b1; adv(120);           // 只放开第一条 ⇒ 还是不许写
        if (n1 != 0 || n2 != 0) begin errs = errs + 1;
            $display("  [ERR] [1] wrote while ONE band was still busy (n1=%0d n2=%0d)", n1, n2); end
        else $display("  test [1] (no write until BOTH bands finish clearing): OK");

        busy2 = 1'b0; adv(120);
        // ★ [M11a53] 图号并到参数行 ⇒ 第一条带不再写（n1 恒 0），只写 W2
        if (n1 != 0 || n2 != W2) begin errs = errs + 1;
            $display("  [ERR] [2] after both fell: n1=%0d (exp 0) n2=%0d (exp %0d)", n1, n2, W2); end
        else $display("  test [2] (parameter line fully written): OK");
        dump;

        // ================================================================
        // [3] ★★ 数字**不留前导空格**（用户报的那条）
        // ================================================================
        wr(5'd0, 5'd8, 2'd0, 3'd0);                     // ★ 第 1 张（索引 0）
        chk_pre("1/8", 3, "prefix 1/8");
        
        
        wr(5'd7, 5'd8, 2'd0, 3'd0);                     // ★ 第 8 张（索引 7）
        chk_pre("8/8", 3, "prefix 8/8");
        
        $display("  test [3a] (1-based numbering: 1/8 ... 8/8): OK");

        wr(5'd11, 5'd12, 2'd0, 3'd0);                   // 两位数图号 + 两位数总数
        chk_pre("12/12", 5, "prefix 12/12");
        
        wr(5'd2, 5'd12, 2'd0, 3'd0);                    // 3/12
        chk_pre("3/12", 4, "prefix 3/12");
        
        // ★ 最大的**合法**组合：31 张里的最后一张 = 索引 30 ⇒ 显示 `31/31`
        wr(5'd30, 5'd31, 2'd0, 3'd0);
        chk_pre("31/31", 5, "prefix 31/31");
        
        // ★ 总数跟着**实际张数**走（不是写死的 8）
        wr(5'd0, 5'd9, 2'd0, 3'd0);
        chk_pre("1/9", 3, "prefix 1/9");
        wr(5'd0, 5'd5, 2'd0, 3'd0);
        chk_pre("1/5", 3, "prefix 1/5");
        dump;
        $display("  test [3b] (two digits + max valid 31/31 + count follows the card): OK");

        // ================================================================
        // [4] 第二行：全部菜单项（[M11a27] 中文名 + 中文值）
        // ================================================================
        wr(5'd1, 5'd8, 2'd0, 3'd0);  chk2({MC_FANG,MC_XIANG,8'h20,MC_YOU,MC_DAO,MC_ZUO}, 6'd0, 6, "方向 右到左");  spc(1, 6'd6, 10, "t");
        wr(5'd1, 5'd8, 2'd0, 3'd1);  chk2({MC_FANG,MC_XIANG,8'h20,MC_ZUO,MC_DAO,MC_YOU}, 6'd0, 6, "方向 左到右");
        wr(5'd1, 5'd8, 2'd1, 3'd0);  chk2({MC_LIANG,MC_DU,8'h20,"-2"}, 6'd0, 5, "亮度 -2");  spc(1, 6'd5, 11, "t");
        wr(5'd1, 5'd8, 2'd1, 3'd2);  chk2({MC_LIANG,MC_DU,8'h20,"0"}, 6'd0, 4, "亮度 0");    spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 2'd1, 3'd4);  chk2({MC_LIANG,MC_DU,8'h20,"+2"}, 6'd0, 5, "亮度 +2");
        wr(5'd1, 5'd8, 2'd2, 3'd0);  chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X0.75"}, 6'd0, 9, "对比度 .75"); spc(1, 6'd9, 7, "t");
        wr(5'd1, 5'd8, 2'd2, 3'd1);  chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X1"}, 6'd0, 6, "对比度 X1");    spc(1, 6'd6, 10, "t");
        wr(5'd1, 5'd8, 2'd2, 3'd2);  chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X1.25"}, 6'd0, 9, "对比度 1.25");
        wr(5'd1, 5'd8, 2'd2, 3'd4);  chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X2"}, 6'd0, 6, "对比度 X2");
        wr(5'd1, 5'd8, 4'd4, 3'd1);  chk2({MC_ZI,MC_MU,8'h20,MC_KAI},  6'd0, 4, "字幕 开");  spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 4'd4, 3'd0);  chk2({MC_ZI,MC_MU,8'h20,MC_GUAN}, 6'd0, 4, "字幕 关");
        wr(5'd1, 5'd8, 4'd5, 3'd1);  chk2({MC_SHI,MC_JIAN,MC_CHUO,8'h20,MC_KAI},  6'd0, 5, "时间戳 开"); spc(1, 6'd5, 11, "t");
        wr(5'd1, 5'd8, 4'd5, 3'd0);  chk2({MC_SHI,MC_JIAN,MC_CHUO,8'h20,MC_GUAN}, 6'd0, 5, "时间戳 关");
        wr(5'd1, 5'd8, 4'd3, 3'd0);  chk2({MC_YIN,MC_LIANG2,8'h20,"1"}, 6'd0, 4, "音量 1"); spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 4'd3, 3'd3);  chk2({MC_YIN,MC_LIANG2,8'h20,"4"}, 6'd0, 4, "音量 4");
        // ★★★ [M11a43] 全局菜单恢复成 8 项（4..11）+ 文件夹 12
        wr(5'd1, 5'd8, 4'd6, 3'd0);  chk2({MC_FAN,MC_WEI,8'h20,MC_DAN,MC_ZHANG}, 6'd0, 5, "范围 单张"); spc(1, 6'd5, 11, "t");
        wr(5'd1, 5'd8, 4'd6, 3'd1);  chk2({MC_FAN,MC_WEI,8'h20,MC_QUAN,MC_BU},   6'd0, 5, "范围 全部");
        wr(5'd1, 5'd8, 4'd7, 3'd0);  chk2({MC_SHUN,MC_XU,8'h20,MC_ZHENG,MC_XIANG}, 6'd0, 5, "顺序 正向"); spc(1, 6'd5, 11, "t");
        wr(5'd1, 5'd8, 4'd7, 3'd1);  chk2({MC_SHUN,MC_XU,8'h20,MC_FAN2,MC_XIANG},  6'd0, 5, "顺序 反向");
        wr(5'd1, 5'd8, 4'd8, 3'd1);  chk2({MC_ZHUAN,MC_CHANG,8'h20,MC_KAI},  6'd0, 4, "转场 开"); spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 4'd8, 3'd0);  chk2({MC_ZHUAN,MC_CHANG,8'h20,MC_GUAN}, 6'd0, 4, "转场 关");
        wr(5'd1, 5'd8, 4'd9, 3'd1);  chk2({MC_BO,MC_XING,8'h20,MC_KAI},  6'd0, 4, "波形 开"); spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 4'd9, 3'd0);  chk2({MC_BO,MC_XING,8'h20,MC_GUAN}, 6'd0, 4, "波形 关");
        wr(5'd1, 5'd8, 4'd10, 3'd1); chk2({MC_BAO,MC_CUN,8'h20,MC_KAI},  6'd0, 4, "保存 开"); spc(1, 6'd4, 12, "t");
        wr(5'd1, 5'd8, 4'd10, 3'd0); chk2({MC_BAO,MC_CUN,8'h20,MC_GUAN}, 6'd0, 4, "保存 关");
        wr(5'd1, 5'd8, 4'd11, 3'd1); chk2({MC_QUAN,MC_BU,MC_BAO,MC_CUN,8'h20,MC_KAI},  6'd0, 6, "全部保存 开"); spc(1, 6'd6, 10, "t");
        wr(5'd1, 5'd8, 4'd11, 3'd0); chk2({MC_QUAN,MC_BU,MC_BAO,MC_CUN,8'h20,MC_GUAN}, 6'd0, 6, "全部保存 关");
        wr(5'd1, 5'd8, 4'd12, 3'd0); chk2({MC_WEN,MC_JIAN2,MC_JIA,8'h20,"1"}, 6'd0, 5, "文件夹 1"); spc(1, 6'd5, 11, "t");
        wr(5'd1, 5'd8, 4'd12, 3'd7); chk2({MC_WEN,MC_JIAN2,MC_JIA,8'h20,"8"}, 6'd0, 5, "文件夹 8"); spc(1, 6'd5, 11, "t");
        dump;
        $display("  test [4] (line 2: all menu items, Chinese names + values): OK");

        // ================================================================
        // [5] ★★ 定长（不留尾巴）：最长 → 最短
        // ================================================================
        wr(5'd30, 5'd31, 2'd2, 3'd2);                   // `IMG 31/31` + `对比度 X1.25`（最长的）
        chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X1.25"}, 6'd0, 9, "longest L2");
        wr(5'd0, 5'd8, 4'd4, 3'd1);                     // → `图片 1/8` + `字幕 开`（最短）
        chk_pre("1/8", 3, "short prefix");
        
        chk2({MC_ZI,MC_MU,8'h20,MC_KAI}, 6'd0, 4, "short L2");
        spc(1, 6'd4, 12, "L2 tail -- STALE MUST BE COVERED");
        dump;
        $display("  test [5] (fixed length: no stale tail): OK");

        // ================================================================
        // [6] 不空转
        // ================================================================
        before1 = n1; before2 = n2;
        wr(5'd9, 5'd9, 2'd1, 3'd3);
        if (n1 != before1 || n2 != before2 + W2) begin errs = errs + 1;
            $display("  [ERR] [6] a change wrote n1+%0d n2+%0d (exp 0 / %0d)",
                     n1-before1, n2-before2, W2); end
        else $display("  test [6] (a change rewrites both lines): OK");
        if (has_text !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] [6] has_text must be 1"); end

        // ================================================================
        // [7] ★★ [M11a53] **动图模式不显示图号前缀**
        //   动图阶段 i_img_idx/i_img_cnt 是"当前帧/总帧"，10fps 在变 ⇒
        //   行首挂 `图3/10` 会让整行每秒重写 10 次（闪）。
        // ================================================================
        show_img = 1'b0;
        wr(5'd3, 5'd10, 4'd2, 3'd2);                    // → 只写 `对比度 X1.25`
        chk2({MC_DUI,MC_BI,MC_DU,8'h20,"X1.25"}, 6'd0, 9, "GIF: contrast X1.25");
        spc(1, 6'd9, 7, "GIF tail");
        // （chk2 已经钉住第 0 格必须是「对」—— 若还写着前缀，这一条就红）
        $display("  test [7] (GIF mode: no image-number prefix): OK");
        show_img = 1'b1;

        adv(10);
        $display("");
        if (errs == 0) $display("==== tb_param_writer : PASS ====");
        else           $display("==== tb_param_writer : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #2_000_000;
        $display("==== tb_param_writer : FAIL (global timeout) ====");
        $finish;
    end

endmodule
