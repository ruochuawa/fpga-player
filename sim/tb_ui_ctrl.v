// ============================================================================
//  tb_ui_ctrl.v —— ui/ui_ctrl.v 的模块级仿真（ModelSim）
//
//  为什么可以仿真：ui_ctrl 是纯自研逻辑，不碰加密 IP、不碰 SD/HDMI。
//
//  检查项（对应 M4 的判据）：
//   1) 档位 → 帧数：SW1/SW2 给 0~3，ADC 未接（trim 恒 0x80）时
//      cfg_cycle_frames 应 = 120 / 240 / 480 / 960（= 2s/4s/8s/16s × 60）
//   2) ADC 微调口径：trim 变 → frames = base×(128+trim)>>8，并钳到 [60,1920]
//      （本 tb 直接用 force 改内部 adc_val 来覆盖，因为 FPGA 侧现在恒 0x80）
//   3) 拨码直通：cfg_disp_mode / cfg_osd_en 跟随 SW3 / SW4
//   4) 短按 vs 长按：短按给 o_key_next_synth 一个低电平脉冲**且不翻转配置模式**；
//      长按翻转 o_cfg_mode **且松手不给短按**（短/长互斥 —— 这是 M4 的重点）
//   5) 自动轮播：KEY4 短按开关；数够 cfg_cycle_frames 帧才发一次"下一张"
//   6) ★ 守卫：i_disp_pending=1 时**不许推进**（否则大图会被整张跳掉）★
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
//  跑法见 sim/run_sim.sh。
// ============================================================================
`timescale 1ns/1ps

`include "../user_source/hdl_source/params/display_params.vh"

