// ============================================================================
//  tb_txt_reader.v —— [M9b/③] 图层字幕"读卡"那半边（media/txt_reader.v）的判据
//
//  ★ 阶段③（中文）改了什么 ★
//    · 输出**不再是 ASCII 码，而是「字形序号」**（10 位）⇒ 期望值全部换口径
//    · 卡上的文本按 **UTF-8** 解；一个字（汉字）3 字节 ⇒ **字符数 ≠ 字节数**
//    · 加了两条阶段③ 才有的判据：[9] 非法 UTF-8（GBK/ANSI 的味道）、[10] 混排+BOM
//
//  判据（每条都对应一个"不做就会错"的地方）：
//    [1] 正常一行 + 自动转大写 + CR 截断
//    [2] 64 **字符**上限（100 个字符、没有行尾）
//    [3] ★ 中文 UTF-8：字单里的头两个汉字 + CR ⇒ 正好 2 个字符、序号对得上、CR 之后不许出现
//    [4] 没配对的图（i_clus = NONE）：★ 一次卡都不许碰 ★ + `o_has_text=0` + 行清干净
//    [5] 尾巴不许残留：先读一条 64 字的，再读一条 2 字的 ⇒ 后 62 个必须是 0（空格）
//    [6] 空扇区 = 坏读：置 `o_fail` + **原地重发**，第二笔好 ⇒ 行仍然正确
//    [7] 扇区地址算对：`data_sec + (clus-2) << log2(spc)`（⭐ 移位不是乘法）
//    [8] ★ NUL **不是行尾、是跳过**（UTF-16 味的文件 + 整扇区全 0 时的静默坑）
//    [9] ★ **非法 UTF-8 ⇒ 一行空白 + `o_bad_utf8` 置起**（卡上的 TXT 存成 ANSI/GBK 时）
//    [10] 混排：BOM + 汉字 + 全角标点 + ASCII，一次把"半角/全角/跳过 BOM"都钉住
//
//  ⚠ **期望值的来源**：ASCII 的序号 = `码点 - 0x20`（字单前 95 个就是 ASCII 0x20..0x7E
//    —— **这是规格**）；汉字的序号用 `python tools/font_probe.py 中 文 ，` 打出来抄进来
//    （真值源是 Unifont 点阵表 + 频度字单，**不是**从 `osd_cmap.v` 生成物抄的）。
//    ⇒ 换字单必须重跑那个探针、把下面那几个常量改掉（改错了 tb 会 FAIL，不会静默）。
//
//  ⚠ 一行 / 一个扇区都用**字节数组**存，不用 512 位向量 ——
//    Verilog 字符串字面量赋给更宽的向量时是 **LSB 对齐**（不是左对齐），
//    用 `s[8*(63-i) +: 8]` 取第 i 个字符会整体错位 51 个字符（本 tb 第一版就栽在这）。
//    用 `putstr()`（按"字符串长度"换算）就没这个坑。
//
//  跑法： bash sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps
// ⚠ 本 tb 直接用 `V2_M9_GLYPH_W`（字形序号位宽）⇒ 必须自己 include 一次
//   （ModelSim 默认**每个文件是一个编译单元**，别人 include 过不等于我这里也有）
`include "../user_source/hdl_source/params/display_params.vh"

module tb_txt_reader;

// ★ 字模黄金表（字形序号 + 点阵）由 tools/gen_font16.py 生成 ⇒ 别手改。
//   ⚠ 序号随字单变，所以这里**一律用宏**（`FE_GI1 / `FE_CP1 …），不许写死数字。
`include "font_expect.vh"


    localparam GW = `V2_M9_GLYPH_W;              // 10

    // ---- 两个时钟：写侧 50MHz、读侧 25MHz（真双口的两个口）----
    reg clk_w = 0, clk_r = 0;
    always #10 clk_w = ~clk_w;      // 20ns ⇒ 50MHz
    always #20 clk_r = ~clk_r;      // 40ns ⇒ 25MHz

    reg rst = 1;

    // ---- DUT ----
    reg         i_go   = 0;
    reg  [27:0] i_clus = 28'hFFFFFFF;
    reg  [31:0] i_data_sec = 32'd100;      // 随便定一个绝对数据区起点
    reg  [7:0]  i_spc = 8'd8;              // 每簇 8 扇区 ⇒ log2 = 3

    wire        o_sec_read;
    wire [31:0] o_sec_addr;
    reg  [7:0]  i_data = 8'h00;
    reg         i_data_valid = 0;
    reg         i_read_end = 0;

    wire        o_busy, o_fail, o_toggle, o_has_text;
    wire [6:0]  o_ch_cnt;                      // [M9c] 诊断：读到几个字符
    wire [2:0]  o_st;
    wire        o_go_seen, o_fin_seen, o_byte_seen;
    wire [3:0]  o_retry;
    wire        o_bad_utf8;                    // ★[阶段③] 见过非法 UTF-8
    wire [2:0]  o_dec_st;                      // ★[阶段③] 解码引擎状态

    reg  [5:0]  i_rd_addr = 6'd0;
    wire [GW-1:0] o_rd_data;                   // ★ 一行**字形序号**

    txt_reader #(
        .MAX_CH    (64),
        .RETRY_MAX (4),
        .RECV_TO   (17'd800)          // 判据里把它调小好测；⚠ 必须 > 假 SD 发完一个扇区的拍数（512+）
    ) dut (
        .clk_w        (clk_w),
        .rst          (rst),
        .i_go         (i_go),
        .i_clus       (i_clus),
        .i_data_sec   (i_data_sec),
        .i_spc        (i_spc),
        .o_sec_read   (o_sec_read),
        .o_sec_addr   (o_sec_addr),
        .i_data_valid (i_data_valid),
        .i_data       (i_data),
        .i_read_end   (i_read_end),
        .o_busy       (o_busy),
        .o_fail       (o_fail),
        .clk_r        (clk_r),
        .i_rd_addr    (i_rd_addr),
        .o_rd_data    (o_rd_data),
        .o_toggle     (o_toggle),
        .o_has_text   (o_has_text),
        .o_ch_cnt     (o_ch_cnt),
        .o_st         (o_st),
        .o_go_seen    (o_go_seen),
        .o_fin_seen   (o_fin_seen),
        .o_byte_seen  (o_byte_seen),
        .o_retry      (o_retry),
        .o_bad_utf8   (o_bad_utf8),
        .o_dec_st     (o_dec_st)
    );

    // ------------------------------------------------------------------
    // ★ [11] 第二个 DUT：**输入完全一样，只有"解码预算"极小**（12 拍）
    //   用途：钉住 `T_DECW` 那条**兜底** —— "解码万一跑不完也必须收工"，
    //   不然 `o_busy` 永远 1、`o_toggle` 永不翻转 ⇒ 板上"字幕永远不刷新"（10-13 踩过）。
    //   ⚠ 它和主 DUT 同一个 `i_go`、同一份假 SD 数据（状态机在 `T_DECW` 之前完全同步）
    //     ⇒ 只需要看它"有没有收工"。
    // ------------------------------------------------------------------
    wire          x_sec_read;
    wire [31:0]   x_sec_addr;
    wire          x_busy, x_fail, x_toggle, x_has_text;
    wire [6:0]    x_ch_cnt;
    wire [2:0]    x_st;
    wire          x_go_seen, x_fin_seen, x_byte_seen;
    wire [3:0]    x_retry;
    wire          x_bad_utf8;
    wire [2:0]    x_dec_st;
    txt_reader #(
        .MAX_CH(64), .RETRY_MAX(4), .RECV_TO(17'd800), .DEC_TO(18'd12)
    ) dut_short (
        .clk_w        (clk_w),
        .rst          (rst),
        .i_go         (i_go),
        .i_clus       (i_clus),
        .i_data_sec   (i_data_sec),
        .i_spc        (i_spc),
        .o_sec_read   (x_sec_read),            // ← 不接假 SD（两边同拍发请求，数据一样）
        .o_sec_addr   (x_sec_addr),
        .i_data_valid (i_data_valid),
        .i_data       (i_data),
        .i_read_end   (i_read_end),
        .o_busy       (x_busy),
        .o_fail       (x_fail),
        .clk_r        (clk_r),
        .i_rd_addr    (6'd0),
        .o_rd_data    (),
        .o_toggle     (x_toggle),
        .o_has_text   (x_has_text),
        .o_ch_cnt     (x_ch_cnt),
        .o_st         (x_st),
        .o_go_seen    (x_go_seen),
        .o_fin_seen   (x_fin_seen),
        .o_byte_seen  (x_byte_seen),
        .o_retry      (x_retry),
        .o_bad_utf8   (x_bad_utf8),
        .o_dec_st     (x_dec_st)
    );

    // ------------------------------------------------------------------
    // 假 SD 卡（挂 sd_arb 第 4 路的位置）：收到单拍请求 ⇒ 吐 sec[] 的 512 字节 ⇒ 报读完
    //   `empty_left > 0` ⇒ 这一笔做成**空扇区**（只给 end、不给任何 data_valid）= 坏读/卡不在
    // ------------------------------------------------------------------
    reg  [7:0] sec [0:511];
    integer    req_cnt   = 0;      // 一共被请求了几笔（判据 [4] 用）
    reg [31:0] last_addr = 32'd0;

    localparam SS_IDLE = 2'd0, SS_SEND = 2'd1, SS_END = 2'd2;
    reg [1:0]  ss = SS_IDLE;
    reg [9:0]  scnt = 10'd0;
    integer    empty_left = 0;     // 还要制造几笔空扇区（判据 [6] 用）
    reg        sd_stall   = 0;     // 判据 [7] 用：收下请求但**永远不报 read_end**

    always @(posedge clk_w or posedge rst) begin
        if (rst) begin
            ss <= SS_IDLE; scnt <= 10'd0;
            i_data_valid <= 1'b0; i_read_end <= 1'b0;
        end else begin
            i_data_valid <= 1'b0;
            i_read_end   <= 1'b0;
            case (ss)
            SS_IDLE: if (o_sec_read) begin
                req_cnt   <= req_cnt + 1;
                last_addr <= o_sec_addr;
                scnt      <= 10'd0;
                ss        <= SS_SEND;
            end
            SS_SEND: begin
                if (sd_stall) begin
                    // 收了请求，什么都不给 —— 模拟"请求发出去了但 read_end 永远不回来"
                end else if (empty_left > 0) begin
                    empty_left <= empty_left - 1;
                    ss         <= SS_END;          // 空扇区：不给数据
                end else if (scnt < 10'd512) begin
                    i_data_valid <= 1'b1;
                    i_data       <= sec[scnt];
                    scnt         <= scnt + 10'd1;
                end else begin
                    ss <= SS_END;
                end
            end
            SS_END: begin
                i_read_end <= 1'b1;                // 单拍
                ss         <= SS_IDLE;
            end
            endcase
        end
    end

    // ------------------------------------------------------------------
    // 读侧：顺序把 64 个字符搬出来（同步读 ⇒ 地址给完**下一拍**数据才有效）
    // ------------------------------------------------------------------
    reg [GW-1:0] got [0:63];
    reg [GW-1:0] E   [0:63];          // 期望的一行（**字形序号**）
    integer   k, i;

    task read_row;
        begin
            for (k = 0; k < 64; k = k + 1) begin
                @(negedge clk_r); i_rd_addr = k[5:0];
                @(posedge clk_r); #1;
                got[k] = o_rd_data;
            end
        end
    endtask

    reg [255:0] case_name;
    integer     errs = 0;

    // 逐字符比对（**只用 !== **：期望值若是 x 会被抓出来，不会静默假 PASS）
    task chk_row;
        begin
            read_row;
            for (k = 0; k < 64; k = k + 1) begin
                if (got[k] !== E[k]) begin
                    errs = errs + 1;
                    if (errs < 12)
                        $display("  [ERR] %0s : glyph[%0d] = %0d (exp %0d)",
                                 case_name, k, got[k], E[k]);
                end
            end
        end
    endtask

    // ---- 造素材的小工具 ----
    task clr_sec;
        begin for (i = 0; i < 512; i = i + 1) sec[i] = 8'h00; end
    endtask

    task putb(input integer p, input [7:0] b);
        begin sec[p] = b; end
    endtask

    // 把一个字符串铺到扇区的第 p 个字节起（n = 字符串长度；
    // 字符串字面量 LSB 对齐 ⇒ 第 i 个字符在 8*(n-1-i)）
    task putstr_at(input [8*64-1:0] s, input integer n, input integer p);
        integer j;
        begin
            for (j = 0; j < n; j = j + 1) sec[p+j] = s[8*(n-1-j) +: 8];
        end
    endtask

    task putstr(input [8*64-1:0] s, input integer n);
        begin putstr_at(s, n, 0); end
    endtask

    // ★ [阶段③] 把一个 **Unicode 码点按 UTF-8 编码**铺进扇区（返回长度走全局 `up_len`）
    //   ⚠ 这是**独立实现**的编码器（判据侧的黄金模型）—— 故意不抄 RTL 的写法：
    //     它按规格"2/3 字节的位分配"直接算，RTL 那边是"状态机攒字节"。
    integer up_len;
    task put_utf8(input integer p, input [15:0] cp);
        begin
            if (cp < 16'h0080) begin
                sec[p]   = cp[7:0];
                up_len   = 1;
            end else if (cp < 16'h0800) begin
                sec[p]   = 8'hC0 | cp[10:6];
                sec[p+1] = 8'h80 | cp[5:0];
                up_len   = 2;
            end else begin
                sec[p]   = 8'hE0 | cp[15:12];
                sec[p+1] = 8'h80 | cp[11:6];
                sec[p+2] = 8'h80 | cp[5:0];
                up_len   = 3;
            end
        end
    endtask

    // 铺一段 "abcdefghij" 循环（长度可以 > 64 —— 字符串端口只有 64 字节，超了会被截断，
    // 所以长素材必须用循环铺，不能走 putstr）
    task put_pattern10(input integer n);
        integer j;
        begin
            for (j = 0; j < n; j = j + 1) sec[j] = 8'h61 + (j % 10);
        end
    endtask

    // ---- 期望值工具（★ 装的是**字形序号**）----
    task clr_expect;
        begin for (i = 0; i < 64; i = i + 1) E[i] = {GW{1'b0}}; end
    endtask

    // ASCII（**必须已经是大写**）：序号 = 码点 - 0x20（字单前 95 个就是 ASCII 0x20..0x7E）
    task expstr(input [8*64-1:0] s, input integer n);
        integer j;
        begin
            for (j = 0; j < n; j = j + 1)
                E[j] = (s[8*(n-1-j) +: 8] - 8'h20);
        end
    endtask

    task expi(input integer p, input [GW-1:0] g);
        begin E[p] = g; end
    endtask

    // 小写循环素材的期望值（转大写后）
    task exp_pattern10(input integer n);
        integer j;
        begin
            for (j = 0; j < n; j = j + 1) E[j] = (8'h41 + (j % 10)) - 8'h20;
        end
    endtask

    // ★ 字单里几个字的**字形序号 + 码点** —— 全部来自 `font_expect.vh`（生成物）
    //   `FE_GI1`/`FE_GI2` = 字单里的头两个汉字，`FE_GI_P` = 第一个全角标点
    //   ⚠ 换字单后这里**一个字都不用改**（包括下面喂进去的 UTF-8 字节 —— 用 `FE_CP*` 现算）
    localparam [GW-1:0] GI_CJK1 = `FE_GI1;
    localparam [GW-1:0] GI_CJK2 = `FE_GI2;
    localparam [GW-1:0] GI_PUNC = `FE_GI_P;

    // 触发一次读，并等它收工（toggle 翻转 = 这一行读完了）
    reg     tog_prev;
    integer guard;
    task go_read(input [27:0] c);
        begin
            tog_prev = o_toggle;
            @(negedge clk_w); i_clus = c; i_go = 1;
            @(negedge clk_w); i_go = 0;
            guard = 0;
            while ((o_toggle === tog_prev) && (guard < 400000)) begin
                @(posedge clk_w); guard = guard + 1;
            end
            if (guard >= 400000) begin
                $display("  [ERR] %0s : TIMEOUT waiting for o_toggle", case_name);
                errs = errs + 1;
            end
            repeat (4) @(posedge clk_w);
        end
    endtask

    // ★ 等"收工"（o_toggle 翻转），但**不**因为等太久就判失败 —— case7 专门用它
    //   （超时兜底本身就要跑 4×RECV_TO 拍，比平时慢）
    task fire_and_wait_timeout;
        integer g;
        begin
            tog_prev = o_toggle;
            @(negedge clk_w); i_clus = 28'd32; i_go = 1;
            @(negedge clk_w); i_go = 0;
            g = 0;
            while ((o_toggle === tog_prev) && (g < 20000)) begin
                @(posedge clk_w); g = g + 1;
            end
            if (g >= 20000) begin
                errs = errs + 1;
                $display("  [ERR] %0s : toggle never flipped after 20000 cycles -- HUNG (that is the bug)",
                         case_name);
            end
            repeat (4) @(posedge clk_w);
        end
    endtask

    integer req_before;

    initial begin
        repeat (5) @(posedge clk_w);
        rst = 0;
        repeat (5) @(posedge clk_w);

        // ==============================================================
        // [1] 正常一行 + 转大写 + CR 截断（ASCII）
        // ==============================================================
        case_name = "case1 upper+CR";
        clr_sec;
        putstr_at("Hello, World!", 13, 0);     // 第一行
        putb(13, 8'h0D);                       // CR
        putb(14, 8'h0A);                       // LF
        putstr_at("Second line", 11, 15);      // 第二行 —— **一个字都不许显示出来**
        go_read(28'd32);                       // clus = 32
        clr_expect;
        expstr("HELLO, WORLD!", 13);           // 后面 51 个必须全是 0
        chk_row;
        if (o_has_text !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case1: o_has_text should be 1"); end
        if (o_ch_cnt !== 7'd13) begin errs = errs + 1;
            $display("  [ERR] case1: o_ch_cnt = %0d (exp 13)", o_ch_cnt); end
        if (o_bad_utf8 !== 1'b0) begin errs = errs + 1;
            $display("  [ERR] case1: o_bad_utf8 should be 0 (plain ASCII is legal UTF-8)"); end
        // [7] 扇区地址：100 + (32-2)<<3 = 100 + 240 = 340
        if (last_addr !== 32'd340) begin errs = errs + 1;
            $display("  [ERR] case1: sec_addr = %0d (exp 340)", last_addr); end

        // ==============================================================
        // [2] 64 **字符**上限（100 个字符、没有行尾）
        // ==============================================================
        case_name = "case2 64-char cap";
        clr_sec;
        put_pattern10(100);                    // 100 个字符、**没有行尾**
        go_read(28'd32);
        clr_expect;
        exp_pattern10(64);                     // 只收前 64 个
        chk_row;
        if (o_has_text !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case2: o_has_text should be 1"); end
        if (o_ch_cnt !== 7'd64) begin errs = errs + 1;
            $display("  [ERR] case2: o_ch_cnt = %0d (exp 64)", o_ch_cnt); end

        // ==============================================================
        // [3] ★ 中文 UTF-8：头两个汉字（各 3 字节）+ CR ⇒ **2 个字符**
        // ==============================================================
        // ⚠ **字库里没有汉字时跳过这条**（`FE_USES_CJK` = 0）——
        //   中文能力（UTF-8 解码 / 查表）还都在，只是**暂时没装字**；
        //   等正式中文库进来，`FE_USES_CJK` 自动变 1，这条用例自动跑起来。
        if (`FE_USES_CJK) begin
            case_name = "case3 UTF-8 Chinese";
            clr_sec;
            put_utf8(0, `FE_CP1);                  // 字单里的第 1 个汉字
            put_utf8(3, `FE_CP2);                  // 第 2 个
            putb(6, 8'h0D);
            put_utf8(7, `FE_CP1);                  // CR 之后的 —— 一个字都不许出现
            go_read(28'd32);
            clr_expect;
            expi(0, GI_CJK1);
            expi(1, GI_CJK2);
            chk_row;
            if (o_ch_cnt !== 7'd2) begin errs = errs + 1;
                $display("  [ERR] case3: o_ch_cnt = %0d (exp 2 -- a CJK char is 3 BYTES, we count CHARACTERS)",
                         o_ch_cnt); end
            if (o_has_text !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] case3: o_has_text should be 1"); end
            if (o_bad_utf8 !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] case3: o_bad_utf8 should be 0 (legal UTF-8)"); end
        end else
            $display("  test [3] SKIPPED: no CJK in the font yet (capability is there, just no glyphs)");

        // ==============================================================
        // [4] 没配对的图：不碰卡 + 行清空 + has_text=0
        // ==============================================================
        case_name = "case4 no TXT (NONE)";
        req_before = req_cnt;
        go_read(28'hFFFFFFF);                  // NONE
        clr_expect;                            // ★ 整行必须是空的（上一张的字要消失）
        chk_row;
        if (o_has_text !== 1'b0) begin errs = errs + 1;
            $display("  [ERR] case4: o_has_text should be 0"); end
        if (req_cnt !== req_before) begin errs = errs + 1;
            $display("  [ERR] case4: touched the card (req %0d -> %0d)", req_before, req_cnt); end

        // ==============================================================
        // [5] 尾巴不许残留：先 64 字、再 2 字
        // ==============================================================
        case_name = "case5 tail must be cleared";
        clr_sec;
        put_pattern10(100);
        go_read(28'd32);
        clr_expect;
        exp_pattern10(64);
        chk_row;                               // 先确认长的那条进去了（否则下面那条判据是空转的）
        clr_sec;
        putb(0, "h"); putb(1, "i"); putb(2, 8'h0D); putb(3, 8'h0A);
        go_read(28'd32);
        clr_expect;
        expstr("HI", 2);                       // ★ 后 62 个必须是 0（不是上一次那条长文本的尾巴）
        chk_row;

        // ==============================================================
        // [6] 空扇区 ⇒ o_fail + 原地重发，第二笔成功
        // ==============================================================
        case_name = "case6 empty-sector retry";
        clr_sec;
        putstr("recovered", 9);
        putb(9, 8'h0D);
        empty_left = 1;                        // 下一笔请求先来一次空扇区
        go_read(28'd32);
        clr_expect;
        expstr("RECOVERED", 9);
        chk_row;
        if (o_fail !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case6: o_fail should be latched after an empty sector"); end
        if (o_has_text !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case6: o_has_text should be 1 after a successful retry"); end

        // ==============================================================
        // [7] ★ 请求发出去了、read_end 永远不回来 ⇒ **必须超时兜底**，不许静默挂死 ★
        //   2026-10-13 板上就是这个样：o_busy 永远 1、o_fail 不置、o_toggle 永不翻转
        //   ⇒ 屏幕上的字幕**永远不刷新**（连切图都不变）。判据盯的就是这一条。
        // ==============================================================
        case_name = "case7 recv timeout";
        clr_sec;
        putstr("SHOULD NOT APPEAR", 16);
        sd_stall   = 1;                        // 卡不回应
        fire_and_wait_timeout;
        if (o_fin_seen !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case7: never finished (silent hang!) -- the timeout did not work"); end
        if (o_retry === 4'd0) begin errs = errs + 1;
            $display("  [ERR] case7: retry stayed 0 (timeout was not treated as a failure)"); end
        clr_expect;                            // 这一行必须是空的（超时 ⇒ 没内容）
        chk_row;
        if (o_has_text !== 1'b0) begin errs = errs + 1;
            $display("  [ERR] case7: o_has_text should be 0"); end
        sd_stall = 0;
        ss       = SS_IDLE;                    // ⚠ 必须把假 SD 从 SS_SEND 里拉出来，
                                               //   否则它永远卡在那一步、后面所有 case 都收不到数据
        repeat (10) @(posedge clk_w);

        // ==============================================================
        // [8] ★ NUL **不再是"行尾"，是跳过** ★ —— 专盯 UTF-16 / 带 NUL 的文件
        //   板上踩过：解析器把 0x00 当行尾 ⇒ 读到"首字节就是 00"的扇区时**一个字都不存**，
        //   而且因为"收字节了"⇒ 也不置 o_fail ⇒ **完全静默**。
        //   这里喂一个 UTF-16 味的字节流：S 00 U 00 N 00 CR 00 ...
        // ==============================================================
        case_name = "case8 NUL is skipped";
        clr_sec;
        putb(0, "S"); putb(1, 8'h00);
        putb(2, "U"); putb(3, 8'h00);
        putb(4, "N"); putb(5, 8'h00);
        putb(6, 8'h0D); putb(7, 8'h00);       // CR 仍然是行尾
        putb(8, "X");                          // CR 之后不许出现
        go_read(28'd32);
        clr_expect;
        expstr("SUN", 3);
        chk_row;
        if (o_ch_cnt !== 7'd3) begin errs = errs + 1;
            $display("  [ERR] case8: o_ch_cnt = %0d (exp 3: NUL must be skipped, not treated as end-of-line)", o_ch_cnt); end

        // ==============================================================
        // [9] ★★ 非法 UTF-8（把 TXT 存成 ANSI/GBK 就是它）★★
        //   GBK 的 "中" = D6 D0：0xD6 是合法的 2 字节头，但 0xD0 不是续字节
        //   ⇒ 序列作废 + **o_bad_utf8 置起** + 这一行**什么都没有**（不是乱码、不是卡死）
        //   ⚠ 这条判据就是给用户看的："字幕一片空白" 时能一眼分出是编码不对。
        // ==============================================================
        case_name = "case9 bad UTF-8 (GBK file)";
        clr_sec;
        putb(0, 8'hD6); putb(1, 8'hD0);        // GBK "中"
        putb(2, 8'hBA); putb(3, 8'hC3);        // GBK "好"
        putb(4, 8'h0D);
        go_read(28'd32);
        clr_expect;                            // 一个字符都没有
        chk_row;
        if (o_bad_utf8 !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] case9: o_bad_utf8 should be latched for a GBK file"); end
        if (o_has_text !== 1'b0) begin errs = errs + 1;
            $display("  [ERR] case9: o_has_text should be 0 (GBK cannot decode => blank line)"); end
        if (o_ch_cnt !== 7'd0) begin errs = errs + 1;
            $display("  [ERR] case9: o_ch_cnt = %0d (exp 0)", o_ch_cnt); end

        // ==============================================================
        // [10] ★ 混排：**BOM + 汉字 + 全角标点 + ASCII + 小写**
        //   EF BB BF(UTF-8 BOM，必须跳过) 中 文 ，A b CR
        //   ⇒ 4 个字符：中(130) 文(264) ，(95) A(33)；小写 b ⇒ 大写 B(34)
        // ==============================================================
        // ⚠ 同 case3：字库里没有汉字时，这条退化成"**只钉 BOM 跳过 + 小写转大写**"
        if (`FE_USES_CJK) begin
            case_name = "case10 BOM+mixed";
            clr_sec;
            putb(0, 8'hEF); putb(1, 8'hBB); putb(2, 8'hBF);      // BOM U+FEFF
            put_utf8(3, `FE_CP1);                                // 第 1 个汉字（3 字节 ⇒ 3..5）
            put_utf8(6, `FE_CP2);                                // 第 2 个（6..8）
            put_utf8(9, `FE_CP_P);                               // 全角标点（9..11）
            putb(12, "A");
            putb(13, "b");                                       // 小写 ⇒ 必须转成大写（序号 34）
            putb(14, 8'h0D);
            go_read(28'd32);
            clr_expect;
            expi(0, GI_CJK1);
            expi(1, GI_CJK2);
            expi(2, GI_PUNC);
            expi(3, 10'd33);                                     // 'A'
            expi(4, 10'd34);                                     // 'B'（小写 b 转来的）
            chk_row;
            if (o_ch_cnt !== 7'd5) begin errs = errs + 1;
                $display("  [ERR] case10: o_ch_cnt = %0d (exp 5: the BOM must not take a cell)", o_ch_cnt); end
            if (o_bad_utf8 !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] case10: o_bad_utf8 should be 0"); end
        end else begin
            case_name = "case10 BOM+ASCII";
            clr_sec;
            putb(0, 8'hEF); putb(1, 8'hBB); putb(2, 8'hBF);   // UTF-8 BOM（必须跳过）
            putb(3, "A");
            putb(4, "b");                                     // 小写 ⇒ 必须转成大写
            putb(5, 8'h0D);
            go_read(28'd32);
            clr_expect;
            expi(0, 10'd33);                                  // 'A'
            expi(1, 10'd34);                                  // 'B'（小写 b 转来的）
            chk_row;
            if (o_ch_cnt !== 7'd2) begin errs = errs + 1;
                $display("  [ERR] case10: o_ch_cnt = %0d (exp 2: BOM 不占格)", o_ch_cnt); end
            if (o_bad_utf8 !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] case10: o_bad_utf8 should be 0"); end
        end

        // ==============================================================
        // [11] ★ **解码兜底**：`D_TECW` 等不到 "解码完" 时必须自己收工 ★
        //   第二个 DUT（`dut_short`）的解码预算只有 12 拍 ⇒ 它**必然**超时。
        //   要的就是"超时之后它能走掉"：收工过、忙线落下、toggle 翻过。
        //   （主 DUT 在同一次读里正常解码 —— 上面 case3 已经钉过它的内容）
        // ==============================================================
        case_name = "case11 decode-timeout guard";
        clr_sec;
        put_utf8(0, 16'h4E2D);                 // 中
        put_utf8(3, 16'h6587);                 // 文
        putb(6, 8'h0D);
        begin : chk_dec_to
            reg x_tog_before;
            x_tog_before = x_toggle;
            go_read(28'd32);                   // 这一笔同时喂给两个 DUT
            repeat (40) @(posedge clk_w);      // 给短预算那个 DUT 一点时间走完
            if (x_fin_seen !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] case11: short-budget DUT never finished (never reached T_FIN)"); end
            if (x_toggle === x_tog_before) begin errs = errs + 1;
                $display("  [ERR] case11: short-budget DUT o_toggle never flipped -- HUNG in the decode state"); end
            if (x_st !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] case11: short-budget DUT stuck in state %0d (not idle)", x_st); end
            if (x_busy !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] case11: short-budget DUT o_busy still 1"); end
            if (errs == 0 || x_busy === 1'b0)
                $display("  test 11 (decode timeout): guard works, it gave up and finished OK");
        end

        // ==============================================================
        repeat (20) @(posedge clk_w);
        $display("");
        if (errs == 0) $display("==== tb_txt_reader : PASS ====");
        else           $display("==== tb_txt_reader : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    // 全程看门狗
    initial begin
        #120_000_000;
        $display("==== tb_txt_reader : FAIL (global timeout) ====");
        $finish;
    end

endmodule
