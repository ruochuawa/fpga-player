// ============================================================================
//  tb_param_perimg.v —— [M10c4] **每张图一套显示参数**（亮度/对比度/滚动方向）的判据
//
//  【要钉住的语义（这是规格，不是实现）】
//    ① **上电全部默认**：所有图的亮度 0 / 对比度 ×1 / 方向右→左。
//    ② ★★ **只这张图范围（默认）：一改只改一张** —— 别的图**一点都不动**。
//    ③ **三个参数（方向/亮度/对比度）各自独立**，互不干扰。
//    ④ **切图回来还记得**。
//    ⑤ **菜单项不对不写**；⑥ **不在配置模式不写**。
//    ⑦ ★★ **切到"全部图"范围的那一刻 ⇒ 三个参数全部回默认**
//       （用户 2026-10-15 的要求："否则可能每张图片的参数不对齐"）。
//    ⑧ ★★ **在"全部图"范围里改值 ⇒ 所有图一起变**（且是齐的）。
//    ⑨ **切回"只这张图"之后，刚才全图设的值还在**（对齐的还在），再调只改一张。
//    ⑩ **回灌**：切图 / 进配置模式 / **切到"全部图"之后那一拍**，各给一拍，
//       值 = 当前这张图的有效值。
//    ⑪ ★ **回灌不许被当成用户改值**（否则会把没设过的图标成"设过"）。
//    ⑫ 不空转。
//
//  【★ 这个 tb 把 `ui_ctrl` 的编辑寄存器也建了模】
//    真实系统里 `i_*_in` 由 `ui_ctrl` 持有：**回灌装载** + **KEY4 改值**。
//    不建这个模，回灌就是**开环**的，第 ⑪ 条根本测不出来。
//    建模规则与 RTL 一致：**回灌优先于按键**（RTL 里回灌写在编辑块的最后）。
//
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_param_perimg;

    localparam [2:0] MENU_DIR = 3'd0, MENU_BR = 3'd1, MENU_CT = 3'd2, MENU_VOL = 3'd3;
    localparam [3:0] MENU_SCOPE = 4'd6;      // ★ [M11a22] 全局项号：3→4..9 整体后移
    localparam signed [2:0] BR_DFLT = 3'sd0;    // = `V2_ADJ_BR_DFLT`
    localparam        [2:0] CT_DFLT = 3'd1;     // = `V2_ADJ_CT_DFLT`
    localparam              DIR_DFLT = 1'b0;    // 右→左

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    reg  [4:0]        img_idx  = 5'd0;
    reg               cfg_mode = 1'b0;
    reg  [3:0]        menu_sel = MENU_DIR;   // ★ [M11a13] 4 位（0..8）
    reg               scope    = 1'b0;          // 0 = 只这张图／1 = 全部图
    reg               logo_mode = 1'b0;         // ★ [M11a39] 动图模式
    wire signed [2:0] o_br;
    wire [2:0]        o_ct;
    wire              o_dir;
    wire              o_seed_en;
    wire signed [2:0] o_seed_br;
    wire [2:0]        o_seed_ct;
    wire              o_seed_dir;
    // ★ [M11a22] 音量
    wire [2:0]        o_vol;
    wire [2:0]        o_seed_vol;

    // ---- 最小化模拟 `ui_ctrl`：三个编辑寄存器 + 回灌装载（优先）+ KEY4 改值 ----
    reg               dial_now = 1'b0;          // 一拍：模拟按了一次 KEY4
    reg  [3:0]        dial_sel = MENU_BR;
    reg  signed [2:0] dial_val = 3'sd0;
    reg  signed [2:0] br_in    = BR_DFLT;
    reg        [2:0]  ct_in    = CT_DFLT;
    reg               dir_in   = DIR_DFLT;
    reg        [2:0]  vol_in   = 3'd3;      // ★ [M11a22] 音量编辑寄存器（0..3；默认 3 = 1/1）

    // [M10c6] "用户改了哪一项"的脉冲 —— 真实系统里由 `ui_ctrl` 给（按键时序），
    //   **只在 `dial_now`（= 按了 KEY4）那一拍发**。回灌**不发脉冲** ⇒ 天然"不算改值"。
    reg               br_evt = 1'b0, ct_evt = 1'b0, dir_evt = 1'b0, vol_evt = 1'b0;
    // [M10c6] "只改值、不发脉冲"的注入口 —— 用来验"**光改值不算用户改值**"这条 (tb 的 [14])
    reg               force_now = 1'b0;
    reg  signed [2:0] force_br  = 3'sd0;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            br_in <= BR_DFLT; ct_in <= CT_DFLT; dir_in <= DIR_DFLT; vol_in <= 3'd3;
            br_evt <= 1'b0; ct_evt <= 1'b0; dir_evt <= 1'b0; vol_evt <= 1'b0;
        end else begin
            br_evt <= 1'b0; ct_evt <= 1'b0; dir_evt <= 1'b0; vol_evt <= 1'b0;   // 默认清（后写的赢）
            if (o_seed_en) begin          // ★ 回灌优先（与 RTL 一致），**且不发脉冲**
                br_in <= o_seed_br; ct_in <= o_seed_ct; dir_in <= o_seed_dir; vol_in <= o_seed_vol;
            end else if (force_now) begin // 只改值、**不发脉冲**（[14] 用）
                br_in <= force_br;
            end else if (dial_now) begin  // 用户按 KEY4 ⇒ **改值 + 发脉冲**
                case (dial_sel)
                    MENU_DIR: begin dir_in <= ~dir_in;   dir_evt <= 1'b1; end
                    MENU_BR:  begin br_in  <= dial_val;  br_evt  <= 1'b1; end
                    MENU_VOL: begin vol_in <= dial_val;  vol_evt <= 1'b1; end
                    default:  begin ct_in  <= dial_val;  ct_evt  <= 1'b1; end
                endcase
            end
        end
    end

    // [M11a5] 断电记忆：导出 / 恢复
    reg  [4:0]        dump_idx = 5'd0;
    wire signed [2:0] dump_br, dump_g_br;
    wire [2:0]        dump_ct, dump_g_ct;
    wire              dump_dir, dump_g_dir;
    wire              dump_br_ovr, dump_ct_ovr, dump_dir_ovr;
    wire [2:0]        dump_vol, dump_g_vol;   // ★ [M11a22]
    wire              dump_vol_ovr;

    reg  [7:0]        rest_idx = 8'd0;
    reg               rest_vld = 1'b0;
    reg  [7:0]        rest_byte = 8'd0;
    reg               rest_commit = 1'b0, rest_scope = 1'b0, rest_clear = 1'b0;

    param_perimg dut (
        .clk(clk), .rst(rst),
        .i_img_idx(img_idx), .i_cfg_mode(cfg_mode), .i_menu_sel(menu_sel), .i_scope(scope),
        .i_logo_mode(logo_mode),          // ★ [M11a39] 动图模式
        .i_br_in(br_in), .i_ct_in(ct_in), .i_dir_in(dir_in), .i_vol_in(vol_in),
        .i_br_evt(br_evt), .i_ct_evt(ct_evt), .i_dir_evt(dir_evt), .i_vol_evt(vol_evt),   // [M10c6]/[M11a22]
        .i_dump_idx(dump_idx),
        .o_dump_br(dump_br), .o_dump_ct(dump_ct), .o_dump_dir(dump_dir),
        .o_dump_br_ovr(dump_br_ovr), .o_dump_ct_ovr(dump_ct_ovr), .o_dump_dir_ovr(dump_dir_ovr),
        .o_dump_g_br(dump_g_br), .o_dump_g_ct(dump_g_ct), .o_dump_g_dir(dump_g_dir),
        .o_dump_vol(dump_vol), .o_dump_vol_ovr(dump_vol_ovr), .o_dump_g_vol(dump_g_vol),
        .i_rest_idx(rest_idx), .i_rest_vld(rest_vld), .i_rest_byte(rest_byte),
        .i_rest_commit(rest_commit), .i_rest_scope(rest_scope), .i_rest_clear(rest_clear),
        .o_br(o_br), .o_ct(o_ct), .o_dir(o_dir), .o_vol(o_vol),
        .o_seed_en(o_seed_en), .o_seed_br(o_seed_br),
        .o_seed_ct(o_seed_ct), .o_seed_dir(o_seed_dir), .o_seed_vol(o_seed_vol)
    );

    integer errs = 0;
    integer seed_cnt = 0;
    always @(posedge clk) if (!rst && o_seed_en) seed_cnt = seed_cnt + 1;

    task adv; input integer n; begin repeat (n) @(posedge clk); end endtask
    // [M11a5] 恢复一个字节（idx + byte），两拍完成
    task rest_one; input [7:0] ix; input [7:0] by; begin
        @(negedge clk); rest_idx = ix; rest_byte = by; rest_vld = 1'b1;
        @(negedge clk); rest_vld = 1'b0; adv(2);
    end endtask

    task go_img;  input [4:0] kk; begin @(negedge clk); img_idx = kk; adv(4); end endtask
    task enter_cfg; begin @(negedge clk); cfg_mode = 1'b1; adv(4); end endtask
    task exit_cfg;  begin @(negedge clk); cfg_mode = 1'b0; adv(4); end endtask
    task menu_to;   input [3:0] it; begin @(negedge clk); menu_sel = it; adv(2); end endtask

    // 用户按 KEY4（配置模式）：改当前项
    task key4; input [3:0] it; input signed [2:0] v; begin
        menu_to(it);
        @(negedge clk); dial_now = 1'b1; dial_sel = it; dial_val = v;
        @(negedge clk); dial_now = 1'b0; adv(6);
    end endtask

    // 切作用范围（= 配置菜单第 4 项按 KEY4）—— 只驱动 i_scope，不产生参数事件
    task set_scope; input s_; begin
        menu_to(MENU_SCOPE);
        @(negedge clk); scope = s_; adv(6);
    end endtask

    // 检查"这张图的三个值"
    task chk3; input [4:0] kk; input signed [2:0] eb; input [2:0] ec; input dir_ed;
        begin
            go_img(kk);
            if (o_br !== eb) begin errs = errs + 1;
                $display("  [ERR] img%0d brightness=%0d (exp %0d)", kk, o_br, eb); end
            if (o_ct !== ec) begin errs = errs + 1;
                $display("  [ERR] img%0d contrast=%0d (exp %0d)", kk, o_ct, ec); end
            if (o_dir !== dir_ed) begin errs = errs + 1;
                $display("  [ERR] img%0d direction=%0d (exp %0d)", kk, o_dir, dir_ed); end
        end
    endtask

    initial begin
        rst = 1; adv(6); rst = 0; adv(4);

        // ================================================================
        // [1] 上电：所有图都是默认
        // ================================================================
        chk3(5'd0,  BR_DFLT, CT_DFLT, DIR_DFLT);
        chk3(5'd7,  BR_DFLT, CT_DFLT, DIR_DFLT);
        chk3(5'd31, BR_DFLT, CT_DFLT, DIR_DFLT);
        if (errs == 0) $display("  test [1] (power-on: every image is at default): OK");

        // ================================================================
        // [2][3] 只这张图范围：**一改只改一张**（亮度、方向各试一遍）
        // ================================================================
        enter_cfg;
        go_img(5'd3); key4(MENU_BR, 3'sd2);            // 图 3 亮度 → +2
        key4(MENU_DIR, 3'sd0);                         // 图 3 方向 → 翻一次
        exit_cfg;
        chk3(5'd3, 3'sd2, CT_DFLT, 1'b1);              // 只有图 3 变了
        chk3(5'd4, BR_DFLT, CT_DFLT, DIR_DFLT);        // ★ 别的图**一点都不动**
        chk3(5'd20, BR_DFLT, CT_DFLT, DIR_DFLT);
        $display("  test [2][3] (scope=this-image: one dial touches ONE image only): OK");

        // ================================================================
        // [4][5] 三个参数各自独立；切图回来还记得
        // ================================================================
        enter_cfg; go_img(5'd3); key4(MENU_CT, 3'd4); exit_cfg;   // 图 3 对比度 → ×2
        chk3(5'd3, 3'sd2, 3'd4, 1'b1);                 // 三个值都在、互不干扰
        go_img(5'd9); go_img(5'd3);                    // 来回切
        chk3(5'd3, 3'sd2, 3'd4, 1'b1);
        $display("  test [4][5] (switch away and back keeps all three; they are independent): OK");

        // ================================================================
        // [6] 菜单停在"作用范围"上按 KEY4（只翻 scope）⇒ 不许写任何一格
        //     ★ 要"改完再改一次"才看得出（否则"被误写"和"跟默认值"恰好同值 ⇒ 假绿）
        // ================================================================
        enter_cfg; go_img(5'd11);
        menu_to(MENU_SCOPE);                            // 菜单停在第 4 项
        // ★ [M10c6] 发一个"亮度变了"的**脉冲**，但菜单停在"作用范围"上 ⇒ 不许写
        @(negedge clk); dial_now = 1'b1; dial_sel = MENU_BR; dial_val = -3'sd2;
        @(negedge clk); dial_now = 1'b0; adv(6);
        exit_cfg;
        chk3(5'd11, BR_DFLT, CT_DFLT, DIR_DFLT);        // 图 11 不许被写
        $display("  test [6] (menu on SCOPE => no table write): OK");

        // ================================================================
        // [7] 不在配置模式改值 ⇒ 不许写
        // ================================================================
        cfg_mode = 1'b0; go_img(5'd11); menu_to(MENU_BR); adv(2);
        // ★ [M10c6] 发"亮度"脉冲，但**不在配置模式** ⇒ 不许写
        @(negedge clk); dial_now = 1'b1; dial_sel = MENU_BR; dial_val = 3'sd2;
        @(negedge clk); dial_now = 1'b0; adv(6);
        chk3(5'd11, BR_DFLT, CT_DFLT, DIR_DFLT);
        $display("  test [7] (out of config mode => no table write): OK");

        // ================================================================
        // [8] ★★ 切到"全部图" ⇒ **三个参数全部回默认**（清掉所有每图设置）
        // ================================================================
        enter_cfg; set_scope(1'b1); exit_cfg;
        chk3(5'd3,  BR_DFLT, CT_DFLT, DIR_DFLT);        // 图 3 之前设过 ⇒ 现在必须回默认
        chk3(5'd0,  BR_DFLT, CT_DFLT, DIR_DFLT);
        chk3(5'd31, BR_DFLT, CT_DFLT, DIR_DFLT);
        $display("  test [8] (entering scope=ALL resets EVERYTHING to default): OK");

        // ================================================================
        // [9][10] 在"全部图"范围里改 ⇒ **所有图一起变**
        // ================================================================
        enter_cfg;
        key4(MENU_BR, -3'sd2);                          // 亮度 → −2
        key4(MENU_DIR, 3'sd0);                          // 方向 → 翻一次
        exit_cfg;
        chk3(5'd0,  -3'sd2, CT_DFLT, 1'b1);
        chk3(5'd3,  -3'sd2, CT_DFLT, 1'b1);
        chk3(5'd31, -3'sd2, CT_DFLT, 1'b1);             // ★ 所有图都一样（对齐）
        $display("  test [9][10] (scope=ALL: one dial moves EVERY image, uniformly): OK");

        // ================================================================
        // [11] 切回"只这张图" ⇒ 全图设的值还在；再调只改一张
        // ================================================================
        enter_cfg; set_scope(1'b0); exit_cfg;
        chk3(5'd0, -3'sd2, CT_DFLT, 1'b1);              // 值还在
        enter_cfg; go_img(5'd9); key4(MENU_BR, 3'sd2); exit_cfg;
        chk3(5'd9, 3'sd2, CT_DFLT, 1'b1);               // 图 9 变了
        chk3(5'd0, -3'sd2, CT_DFLT, 1'b1);              // 别的图没动
        $display("  test [11] (back to scope=this-image: the value survives, one dial = one image): OK");

        // ================================================================
        // [12] 回灌：切图 / 进配置模式 / 切到"全部图"之后那一拍，各给一拍
        // ================================================================
        begin : c12
            integer c0, c1, c2;
            exit_cfg;
            go_img(5'd2); adv(2);
            c0 = seed_cnt;
            go_img(5'd9);                               // 切到"设过"的图 9（亮度 +2）
            if (seed_cnt != c0 + 1) begin errs = errs + 1;
                $display("  [ERR] [12] image change gave %0d seed pulses (exp 1)", seed_cnt - c0); end
            else if (o_seed_br !== 3'sd2) begin errs = errs + 1;
                $display("  [ERR] [12] seed must carry THAT image's value (got %0d exp 2)", o_seed_br); end
            else $display("  test [12a] (image change seeds with that image's value): OK");

            c1 = seed_cnt;
            enter_cfg;
            if (seed_cnt != c1 + 1) begin errs = errs + 1;
                $display("  [ERR] [12] entering config mode gave %0d seed pulses (exp 1)", seed_cnt - c1); end
            else $display("  test [12b] (entering config mode also seeds): OK");

            c2 = seed_cnt;
            set_scope(1'b1);                            // ★ 切到"全部图"：清表之后**也要回灌**
            if (seed_cnt != c2 + 1) begin errs = errs + 1;
                $display("  [ERR] [12] entering scope=ALL gave %0d seed pulses (exp 1)", seed_cnt - c2); end
            else if (o_seed_br !== BR_DFLT) begin errs = errs + 1;
                $display("  [ERR] [12] seed after reset must carry the DEFAULT (got %0d exp %0d)",
                         o_seed_br, BR_DFLT); end
            else $display("  test [12c] (switching to scope=ALL seeds with the reset default): OK");
            set_scope(1'b0);
        end

        // ================================================================
        // [13] ★ 回灌不许被当成"用户改值"
        //   配置模式里从"设过的图"切到"没设过的图" ⇒ 编辑寄存器被回灌成默认
        //   ⇒ "值变了" ⇒ 不挡就会把那格**误标成"设过"**（显示值看不出，**白盒**看 br_ovr）
        // ================================================================
        begin : c13
            exit_cfg;
            //   ⚠ 这里**自己搭状态**：不能依赖前面某张图的值 —— [8]/[12] 那两次
            //     "切到全部图 ⇒ 全部回默认"**已经把所有每图设置清掉了**（那正是 [8] 要验的行为）。
            go_img(5'd5); enter_cfg; key4(MENU_BR, -3'sd2);   // 图 5 → −2（这一张"设过"）
            go_img(5'd2);                                     // 先离开
            menu_to(MENU_BR); adv(2);
            go_img(5'd5);                                     // ★ 配置模式里切回"设过"的图 5
            if (o_seed_br !== -3'sd2) begin errs = errs + 1;
                $display("  [ERR] [13] seed value wrong (got %0d exp -2)", o_seed_br); end
            go_img(5'd8);                                     // ★ 再切到**没设过**的图 8
            if (dut.br_ovr[8] !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] [13] seeding got treated as a user adjust: untouched img8 was MARKED"); end
            else $display("  test [13] (seeding is NOT a user adjust -- untouched image stays unmarked): OK");
            exit_cfg;
        end

        // ================================================================
        // [14] ★★ [M10c6] **只改值、不发脉冲 ⇒ 不许写** ★★
        //   这条就是"消掉那处脆弱"的性质本身：事件**只听 `ui_ctrl` 的脉冲**，
        //   不再"对比上一拍的值" ⇒ 回灌（或任何别的值变化）**都不可能被误当成用户改值**，
        //   也就不需要 `seed_hold` 那种"挡 4 拍"的窗口 —— 而正是那个窗口会把
        //   落进去的真实改动吞掉（板上 80ns 碰不到，但那是真脆弱）。
        // ================================================================
        begin : c14
            exit_cfg; go_img(5'd2); enter_cfg; menu_to(MENU_BR); adv(2);
            @(negedge clk); force_now = 1'b1; force_br = 3'sd2; adv(6); force_now = 1'b0; adv(4);
            if (dut.br_ovr[2] !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] [14] a bare value change (NO KEY4 pulse) wrote the table"); end
            else $display("  test [14] (value change WITHOUT a KEY4 pulse => no table write): OK");
            exit_cfg;
        end

        // ================================================================
        // [15b] ★★★ [M11a5] **整份状态恢复**（全局值 + 每图独立 + 回默认）★★★
        //   · idx 1 = 全局值；idx 2+2i = 第 i 张"设过"标志；idx 3+2i = 第 i 张三个值
        //   ★ 牙齿：去掉 `i_rest_vld` 那几条分支 ⇒ 本段立刻变红。
        // ================================================================
        begin : c15b
            @(negedge clk); rst = 1; adv(4); @(negedge clk); rst = 0; adv(6);
            if (o_br !== BR_DFLT || o_ct !== CT_DFLT || o_dir !== DIR_DFLT) begin
                errs = errs + 1;
                $display("  [ERR] [15b] reset state is not the default (%0d/%0d/%0d)",
                         o_br, o_ct, o_dir);
            end
            // 全局值：亮度 +2 / 对比度 4 / 方向 1
            rest_one(8'd1, {3'sd2, 3'd4, 1'b1, 1'b0});
            if (o_br !== 3'sd2 || o_ct !== 3'd4 || o_dir !== 1'b1) begin
                errs = errs + 1;
                $display("  [ERR] [15b] global restore did not reach the EFFECTIVE values (%0d/%0d/%0d exp 2/4/1)",
                         o_br, o_ct, o_dir);
            end else $display("  test [15b] (global restore reaches the EFFECTIVE values): OK");
            // 换到别的图：没被单独设过 ⇒ 跟随全局
            go_img(5'd7);
            if (o_br !== 3'sd2 || o_ct !== 3'd4 || o_dir !== 1'b1) begin
                errs = errs + 1;
                $display("  [ERR] [15c] another untouched image did not follow the restored global");
            end else $display("  test [15c] (untouched images follow the restored global): OK");
            // 每图独立：图 3 单独设成 亮度 -2 / 对比度 0 / 方向 0
            rest_one(8'd8,  {3'b111, 5'b0});                 // idx 2+2*3 = 8：三个"设过"标志
            // ⚠ 必须**正好 8 位**：`{-3'sd2, 3'd0, 1'b0, 2'b00}` 是 9 位，会截掉最高位（踩过）
            rest_one(8'd9,  8'b1100_0000);                    // idx 3+2*3 = 9：{-2, 0, 0, 00}
            go_img(5'd3);
            if (o_br !== -3'sd2 || o_ct !== 3'd0 || o_dir !== 1'b0) begin
                errs = errs + 1;
                $display("  [ERR] [15e] per-image restore for img3 failed (%0d/%0d/%0d exp -2/0/0)",
                         o_br, o_ct, o_dir);
            end else $display("  test [15e] (per-image restore is independent): OK");
            // 回到没设过的图：仍然跟随全局
            go_img(5'd7);
            if (o_br !== 3'sd2 || o_ct !== 3'd4 || o_dir !== 1'b1) begin
                errs = errs + 1;
                $display("  [ERR] [15e] untouched image lost the restored global");
            end
            // 进配置模式时回灌给 ui_ctrl 的也必须是恢复值
            go_img(5'd3); enter_cfg;
            if (o_seed_br !== -3'sd2 || o_seed_ct !== 3'd0 || o_seed_dir !== 1'b0) begin
                errs = errs + 1;
                $display("  [ERR] [15d] seed after restore carries the wrong value (%0d/%0d/%0d)",
                         o_seed_br, o_seed_ct, o_seed_dir);
            end else $display("  test [15d] (seed after restore carries the restored values): OK");
            exit_cfg;
            // 记录坏了 ⇒ 回默认（所有 ovr 清零、g_* 回默认）
            @(negedge clk); rest_clear = 1'b1; adv(3); @(negedge clk); rest_clear = 1'b0; adv(3);
            go_img(5'd3);
            if (o_br !== BR_DFLT || o_ct !== CT_DFLT || o_dir !== DIR_DFLT) begin
                errs = errs + 1;
                $display("  [ERR] [15f] clear did not go back to defaults (%0d/%0d/%0d)",
                         o_br, o_ct, o_dir);
            end else $display("  test [15f] (bad record / SAVE OFF => defaults): OK");
        end

        // ================================================================
        // [16] ★★ [M11a22] 音量：每图 / 全局 / 恢复
        // ================================================================
        $display("  [16] volume: per-image vs global, dump/restore");
        // 先回默认（所有 ovr 清、g_vol = 7）
        @(negedge clk); rest_clear = 1'b1; adv(3); @(negedge clk); rest_clear = 1'b0; adv(3);
        enter_cfg;
        set_scope(1'b0);                 // 只这张图
        go_img(5'd5);
        key4(MENU_VOL, 3'd2);            // 第 5 张 = 2
        if (o_vol !== 3'd2) begin errs = errs + 1;
            $display("  [ERR] [16a] volume ONE: img5=%0d (exp 2)", o_vol); end
        go_img(5'd4);
        if (o_vol !== 3'd3) begin errs = errs + 1;
            $display("  [ERR] [16b] img4 must follow the global default 3, got %0d", o_vol); end
        go_img(5'd5);
        if (o_vol !== 3'd2) begin errs = errs + 1;
            $display("  [ERR] [16c] img5 override lost after a switch (%0d)", o_vol); end
        else $display("  test [16a-c] (ONE: only img5 changes; others follow global): OK");

        // 切到 ALL。★ 现有语义：scope_rise 会把一切回默认（包括音量）
        set_scope(1'b1);
        go_img(5'd5);
        if (o_vol !== 3'd3) begin errs = errs + 1;
            $display("  [ERR] [16d] scope ALL should reset to defaults first, got %0d", o_vol); end
        key4(MENU_VOL, 3'd2);            // 全局 = 2
        if (o_vol !== 3'd2) begin errs = errs + 1;
            $display("  [ERR] [16e] ALL: img5=%0d (exp 2)", o_vol); end
        go_img(5'd4);
        if (o_vol !== 3'd2) begin errs = errs + 1;
            $display("  [ERR] [16f] ALL: img4=%0d (exp 2)", o_vol); end
        else $display("  test [16d-f] (ALL: every image follows the global volume): OK");

        // 恢复：[67+i] = {ovr, vol}；[99] = 全局
        rest_one(8'd72, 8'b0000_1011);   // i=5: ovr=1, vol=3
        go_img(5'd5);
        if (o_vol !== 3'd3) begin errs = errs + 1;
            $display("  [ERR] [16g] restore img5 volume: got %0d (exp 3)", o_vol); end
        go_img(5'd4);
        if (o_vol !== 3'd2) begin errs = errs + 1;
            $display("  [ERR] [16h] img4 must still follow global 2, got %0d", o_vol); end
        rest_one(8'd99, 8'b0000_0001);   // 全局 = 1
        if (o_vol !== 3'd1) begin errs = errs + 1;
            $display("  [ERR] [16i] restore global volume: img4=%0d (exp 1)", o_vol); end
        else $display("  test [16g-i] (restore per-image + global volume): OK");
        exit_cfg;

        // 记录坏了 ⇒ 音量也回默认
        @(negedge clk); rest_clear = 1'b1; adv(3); @(negedge clk); rest_clear = 1'b0; adv(3);
        go_img(5'd5);
        if (o_vol !== 3'd3) begin errs = errs + 1;
            $display("  [ERR] [16j] clear must reset volume to 3, got %0d", o_vol); end
        else $display("  test [16j] (bad record resets volume to default): OK");

        // 回灌：o_seed_vol 必须等于生效值
        go_img(5'd4);
        if (o_seed_vol !== o_vol) begin errs = errs + 1;
            $display("  [ERR] [16k] seed_vol=%0d != o_vol=%0d", o_seed_vol, o_vol); end
        else $display("  test [16k] (seed carries the effective volume): OK");

        // ================================================================
        // [17] ★★ [M11a39] 动图模式：输出**只用全局值**、改值**只改全局值**
        //   ① 先在正常模式给图 20/21 各设一个**不同**的每图亮度
        //   ② 切到动图模式：两张都应立刻显示全局值（不是各自的每图值）
        //   ③ 动图模式改亮度 ⇒ 两张一起变（全局）
        //   ④ 回正常模式 ⇒ 图 20/21 的每图值**原样还在**（动图没污染表）
        // ================================================================
        begin : c17_logo
            exit_cfg;
            logo_mode = 1'b0;
            enter_cfg; set_scope(1'b0);
            go_img(5'd20); key4(MENU_BR, -3'sd2);   // 图 20 → −2
            go_img(5'd21); key4(MENU_BR,  3'sd2);   // 图 21 → +2
            exit_cfg;
            go_img(5'd20);
            if (o_br !== -3'sd2) begin errs = errs + 1;
                $display("  [ERR] [17a] img20 per-image brightness=%0d (exp -2)", o_br); end
            go_img(5'd21);
            if (o_br !== 3'sd2) begin errs = errs + 1;
                $display("  [ERR] [17b] img21 per-image brightness=%0d (exp +2)", o_br); end

            // 切到动图模式，改全局亮度 = 0
            logo_mode = 1'b1;
            enter_cfg; key4(MENU_BR, 3'sd0); exit_cfg;
            go_img(5'd20);
            if (o_br !== 3'sd0) begin errs = errs + 1;
                $display("  [ERR] [17c] logo mode must use GLOBAL brightness (img20=%0d exp 0)", o_br); end
            go_img(5'd21);
            if (o_br !== 3'sd0) begin errs = errs + 1;
                $display("  [ERR] [17d] logo mode must use GLOBAL brightness (img21=%0d exp 0)", o_br); end

            // 回正常模式：两张的每图值必须原样
            logo_mode = 1'b0;
            go_img(5'd20);
            if (o_br !== -3'sd2) begin errs = errs + 1;
                $display("  [ERR] [17e] logo edit polluted img20 (got %0d exp -2)", o_br); end
            go_img(5'd21);
            if (o_br !== 3'sd2) begin errs = errs + 1;
                $display("  [ERR] [17f] logo edit polluted img21 (got %0d exp +2; ovr=%b tbl=%0d g=%0d)",
                         o_br, dut.br_ovr[21], dut.br_tbl[21], dut.g_br); end
            else $display("  test [17] (logo mode: global only, per-image tables untouched): OK");
        end

        // ================================================================
        // [15] 不空转
        // ================================================================
        if (seed_cnt == 0) begin errs = errs + 1;
            $display("  [ERR] [15] no seed pulse ever seen"); end

        adv(10);
        $display("");
        if (errs == 0) $display("==== tb_param_perimg : PASS ====");
        else           $display("==== tb_param_perimg : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #6_000_000;
        $display("==== tb_param_perimg : FAIL (global timeout) ====");
        $finish;
    end

endmodule