module tb_ui_ctrl;

    // ---------------- 时钟：缩小频率，仿真才跑得动 ----------------
    //   CLK_FREQ_HZ 取 60000 ⇒ 每"帧" = 60000/60 = 1000 拍，好算又好等。
    //   LONG_MS=1 ⇒ 长按阈值 = (60000/1000)*1 = 60 拍。
    localparam integer CLK_HZ   = 60000;
    localparam integer TICK_PER = CLK_HZ / 60;      // 1000 拍 = 1 帧
    localparam integer LONG_CYC = (CLK_HZ / 1000) * 1;  // 60 拍 = "1ms" 长按阈值
    localparam [3:0] MENU_TOP = 4'd11;          // ★ [M11a43] 全局菜单 8 项：4..11
    localparam integer PULSE_CYC = (CLK_HZ / 1000) * 40;   // 与 ui_ctrl 内部的 PULSE_CYCLES 同式

    localparam real    TCLK = 10.0;                 // 10ns 一拍

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #(TCLK/2) clk = ~clk;

    reg  [1:0] sw_sel  = 2'd0;
    reg        sw_disp = 1'b0;
    reg        rest_save_all = 1'b1; // ★ [M11a36] 开机恢复的总闸值（SAVE ALL 回菜单）
    reg        key_cfg = 1'b1;      // 松开 = 1
    reg        key_auto= 1'b1;
    reg        pending = 1'b0;      // = bmp_loader 的 o_next_req_pending
    // ★ [M11a41] 动图模式 / gif 装载 / 保存脉冲
    reg        logo_mode_tb = 1'b0;
    reg        gif_load_tb = 1'b0;
    reg signed [2:0] gif_br_tb = 3'sd0;
    reg  [2:0] gif_ct_tb = 3'd1, gif_vol_tb = 3'd3;
    reg        gif_dir_tb = 1'b0, gif_sub_tb = 1'b1, gif_ts_tb = 1'b1, gif_wave_tb = 1'b1;
    wire       gif_save_en_tb;
    reg        gif_save_init_tb = 1'b1;
    reg        gif_save_load_tb = 1'b0;
    integer    gs_cnt = 0;

    wire [19:0] cfg_frames;
    wire        cfg_disp, cfg_osd, cfg_av;
    wire [1:0]  cfg_sel;
    wire [7:0]  cfg_trim;
    wire        o_next_short, o_cfg_mode, o_auto_en, key_next_synth;
    wire        cfg_subtitle_en;    // [M9③] 字幕层总开关（KEY4 长按翻）
    wire        cfg_layer_order;    // [M9③] 层序（配置模式里 KEY2 短按翻）
    wire        cfg_scroll_dir;     // [M9③] 滚动方向（配置模式里 KEY4 短按翻）
    wire        cfg_ts_en;          // [M9③] 时间戳总开关（KEY3 长按翻）
    wire signed [2:0] cfg_bright;   // [M10] 亮度档
    wire [2:0]  cfg_contrast;       // [M10] 对比度档
    wire [2:0]  cfg_volume;         // ★ [M11a22] 音量档
    wire [3:0]  cfg_menu_sel;       // ★ [M11a13] 4 位（0..8）
    wire [2:0]  cfg_set_saved;      // ★ [M11a13] 已确认的资源文件夹
    wire        set_confirm;        // ★ [M11a13]
    reg         key3_long = 0;      // ★ [M11a13] KEY3 长按脉冲（tb 直接给）
    reg         key3_short = 0;     // ★★ [M11a21] KEY3 短按（菜单里的反切）
    integer     set_conf_cnt = 0;
    always @(posedge clk) if (!rst && set_confirm) set_conf_cnt = set_conf_cnt + 1;
    wire        cfg_sw_dir;         // [M10f] 切图方向 0 = 正序／1 = 反序
    wire [2:0]  cfg_item_val;       // [M10] 当前项显示值
    wire        cfg_scope;          // [M10c4] 作用范围 0 = 只这张图／1 = 全部图
    wire        cfg_state_en;       // [M11a10] 本文件夹的 SAVE
    wire        cfg_save_all;       // [M11a19] SAVE ALL 总闸
    wire        adj_dir_evt, adj_br_evt, adj_ct_evt;   // [M10c6] "用户改了哪一项"的脉冲
    wire        adj_vol_evt;                           // ★ [M11a22]
    integer     vol_evt_cnt = 0;
    always @(posedge clk) if (!rst && adj_vol_evt) vol_evt_cnt = vol_evt_cnt + 1;

    // ★ [M11a17] 断电记忆恢复口 / "新文件夹第一次用"默认口（由 initial 块按需驱动）
    reg         rest_en = 0, rest_swrev = 0, rest_scope = 0, rest_sub = 0, rest_ts = 0;
    reg  [2:0]  rest_set = 3'd0;
    reg         rest_save_en = 1'b1;
    reg         rest_enable = 1'b0;
    reg         sw_defaults = 1'b0;
    reg         seed_en = 1'b0;
    reg signed [2:0] seed_br = 3'sd0;
    reg  [2:0]  seed_ct = 3'd1;
    reg         seed_dir = 1'b0;
    reg  [2:0]  seed_vol = 3'd7;     // ★ [M11a22]

    integer errs = 0;

    ui_ctrl #(
        .CLK_FREQ_HZ (CLK_HZ),
        .DEBOUNCE_MS (0),           // 0 ⇒ 钳到 1 拍，省时间
        .LONG_MS     (1)            // 长按阈值 = 60 拍
    ) dut (
        .clk              (clk),
        .rst              (rst),
        .i_sw_sel         (sw_sel),
        .i_sw_disp        (sw_disp),
        .i_rest_save_all  (rest_save_all),
        .i_key_cfg        (key_cfg),
        .i_key_auto       (key_auto),
        .i_disp_pending   (pending),
        .i_logo_mode      (logo_mode_tb),
        .i_gif_load       (gif_load_tb),
        .i_gif_br         (gif_br_tb),
        .i_gif_ct         (gif_ct_tb),
        .i_gif_dir        (gif_dir_tb),
        .i_gif_vol        (gif_vol_tb),
        .i_gif_sub        (gif_sub_tb),
        .i_gif_ts         (gif_ts_tb),
        .i_gif_wave       (gif_wave_tb),
        .i_gif_save_init  (gif_save_init_tb),
        .i_gif_save_load  (gif_save_load_tb),
        // [M10c4] 回灌入口：本 tb 用 [M11a17] 那一段临时把编辑寄存器设成非默认值
        .i_seed_en        (seed_en),
        .i_seed_br        (seed_br),
        .i_seed_ct        (seed_ct),
        .i_seed_dir       (seed_dir),
        .i_seed_vol       (seed_vol),
        .cfg_cycle_frames (cfg_frames),
        .cfg_disp_mode    (cfg_disp),
        .cfg_osd_en       (cfg_osd),
        .cfg_av_link      (cfg_av),
        .cfg_cycle_sel    (cfg_sel),
        .cfg_cycle_trim   (cfg_trim),
        .o_next_short     (o_next_short),
        .o_cfg_mode       (o_cfg_mode),
        .o_auto_en        (o_auto_en),
        .cfg_subtitle_en  (cfg_subtitle_en),   // [M9③] 长按 KEY4 翻这个
        .cfg_layer_order  (cfg_layer_order),
        .cfg_scroll_dir   (cfg_scroll_dir),
        .cfg_ts_en        (cfg_ts_en),
        .i_key3_long      (key3_long),   // ★ [M11a13] 文件夹菜单
        .i_key3_short     (key3_short),  // ★ [M11a21] 反切
        .i_rest_en        (rest_en),        // ★ [M11a17]（原来悬空：本 tb 没测过恢复）
        .i_rest_swrev     (rest_swrev),
        .i_rest_scope     (rest_scope),
        .i_rest_sub       (rest_sub),
        .i_rest_ts        (rest_ts),
        .i_rest_set       (rest_set),
        .i_rest_save_en   (rest_save_en),
        .i_rest_enable    (rest_enable),
        .i_sw_defaults    (sw_defaults),
        .cfg_bright       (cfg_bright),
        .cfg_contrast     (cfg_contrast),
        .cfg_volume       (cfg_volume),
        .o_adj_vol_evt    (adj_vol_evt),
        .cfg_menu_sel     (cfg_menu_sel),
        .cfg_item_val     (cfg_item_val),
        .cfg_scope        (cfg_scope),      // [M10c4]
        .cfg_set_saved    (cfg_set_saved), // ★ [M11a13]
        .i_set_bmp        (8'h07),          // ★ [M11a16] 本 tb 假定 RES1..RES3 三个
        .o_set_confirm    (set_confirm),   // ★ [M11a13]
        .cfg_sw_dir       (cfg_sw_dir),     // [M10f]
        .cfg_state_en     (cfg_state_en),   // [M11a10]
        .cfg_save_all     (cfg_save_all),   // [M11a19]
        // [M10c6] "用户改了哪一项"的脉冲（`param_perimg` 的事件源）
        .o_adj_dir_evt    (adj_dir_evt),
        .o_adj_br_evt     (adj_br_evt),
        .o_adj_ct_evt     (adj_ct_evt),
        .o_key_next_synth (key_next_synth),
        .o_gif_save_en    (gif_save_en_tb)
    );

    // ---------------- 事件计数 ----------------
    integer auto_next_cnt = 0;
    integer dir_evt_cnt = 0, br_evt_cnt = 0, ct_evt_cnt = 0;   // [M10c6]
    reg     synth_d;

    // [M10c6] 数三个脉冲（`ui_ctrl` 是它们的**唯一来源** ⇒ 必须在这里验它们发得对）
    always @(posedge clk) begin
        if (!rst) begin
            if (adj_dir_evt) dir_evt_cnt = dir_evt_cnt + 1;
            if (adj_br_evt)  br_evt_cnt  = br_evt_cnt  + 1;
            if (adj_ct_evt)  ct_evt_cnt  = ct_evt_cnt  + 1;
        end
    end

    always @(posedge clk) begin
        synth_d <= key_next_synth;
        // key_next_synth 是"低 = 按下"，这里数它下降沿（= 发了一次"下一张"）
        if (!rst && synth_d && !key_next_synth) auto_next_cnt = auto_next_cnt + 1;
    end

    // ---------------- 按帧等 ----------------
    task wait_frames;
        input integer n;
        integer i;
        begin
            for (i = 0; i < n; i = i + 1) repeat (TICK_PER) @(posedge clk);
        end
    endtask

    // ---------------- 按下 / 松开 ----------------
    task press;     input integer hold_cycles; begin
        @(negedge clk); key_cfg = 1'b0;
        repeat (hold_cycles) @(posedge clk);
    end endtask
    task release_key;   begin
        @(negedge clk); key_cfg = 1'b1;
        repeat (20) @(posedge clk);
    end endtask

    // ★ [M10f] **导航到指定菜单项**（不假定"当前停在第几项"）
    //   原来每一段都是"数着按几次"，菜单项数一变（3→4→5）整条链就错位 ——
    //   改成"按到目标项为止" ⇒ 以后再加项也不会错位 ✓
    task menu_to;
        input [3:0] want;      // ★ [M11a24] 全局项号最大 11
        integer g;
        begin
            g = 0;
            while ((cfg_menu_sel !== want) && (g < MENU_TOP + 2)) begin
                press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
                g = g + 1;
            end
            if (cfg_menu_sel !== want) begin
                errs = errs + 1;
                $display("  [ERR] menu_to(%0d) failed (stuck at %0d)", want, cfg_menu_sel);
            end
        end
    endtask

    task check_frames;
        input [19:0] exp;
        input [127:0] tag;          // 12 字符标签
        begin
            if (cfg_frames !== exp) begin
                errs = errs + 1;
                $display("  [ERR] %0s: cfg_cycle_frames=%0d (exp %0d)", tag, cfg_frames, exp);
            end else begin
                $display("        %0s: frames=%0d OK", tag, cfg_frames);
            end
        end
    endtask

    integer i, base_cnt;

    initial begin
        $display("---- tb_ui_ctrl ----");
        repeat (10) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (10) @(posedge clk);

        // ================= 1) 档位 → 帧数 =================
        $display("  [1] gear -> frames (ADC trim = 0x80 -> 1.0x)");
        sw_sel = 2'd0; repeat (4) @(posedge clk); check_frames(20'd120, "gear0");
        sw_sel = 2'd1; repeat (4) @(posedge clk); check_frames(20'd240, "gear1");
        sw_sel = 2'd2; repeat (4) @(posedge clk); check_frames(20'd480, "gear2");
        sw_sel = 2'd3; repeat (4) @(posedge clk); check_frames(20'd960, "gear3");

        // ================= 3) ★ [M11a24] SW3/SW4 已停用 =================
        //   转场 / 波形改由 KEY4 全局菜单控制；拨码不再影响它们。
        $display("  [3] SW3/SW4 disabled (moved into the KEY4 menu)");
        sw_disp = 1'b1; sw_sel = 2'd1;
        repeat (4) @(posedge clk);
        if (cfg_disp !== 1'b1 || cfg_osd !== 1'b1 || cfg_sel !== 2'd1) begin
            errs = errs + 1;
            $display("  [ERR] defaults: cfg_disp=%0d cfg_osd=%0d cfg_sel=%0d (exp 1/1/1)",
                     cfg_disp, cfg_osd, cfg_sel);
        end
        sw_disp = 1'b0;
        repeat (4) @(posedge clk);
        if (cfg_disp !== 1'b1 || cfg_osd !== 1'b1) begin errs = errs + 1;
            $display("  [ERR] SW3/SW4 still affect cfg_disp/cfg_osd -- they must be disabled"); end
        else $display("        SW3/SW4 ignored; TRANS/WAVE now live in the menu  OK");

        // ================= 4) 短按 vs 长按 =================
        $display("  [4] short press vs long press");
        sw_sel = 2'd0;

        // 4a 短按：给一个低电平脉冲，且**不进配置模式**
        base_cnt = auto_next_cnt;
        press(5);                       // 只按 5 拍（< 60 拍的长按阈值）
        release_key;
        if (o_cfg_mode !== 1'b0) begin
            errs = errs + 1; $display("  [ERR] short press wrongly entered cfg mode");
        end
        if (auto_next_cnt != base_cnt + 1) begin
            errs = errs + 1;
            $display("  [ERR] short press didn't emit one 'next' (cnt %0d -> %0d)",
                     base_cnt, auto_next_cnt);
        end else $display("        short press: 1 'next', cfg_mode stays 0  OK");

        // 4b 长按：翻转配置模式，且**松手不再给短按**
        base_cnt = auto_next_cnt;
        press(LONG_CYC + 40);           // 按够长按阈值
        if (o_cfg_mode !== 1'b1) begin
            errs = errs + 1; $display("  [ERR] long press didn't enter cfg mode");
        end
        release_key;                    // 松手
        if (o_cfg_mode !== 1'b1) begin
            errs = errs + 1; $display("  [ERR] cfg mode dropped on release");
        end
        if (auto_next_cnt != base_cnt) begin
            errs = errs + 1;
            $display("  [ERR] long press ALSO emitted a 'next' (cnt %0d -> %0d) -- short/long not exclusive",
                     base_cnt, auto_next_cnt);
        end else $display("        long press: cfg_mode=1, NO extra 'next'  OK");

        // 4c 再长按一次 → 退出配置模式
        press(LONG_CYC + 40); release_key;
        if (o_cfg_mode !== 1'b0) begin errs = errs + 1; $display("  [ERR] cfg mode didn't toggle back"); end

        // ================= 2) ADC 微调口径（force 内部量）=================
        $display("  [2] ADC trim scaling (forced internally; FPGA side is fixed 0x80)");
        press(LONG_CYC + 40); release_key;      // 先进配置模式，trim 才会跟着 adc_val
        force dut.adc_val = 8'h00;          // 0.5x
        repeat (4) @(posedge clk); check_frames(20'd60,  "trim00"); // 120*128>>8 = 60
        force dut.adc_val = 8'hFF;          // ~1.50x
        repeat (4) @(posedge clk); if (cfg_frames !== 20'd179) begin
            errs = errs + 1;
            $display("  [ERR] trimFF: frames=%0d (exp 179 = 120*383>>8)", cfg_frames);
        end else $display("        trimFF: frames=%0d OK", cfg_frames);
        release dut.adc_val;
        press(LONG_CYC + 40); release_key;      // 退出配置模式 ⇒ trim 回 0x80
        repeat (4) @(posedge clk); check_frames(20'd120, "back80");

        // ================= 5) 自动轮播 =================
        $display("  [5] auto carousel advances once per cfg_cycle_frames");
        sw_sel = 2'd0;                      // 120 帧
        key_auto = 1'b0; repeat (5) @(posedge clk); key_auto = 1'b1;
        repeat (20) @(posedge clk);
        if (o_auto_en !== 1'b1) begin errs = errs + 1; $display("  [ERR] KEY4 didn't turn auto on"); end
        base_cnt = auto_next_cnt;
        wait_frames(120 + 5);               // 等够一个周期
        if (auto_next_cnt != base_cnt + 1) begin
            errs = errs + 1;
            $display("  [ERR] auto: expected 1 advance after 120 frames, got %0d",
                     auto_next_cnt - base_cnt);
        end else $display("        auto: 1 advance after 120 frames  OK");

        // ================= 6) ★ 守卫：pending 时不许推进 ★ =================
        $display("  [6] guard: must NOT advance while i_disp_pending");
        pending  = 1'b1;
        base_cnt = auto_next_cnt;
        wait_frames(120 + 20);              // 远超过一个周期，但 pending 挂着
        if (auto_next_cnt != base_cnt) begin
            errs = errs + 1;
            $display("  [ERR] advanced %0d times while pending (exp 0) -- big images would be skipped",
                     auto_next_cnt - base_cnt);
        end else $display("        pending: 0 advances  OK");

        pending = 1'b0;                     // 显示追上 ⇒ 下一个帧节拍就放行（最多晚 1 帧）
        repeat (TICK_PER + 10) @(posedge clk);
        if (auto_next_cnt != base_cnt + 1) begin
            errs = errs + 1;
            $display("  [ERR] pending cleared but didn't release immediately (cnt %0d -> %0d)",
                     base_cnt, auto_next_cnt);
        end else $display("        pending cleared: released 1 advance  OK");

        // 关掉轮播
        key_auto = 1'b0; repeat (5) @(posedge clk); key_auto = 1'b1;
        repeat (20) @(posedge clk);
        if (o_auto_en !== 1'b0) begin errs = errs + 1; $display("  [ERR] KEY4 didn't turn auto off"); end

        // ================= 7) ★ 长按 KEY4 = 打开/关闭"全局菜单" =================
        //   [M11a10] 两套菜单之后，KEY4 长按**不再直接翻字幕** —— 它是全局菜单的入口。
        begin : c7_long_key4
            reg ae0, sub0;
            ae0 = o_auto_en; sub0 = cfg_subtitle_en;
            @(negedge clk); key_auto = 1'b0;
            repeat (LONG_CYC + 20) @(posedge clk);          // 长按
            @(negedge clk); key_auto = 1'b1;
            repeat (40) @(posedge clk);
            if (o_cfg_mode !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] KEY4 long press did NOT open the global menu"); end
            if (cfg_menu_sel !== 4'd4) begin errs = errs + 1;
                $display("  [ERR] global menu must start at SUB (item 4), got %0d", cfg_menu_sel); end
            if (o_auto_en !== ae0) begin errs = errs + 1;
                $display("  [ERR] KEY4 long press ALSO toggled autoplay"); end
            if (cfg_subtitle_en !== sub0) begin errs = errs + 1;
                $display("  [ERR] KEY4 long press toggled the subtitle directly -- it must be a MENU ITEM now"); end
            if (errs == 0) $display("        KEY4 long: opens the GLOBAL menu at SUB, nothing toggled  OK");
            // 再长按 KEY4 ⇒ 退出
            @(negedge clk); key_auto = 1'b0;
            repeat (LONG_CYC + 20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1;
            repeat (40) @(posedge clk);
            if (o_cfg_mode !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] second long KEY4 did NOT close the global menu"); end
            else $display("        KEY4 long again: global menu closed  OK");
        end

        // ============ 8) ★★ 两套菜单：独立（KEY2）与全局（KEY4） ============
        begin : c8_config_menu
            reg sd0, ae0, sub0, ts0, sc0, sr0, se0, sa0;
            reg signed [2:0] br0;
            reg [2:0] ct0;
            reg knext_low_seen;
            integer be0, ce0, de0;

            $display("  [8] two menus: per-image (KEY2) + global (KEY4)");

            // ---- (a) 长按 KEY2 ⇒ 独立菜单，第 0 项 = 方向 ----
            press(LONG_CYC + 40); release_key;
            repeat (20) @(posedge clk);
            if (o_cfg_mode !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] failed to open the per-image menu"); end
            if (cfg_menu_sel !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] per-image menu must start at DIR (0), got %0d", cfg_menu_sel); end

            // ---- (b) KEY2 短按在本菜单内转圈 0 -> 1 -> 2 -> 3(VOLUME) -> 0 ----
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd1) begin errs = errs + 1;
                $display("  [ERR] per-image menu: expected item 1, got %0d", cfg_menu_sel); end
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd2) begin errs = errs + 1;
                $display("  [ERR] per-image menu: expected item 2, got %0d", cfg_menu_sel); end
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd3) begin errs = errs + 1;
                $display("  [ERR] per-image menu: expected item 3 (VOLUME), got %0d", cfg_menu_sel); end
            // ★★ [M11a22] VOLUME：KEY4 短按改档（默认 7 ⇒ 绕回 0），并发一拍音量事件
            begin : c8_vol
                reg [2:0] v0;
                integer ve0;
                v0 = cfg_volume; ve0 = vol_evt_cnt;
                if (cfg_item_val !== v0) begin errs = errs + 1;
                    $display("  [ERR] VOLUME item value=%0d != cfg_volume=%0d", cfg_item_val, cfg_volume); end
                @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
                @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
                if (cfg_volume !== ((v0 == 3'd3) ? 3'd0 : (v0 + 3'd1))) begin errs = errs + 1;
                    $display("  [ERR] VOLUME: %0d -> %0d (expected the next step)", v0, cfg_volume); end
                if (vol_evt_cnt !== ve0 + 1) begin errs = errs + 1;
                    $display("  [ERR] VOLUME: event pulses=%0d (exp 1)", vol_evt_cnt - ve0); end
                else $display("        item3 (volume): steps and emits one event  OK");
            end
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] per-image menu: must wrap 3 -> 0, got %0d", cfg_menu_sel); end
            else $display("        per-image menu wraps 0 -> 1 -> 2 -> 3 -> 0  OK");

            // ---- (c) 第 0 项方向：KEY4 短按翻方向、轮播不动、只发 dir 脉冲 ----
            sd0 = cfg_scroll_dir; ae0 = o_auto_en;
            be0 = br_evt_cnt; ce0 = ct_evt_cnt; de0 = dir_evt_cnt;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_scroll_dir === sd0) begin errs = errs + 1;
                $display("  [ERR] item0: KEY4 short did NOT toggle the scroll direction"); end
            if (o_auto_en !== ae0) begin errs = errs + 1;
                $display("  [ERR] item0: KEY4 short ALSO toggled autoplay"); end
            if ((de0 + 1 !== dir_evt_cnt) || (be0 !== br_evt_cnt) || (ce0 !== ct_evt_cnt)) begin errs = errs + 1;
                $display("  [ERR] item0: wrong parameter pulses"); end

            // ---- (d) 第 1 项亮度：+1、只发 br 脉冲 ----
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            br0 = cfg_bright; ct0 = cfg_contrast;
            be0 = br_evt_cnt; ce0 = ct_evt_cnt; de0 = dir_evt_cnt;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_bright !== ((br0 == 3'sd2) ? -3'sd2 : (br0 + 3'sd1))) begin errs = errs + 1;
                $display("  [ERR] item1: brightness %0d -> %0d", br0, cfg_bright); end
            if (cfg_contrast !== ct0) begin errs = errs + 1;
                $display("  [ERR] item1: brightness change moved the contrast"); end
            if ((be0 + 1 !== br_evt_cnt) || (ce0 !== ct_evt_cnt) || (de0 !== dir_evt_cnt)) begin errs = errs + 1;
                $display("  [ERR] item1: wrong parameter pulses"); end
            else $display("        item1 (brightness): +1, only the brightness pulse  OK");

            // ---- (e) 第 2 项对比度：+1、只发 ct 脉冲 ----
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            br0 = cfg_bright; ct0 = cfg_contrast;
            be0 = br_evt_cnt; ce0 = ct_evt_cnt; de0 = dir_evt_cnt;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_contrast !== ((ct0 == 3'd4) ? 3'd0 : (ct0 + 3'd1))) begin errs = errs + 1;
                $display("  [ERR] item2: contrast %0d -> %0d", ct0, cfg_contrast); end
            if (cfg_bright !== br0) begin errs = errs + 1;
                $display("  [ERR] item2: contrast change moved the brightness"); end
            if ((ce0 + 1 !== ct_evt_cnt) || (be0 !== br_evt_cnt) || (de0 !== dir_evt_cnt)) begin errs = errs + 1;
                $display("  [ERR] item2: wrong parameter pulses"); end
            else $display("        item2 (contrast): +1, only the contrast pulse  OK");

            // ---- (f) 长按 KEY4 ⇒ 切到全局菜单，落在 SUB(3) ----
            @(negedge clk); key_auto = 1'b0; repeat (LONG_CYC + 20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (40) @(posedge clk);
            if (o_cfg_mode !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] long KEY4 left the menu instead of switching"); end
            if (cfg_menu_sel !== 4'd4) begin errs = errs + 1;
                $display("  [ERR] switching to the global menu must land on SUB (4), got %0d", cfg_menu_sel); end
            else $display("        long KEY4 inside per-image menu -> GLOBAL menu at SUB  OK");

            // ---- (g) SUB：KEY4 短按翻字幕、不发参数脉冲 ----
            sub0 = cfg_subtitle_en;
            sd0 = cfg_scroll_dir; br0 = cfg_bright; ct0 = cfg_contrast;
            be0 = br_evt_cnt; ce0 = ct_evt_cnt; de0 = dir_evt_cnt;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_subtitle_en === sub0) begin errs = errs + 1;
                $display("  [ERR] SUB: KEY4 short did NOT toggle the subtitle"); end
            if ((cfg_scroll_dir !== sd0) || (cfg_bright !== br0) || (cfg_contrast !== ct0)) begin errs = errs + 1;
                $display("  [ERR] SUB: toggling the subtitle also moved a per-image parameter"); end
            if ((be0 !== br_evt_cnt) || (ce0 !== ct_evt_cnt) || (de0 !== dir_evt_cnt)) begin errs = errs + 1;
                $display("  [ERR] SUB: emitted per-image parameter pulses -- must NOT"); end
            else $display("        item4 (subtitle): toggled, no per-image pulse  OK");

            // ---- (h) ★ [M11a39] 全局菜单只剩 4 项：SUB(4) TIME(5) WAVE(6) SAVE ALL(7) ----
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd5) begin errs = errs + 1;
                $display("  [ERR] global menu: expected TIME(5), got %0d", cfg_menu_sel); end
            ts0 = cfg_ts_en;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_ts_en === ts0) begin errs = errs + 1;
                $display("  [ERR] TIME: KEY4 short did NOT toggle the timestamp"); end
            else $display("        item5 (timestamp): toggled  OK");

            // ★★★ [M11a43] 全局菜单恢复成 8 项：
            //   SUB(4) TIME(5) SCOPE(6) ORDER(7) TRANS(8) WAVE(9) SAVE(10) SAVE ALL(11)
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd6) begin errs = errs + 1;
                $display("  [ERR] global menu: expected SCOPE(6), got %0d", cfg_menu_sel); end
            sc0 = cfg_scope;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_scope === sc0) begin errs = errs + 1;
                $display("  [ERR] SCOPE: KEY4 short did NOT toggle cfg_scope"); end
            else $display("        item6 (scope): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 3'd7) begin errs = errs + 1;
                $display("  [ERR] global menu: expected ORDER(7), got %0d", cfg_menu_sel); end
            sr0 = cfg_sw_dir;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_sw_dir === sr0) begin errs = errs + 1;
                $display("  [ERR] ORDER: KEY4 short did NOT toggle cfg_sw_dir"); end
            else $display("        item7 (order): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd8) begin errs = errs + 1;
                $display("  [ERR] global menu: expected TRANS(8), got %0d", cfg_menu_sel); end
            sd0 = cfg_disp;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_disp === sd0) begin errs = errs + 1;
                $display("  [ERR] TRANS: KEY4 short did NOT toggle cfg_disp_mode"); end
            else $display("        item8 (TRANS): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd9) begin errs = errs + 1;
                $display("  [ERR] global menu: expected WAVE(9), got %0d", cfg_menu_sel); end
            sr0 = cfg_osd;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_osd === sr0) begin errs = errs + 1;
                $display("  [ERR] WAVE: KEY4 short did NOT toggle cfg_osd_en"); end
            else $display("        item9 (WAVE): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd10) begin errs = errs + 1;
                $display("  [ERR] global menu: expected SAVE(10), got %0d", cfg_menu_sel); end
            se0 = cfg_state_en;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_state_en === se0) begin errs = errs + 1;
                $display("  [ERR] SAVE: KEY4 short did NOT toggle cfg_state_en"); end
            else $display("        item10 (save): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd11) begin errs = errs + 1;
                $display("  [ERR] global menu: expected SAVE ALL(11), got %0d", cfg_menu_sel); end
            sa0 = cfg_save_all;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_save_all === sa0) begin errs = errs + 1;
                $display("  [ERR] SAVE ALL: KEY4 short did NOT toggle cfg_save_all"); end
            else $display("        item11 (save all): toggled  OK");

            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd4) begin errs = errs + 1;
                $display("  [ERR] global menu must wrap 11 -> 4, got %0d", cfg_menu_sel); end
            else $display("        global menu wraps 4 -> ... -> 11 -> 4  OK");
            // ---- ★★ [M11a21] KEY3 短按 = 反切 ----
            @(negedge clk); key3_short = 1'b1; @(negedge clk); key3_short = 1'b0;
            repeat (30) @(posedge clk);
            if (cfg_menu_sel !== 4'd11) begin errs = errs + 1;
                $display("  [ERR] KEY3 short: expected wrap to SAVE ALL(11), got %0d", cfg_menu_sel); end
            @(negedge clk); key3_short = 1'b1; @(negedge clk); key3_short = 1'b0;
            repeat (30) @(posedge clk);
            if (cfg_menu_sel !== 4'd10) begin errs = errs + 1;
                $display("  [ERR] KEY3 short: expected SAVE(10), got %0d", cfg_menu_sel); end
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd11) begin errs = errs + 1;
                $display("  [ERR] KEY2 after reverse: expected SAVE ALL(11), got %0d", cfg_menu_sel); end
            else $display("        KEY3 short = reverse (4 -> 11 -> 10), then KEY2 forward -> 11  OK");

            // ---- (i) 长按 KEY2 ⇒ 切回独立菜单（落在 0）----
            press(LONG_CYC + 40); release_key;
            repeat (20) @(posedge clk);
            if (o_cfg_mode !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] long KEY2 closed the menu instead of switching"); end
            if (cfg_menu_sel !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] switching back to the per-image menu must land on 0, got %0d", cfg_menu_sel); end
            else $display("        long KEY2 inside global menu -> per-image menu at DIR  OK");

            // ---- (j) 长按 KEY2 再退出；重新进入仍是第 0 项 ----
            press(LONG_CYC + 40); release_key;
            repeat (20) @(posedge clk);
            if (o_cfg_mode !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] long KEY2 did not close the per-image menu"); end
            press(LONG_CYC + 40); release_key;
            repeat (20) @(posedge clk);
            if (o_cfg_mode !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] failed to re-open the per-image menu"); end
            if (cfg_menu_sel !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] re-entering must land on item 0, got %0d", cfg_menu_sel); end
            else $display("        re-enter: menu back on item 0  OK");

            // ---- (l) 退出后 KEY2 短按恢复"下一张" ----
            press(LONG_CYC + 40); release_key;
            repeat (20) @(posedge clk);
            if (o_cfg_mode !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] failed to exit the menu"); end
            repeat (PULSE_CYC + 100) @(posedge clk);
            knext_low_seen = 1'b0;
            press(20); @(negedge clk); key_cfg = 1'b1;
            repeat (PULSE_CYC + 60) begin
                @(posedge clk);
                if (key_next_synth === 1'b0) knext_low_seen = 1'b1;
            end
            if (!knext_low_seen) begin errs = errs + 1;
                $display("  [ERR] after exiting, KEY2 short no longer emits next-image"); end
            else $display("        back to normal: KEY2 short = next-image  OK");
        end

        // ============ 9) ★★ [M11a13/16] 文件夹选择菜单 ============
        //   位图固定 RES1/RES2 ⇒ 循环只能在 0/1 之间；KEY2 短按不许再切图。
        begin : c9_folder
            integer c0;
            reg knext_low_seen;
            // ---- (a) 长按 KEY3 ⇒ 进入；项号 = 8 ----
            @(negedge clk); key3_long = 1'b1; @(posedge clk);
            @(negedge clk); key3_long = 1'b0; repeat (30) @(posedge clk);
            if (cfg_menu_sel !== 4'd12) begin errs = errs + 1;
                $display("  [ERR] long KEY3 did not open the folder menu (item=%0d)", cfg_menu_sel); end
            else $display("        long KEY3: folder menu open (item 12)  OK");
            if (cfg_item_val !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] folder menu should start at FOLDER 1, got val=%0d", cfg_item_val); end

            // ---- (b) KEY2 短按 ⇒ 只到 1（RES2）、**且不许发"下一张"** ----
            c0 = cfg_set_saved;
            knext_low_seen = 1'b0;
            press(20); @(negedge clk); key_cfg = 1'b1;
            repeat (PULSE_CYC + 80) begin
                @(posedge clk);
                if (key_next_synth === 1'b0) knext_low_seen = 1'b1;
            end
            if (cfg_item_val !== 3'd1) begin errs = errs + 1;
                $display("  [ERR] KEY2 in folder menu: value=%0d (exp 1)", cfg_item_val); end
            if (cfg_set_saved !== c0) begin errs = errs + 1;
                $display("  [ERR] browsing folders must NOT change the confirmed set"); end
            if (knext_low_seen) begin errs = errs + 1;
                $display("  [ERR] KEY2 short in folder menu ALSO emitted next-image -- must be blocked"); end
            else $display("        KEY2: browse only, no next-image  OK");
            // ---- (b2) ★★ [M11a21] KEY3 短按 = **反切文件夹** ----
            //   当前 FOLDER 2（值 1）；反切 -> 1（值 0）；再反切 -> 从 0 回绕到最后一个存在的 2
            @(negedge clk); key3_short = 1'b1; @(negedge clk); key3_short = 1'b0;
            repeat (30) @(posedge clk);
            if (cfg_item_val !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] KEY3 short in folder menu: expected prev (0), got %0d", cfg_item_val); end
            @(negedge clk); key3_short = 1'b1; @(negedge clk); key3_short = 1'b0;
            repeat (30) @(posedge clk);
            if (cfg_item_val !== 3'd2) begin errs = errs + 1;
                $display("  [ERR] KEY3 short: expected wrap to last existing (2), got %0d", cfg_item_val); end
            // 回到 1，后面的用例仍按原来的 1 -> 2 -> 0 走
            @(negedge clk); key3_short = 1'b1; @(negedge clk); key3_short = 1'b0;
            repeat (30) @(posedge clk);
            if (cfg_item_val !== 3'd1) begin errs = errs + 1;
                $display("  [ERR] KEY3 short: expected back to 1, got %0d", cfg_item_val); end
            else $display("        KEY3 short in folder menu: 1 -> 0 -> 2 (wrap) -> 1  OK");

            // ---- (c) 有三个文件夹 ⇒ 1 -> 2 -> 0（循环范围 = 实际数量）----
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (60) @(posedge clk);
            if (cfg_item_val !== 3'd2) begin errs = errs + 1;
                $display("  [ERR] with 3 folders, cycle must go 1 -> 2 (got %0d)", cfg_item_val); end
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (60) @(posedge clk);
            if (cfg_item_val !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] with 3 folders, cycle must wrap 2 -> 0 (got %0d)", cfg_item_val); end
            else $display("        cycle follows the real folder count (0 -> 1 -> 2 -> 0)  OK");

            // ---- (d) 长按 KEY3 退出 = 取消：确认值不变、无确认脉冲 ----
            c0 = set_conf_cnt;
            @(negedge clk); key3_long = 1'b1; @(posedge clk);
            @(negedge clk); key3_long = 1'b0; repeat (30) @(posedge clk);
            if (cfg_menu_sel === 4'd12) begin errs = errs + 1;
                $display("  [ERR] long KEY3 did not close the folder menu"); end
            if (cfg_set_saved !== 3'd0) begin errs = errs + 1;
                $display("  [ERR] cancel changed the confirmed set (%0d)", cfg_set_saved); end
            if (set_conf_cnt !== c0) begin errs = errs + 1;
                $display("  [ERR] cancel emitted a confirm pulse"); end
            else $display("        long KEY3 again: cancel, no confirm, set unchanged  OK");

            // ---- (e) 再进、选到 2、KEY4 确认 ----
            @(negedge clk); key3_long = 1'b1; @(posedge clk);
            @(negedge clk); key3_long = 1'b0; repeat (30) @(posedge clk);
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);   // -> 1
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);   // -> 2
            c0 = set_conf_cnt;
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_set_saved !== 3'd2) begin errs = errs + 1;
                $display("  [ERR] KEY4 confirm: saved=%0d (exp 2)", cfg_set_saved); end
            if (cfg_menu_sel === 4'd12) begin errs = errs + 1;
                $display("  [ERR] KEY4 confirm did not exit the folder menu"); end
            if (set_conf_cnt !== c0 + 1) begin errs = errs + 1;
                $display("  [ERR] KEY4 confirm: %0d pulses (exp 1)", set_conf_cnt - c0); end
            else $display("        KEY4 confirm: set=2, menu exits, one confirm pulse  OK");

            // ---- (f) 再次进入 ⇒ 从已确认值开始；退出 ----
            @(negedge clk); key3_long = 1'b1; @(posedge clk);
            @(negedge clk); key3_long = 1'b0; repeat (30) @(posedge clk);
            if (cfg_item_val !== 3'd2) begin errs = errs + 1;
                $display("  [ERR] re-enter folder menu: value=%0d (exp 2)", cfg_item_val); end
            else $display("        re-enter: starts from the confirmed set  OK");
            @(negedge clk); key3_long = 1'b1; @(posedge clk);
            @(negedge clk); key3_long = 1'b0; repeat (30) @(posedge clk);
        end

        // ================= [M11a17] 新文件夹第一次用：i_sw_defaults =================
        //  语义：**一切回默认，但文件夹号保留目标**。
        //  为什么要它：切到一个没有存档的文件夹时，若 ui_ctrl 保持上一个文件夹的值，
        //  顶层 step-3 写回的活动记录就会把**旧文件夹的参数**记成新文件夹的。
        $display("  [M11a17] first use of a folder -> defaults, but keep the target set");
        begin : t17
            reg signed [2:0] b0; reg [2:0] c0v; reg d0;
            // 先把编辑寄存器弄成非默认（模拟"上一个文件夹留下的值"）
            seed_br = -3'sd2; seed_ct = 3'd4; seed_dir = 1'b1;
            @(negedge clk); seed_en = 1'b1; @(negedge clk); seed_en = 1'b0;
            repeat (4) @(posedge clk);
            b0 = cfg_bright; c0v = cfg_contrast; d0 = cfg_scroll_dir;
            if ((b0 !== -3'sd2) || (c0v !== 3'd4) || (d0 !== 1'b1)) begin
                errs = errs + 1;
                $display("  [ERR] seed did not take (br=%0d ct=%0d dir=%0d)", b0, c0v, d0);
            end
            // 现在给"新文件夹 5 没有存档"的电平
            rest_set = 3'd5; sw_defaults = 1'b1;
            repeat (6) @(posedge clk);
            if (cfg_bright !== 3'sd0)     begin errs=errs+1; $display("  [ERR] sw_defaults: bright=%0d", cfg_bright); end
            if (cfg_contrast !== 3'd1)    begin errs=errs+1; $display("  [ERR] sw_defaults: contrast=%0d", cfg_contrast); end
            if (cfg_scroll_dir !== 1'b0)  begin errs=errs+1; $display("  [ERR] sw_defaults: scroll_dir=%0d", cfg_scroll_dir); end
            if (cfg_subtitle_en !== 1'b1) begin errs=errs+1; $display("  [ERR] sw_defaults: sub=%0d", cfg_subtitle_en); end
            if (cfg_ts_en !== 1'b1)       begin errs=errs+1; $display("  [ERR] sw_defaults: ts=%0d", cfg_ts_en); end
            if (cfg_scope !== 1'b0)       begin errs=errs+1; $display("  [ERR] sw_defaults: scope=%0d", cfg_scope); end
            if (cfg_sw_dir !== 1'b0)      begin errs=errs+1; $display("  [ERR] sw_defaults: sw_dir=%0d", cfg_sw_dir); end
            if (cfg_state_en !== 1'b1)    begin errs=errs+1; $display("  [ERR] sw_defaults: save=%0d", cfg_state_en); end
            // ★ 文件夹号必须保留目标 —— 否则记录头/payload 会打架
            if (cfg_set_saved !== 3'd5)   begin errs=errs+1; $display("  [ERR] sw_defaults: set=%0d (exp 5)", cfg_set_saved); end
            if (errs == 0) $display("        defaults restored, target set kept  OK");
            sw_defaults = 1'b0;
            repeat (4) @(posedge clk);
        end

        // ============ [M11a46] 动图菜单第 4 项 = "保存" 开关 ============
        begin : c_logo_save
            logo_mode_tb = 1'b1;
            // 长按 KEY4 ⇒ 打开/切到全局菜单（落在 SUB=4）
            @(negedge clk); key_auto = 1'b0; repeat (LONG_CYC + 20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd4) begin errs = errs + 1;
                $display("  [ERR] logo global menu must start at SUB(4), got %0d", cfg_menu_sel); end
            // KEY2 短按 3 次 ⇒ 10（保存）
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            press(20); @(negedge clk); key_cfg = 1'b1; repeat (40) @(posedge clk);
            if (cfg_menu_sel !== 4'd10) begin errs = errs + 1;
                $display("  [ERR] logo global menu: expected SAVE(10), got %0d", cfg_menu_sel); end
            // 默认开
            if (cfg_item_val !== 3'd1 || gif_save_en_tb !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] GIF SAVE default must be 开 (val=%0d en=%b)", cfg_item_val, gif_save_en_tb); end
            // 按一下 ⇒ 关
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_item_val !== 3'd0 || gif_save_en_tb !== 1'b0) begin errs = errs + 1;
                $display("  [ERR] GIF SAVE did not toggle to 关 (val=%0d en=%b)", cfg_item_val, gif_save_en_tb); end
            // 再按一下 ⇒ 开
            @(negedge clk); key_auto = 1'b0; repeat (20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (60) @(posedge clk);
            if (cfg_item_val !== 3'd1 || gif_save_en_tb !== 1'b1) begin errs = errs + 1;
                $display("  [ERR] GIF SAVE did not toggle back to 开 (val=%0d en=%b)", cfg_item_val, gif_save_en_tb); end
            else $display("        logo item10 = SAVE switch: 开 -> 关 -> 开  OK");
            // 回 RES 模式：同一 menu_sel=3 ⇒ 全局项号回到 4+3 = ORDER(7)
            logo_mode_tb = 1'b0; repeat (4) @(posedge clk);
            if (cfg_menu_sel !== 3'd7) begin errs = errs + 1;
                $display("  [ERR] RES menu after logo item10 should land on ORDER(7), got %0d", cfg_menu_sel); end
            // 退出菜单
            @(negedge clk); key_auto = 1'b0; repeat (LONG_CYC + 20) @(posedge clk);
            @(negedge clk); key_auto = 1'b1; repeat (40) @(posedge clk);
        end

        // ================= 汇总 =================
        $display("");
        if (errs == 0) $display("tb_ui_ctrl : PASS");
        else           $display("tb_ui_ctrl : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    // 超时保护
    initial begin
        #200_000_000;
        $display("tb_ui_ctrl : FAIL (timeout)");
        $finish;
    end

endmodule
