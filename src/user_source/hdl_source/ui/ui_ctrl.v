`include "../user_source/hdl_source/params/display_params.vh"

module ui_ctrl #(
    parameter integer CLK_FREQ_HZ = 50_000_000,
    parameter integer DEBOUNCE_MS = 20,
    parameter integer LONG_MS     = 1000
)(
    input  wire                 clk,
    input  wire                 rst,

    input  wire [1:0]           i_sw_sel,
    input  wire                 i_sw_disp,
    input  wire                 i_key_cfg,
    input  wire                 i_key_auto,
    input  wire                 i_key3_long,
    input  wire                 i_key3_short,
    input  wire                 i_disp_pending,
    input  wire                 i_logo_mode,
    input  wire                 i_gif_load,
    input  wire signed [2:0]    i_gif_br,
    input  wire [2:0]           i_gif_ct,
    input  wire                 i_gif_dir,
    input  wire [2:0]           i_gif_vol,
    input  wire                 i_gif_sub,
    input  wire                 i_gif_ts,
    input  wire                 i_gif_wave,
    input  wire                 i_gif_save_init,
    input  wire                 i_gif_save_load,

    input  wire                 i_seed_en,
    input  wire signed [2:0]    i_seed_br,
    input  wire [2:0]           i_seed_ct,
    input  wire                 i_seed_dir,
    input  wire [2:0]           i_seed_vol,

    output wire [19:0]          cfg_cycle_frames,
    output wire                 cfg_disp_mode,
    output wire                 cfg_osd_en,
    output wire                 cfg_av_link,
    output wire                 cfg_subtitle_en,
    output wire                 cfg_layer_order,
    output wire                 cfg_scroll_dir,
    output wire                 cfg_scope,
    output wire                 o_adj_dir_evt,
    output wire                 o_adj_br_evt,
    output wire                 o_adj_ct_evt,
    output wire                 o_adj_vol_evt,
    output wire                 cfg_ts_en,
    output wire signed [2:0]    cfg_bright,
    output wire [2:0]           cfg_contrast,
    output wire [2:0]           cfg_volume,
    input  wire                 i_rest_en,
    input  wire                 i_rest_enable,
    input  wire                 i_rest_save_all,
    input  wire                 i_rest_swrev,
    input  wire                 i_rest_scope,
    input  wire                 i_rest_sub,
    input  wire                 i_rest_ts,
    input  wire [2:0]           i_rest_set,
    input  wire                 i_rest_trans,
    input  wire                 i_rest_wave,
    input  wire                 i_sw_defaults,
    input  wire [7:0]           i_set_bmp,
    input  wire                 i_rest_save_en,
    output wire                 cfg_state_en,
    output wire                 cfg_save_all,
    output wire [3:0]           cfg_menu_sel,
    output wire [2:0]           cfg_set_saved,
    output wire                 o_set_confirm,
    output wire                 o_menu_visible,
    output wire                 o_imgline_visible,
    output wire                 cfg_sw_dir,
    output wire [2:0]           cfg_item_val,

    output wire [1:0]           cfg_cycle_sel,
    output wire [7:0]           cfg_cycle_trim,
    output wire                 o_next_short,
    output wire                 o_cfg_mode,
    output wire                 o_auto_en,
    output wire                 o_key_next_synth,
    output wire                 o_gif_save_en,
    output wire                 o_gif_save_toggle
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [1:0] sw_sel_s0, sw_sel_s1;
reg       trans_en_r, wave_en_r;
reg       gif_save_r;
reg gif_save_en;
reg gif_save_tgl_r;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        sw_sel_s0  <= 2'd0;   sw_sel_s1  <= 2'd0;
    end else begin
        sw_sel_s0  <= i_sw_sel;    sw_sel_s1  <= sw_sel_s0;
    end
end

assign cfg_cycle_sel = sw_sel_s1;
assign cfg_disp_mode = trans_en_r;
assign cfg_osd_en    = wave_en_r;
assign cfg_av_link   = 1'b1;
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer TICK_CYCLES = (CLK_FREQ_HZ / 1000 < 1) ? 1 : (CLK_FREQ_HZ / 1000);
reg [15:0] ms_cnt;
reg        ms_tick;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        ms_cnt  <= 16'd0;
        ms_tick <= 1'b0;
    end else if (ms_cnt >= (TICK_CYCLES - 1)) begin
        ms_cnt  <= 16'd0;
        ms_tick <= 1'b1;
    end else begin
        ms_cnt  <= ms_cnt + 16'd1;
        ms_tick <= 1'b0;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire key_short, key_long;

key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (DEBOUNCE_MS),
    .LONG_MS     (LONG_MS),
    .INST_ID     (5),
    .USE_MS_TICK (1)
) u_key_cfg (
    .clk         (clk),
    .rst         (rst),
    .i_ms_tick   (ms_tick),
    .button_in   (i_key_cfg),
    .press_pulse (),
    .short_pulse (key_short),
    .long_pulse  (key_long)
);

reg cfg_mode_r;
reg menu_grp;
reg              folder_mode_r;
reg [2:0]        set_sel_r;
reg [2:0]        set_saved_r;
reg              set_confirm_r;
wire key_auto_long;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        cfg_mode_r <= 1'b0;
        menu_grp   <= 1'b0;
    end else if (key_long && !folder_mode_r) begin
        if (!cfg_mode_r)    begin cfg_mode_r <= 1'b1; menu_grp <= 1'b0; end
        else if (!menu_grp) cfg_mode_r <= 1'b0;
        else                menu_grp   <= 1'b0;
    end else if (key_auto_long && !folder_mode_r) begin
        if (!cfg_mode_r)    begin cfg_mode_r <= 1'b1; menu_grp <= 1'b1; end
        else if (menu_grp)  cfg_mode_r <= 1'b0;
        else                menu_grp   <= 1'b1;
    end
end

assign o_cfg_mode = cfg_mode_r;

assign o_next_short = key_short & ~cfg_mode_r & ~folder_mode_r;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [7:0] adc_val = 8'h80;
assign cfg_cycle_trim = cfg_mode_r ? adc_val : 8'h80;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [19:0] base_frames;
always @* begin
    case (cfg_cycle_sel)
        2'd0:    base_frames = `V2_CYCLE_SEC0 * 60;
        2'd1:    base_frames = `V2_CYCLE_SEC1 * 60;
        2'd2:    base_frames = `V2_CYCLE_SEC2 * 60;
        default: base_frames = `V2_CYCLE_SEC3 * 60;
    endcase
end

// factor = (128 + trim) / 256 → frames = base × (128 + trim) >> 8
wire [19:0] frames_raw = (base_frames * ({12'd0, cfg_cycle_trim} + 20'd128)) >> 8;

wire [19:0] frames_clamped =
        (frames_raw < `V2_CYCLE_FRAMES_MIN) ? `V2_CYCLE_FRAMES_MIN :
        (frames_raw > `V2_CYCLE_FRAMES_MAX) ? `V2_CYCLE_FRAMES_MAX : frames_raw;

assign cfg_cycle_frames = frames_clamped;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer TICKS_PER_FRAME = (CLK_FREQ_HZ / 60 < 1) ? 1 : (CLK_FREQ_HZ / 60);
localparam integer PULSE_CYCLES    = (CLK_FREQ_HZ / 1000) * 40;   // 40ms

wire key_auto_short;
key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (DEBOUNCE_MS),
    .LONG_MS     (LONG_MS),
    .INST_ID     (6),
    .USE_MS_TICK (1)
) u_key_auto (
    .clk         (clk),
    .rst         (rst),
    .i_ms_tick   (ms_tick),
    .button_in   (i_key_auto),
    .press_pulse (),
    .short_pulse (key_auto_short),
    .long_pulse  (key_auto_long)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// 0 DIR / 1 BRIGHT / 2 CONTRAST / 3 SUB / 4 TIME / 5 SCOPE / 6 ORDER / 7 SAVE
wire [7:0] set_bmp_eff = (i_set_bmp == 8'd0) ? 8'b0000_0001 : i_set_bmp;
function [2:0] first_exist;
    input [7:0] bm;
    integer k;
    begin
        first_exist = 3'd0;
        for (k = 7; k >= 0; k = k - 1)
            if (bm[k]) first_exist = k[2:0];
    end
endfunction
function [2:0] prev_exist;
    input [2:0] cur;
    input [7:0] bm;
    integer k;
    reg [2:0] t;
    reg hit;
    begin
        prev_exist = cur;
        hit = 1'b0;
        t   = cur;
        for (k = 0; k < 8; k = k + 1) begin
            t = t - 3'd1;
            if (!hit && bm[t]) begin prev_exist = t; hit = 1'b1; end
        end
    end
endfunction
function [2:0] next_exist;
    input [2:0] cur;
    input [7:0] bm;
    integer k;
    reg [2:0] t;
    reg hit;
    begin
        next_exist = cur;
        hit = 1'b0;
        t   = cur;
        for (k = 0; k < 8; k = k + 1) begin
            t = t + 3'd1;
            if (!hit && bm[t]) begin next_exist = t; hit = 1'b1; end
        end
    end
endfunction

// TRANS(8) / WAVE(9) / SAVE(10) / SAVE ALL(11)
localparam [3:0] MENU_A_N = 4'd4,
                 MENU_B_N = 4'd8;
localparam [3:0] MENU_B_LOGO_N = 4'd4;
reg [2:0]        menu_sel;
wire [3:0]       menu_n   = menu_grp ? (i_logo_mode ? MENU_B_LOGO_N : MENU_B_N) : MENU_A_N;

reg [3:0] item_eff;
always @(*) begin
    if (!menu_grp) item_eff = {1'b0, menu_sel};
    else if (!i_logo_mode) item_eff = {1'b0, menu_sel} + 4'd4;   // 4..11
    else case (menu_sel)
        3'd0:    item_eff = 4'd4;    // SUB
        3'd1:    item_eff = 4'd5;    // TIME
        3'd2:    item_eff = 4'd9;    // WAVE
        default: item_eff = 4'd10;
    endcase
end
reg [2:0]        contrast_r;
reg signed [2:0] bright_r;
reg [2:0]        vol_r;

reg subtitle_en_r, ts_en_r, scroll_dir_r;
reg scope_r;
reg sw_rev_r;
reg state_en_r;
reg save_all_r;
reg dir_evt_r, br_evt_r, ct_evt_r;
reg vol_evt_r;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        subtitle_en_r <= 1'b1;
        ts_en_r       <= 1'b1;
        scroll_dir_r  <= 1'b0;
        scope_r       <= 1'b0;
        sw_rev_r      <= 1'b0;
        state_en_r    <= 1'b1;
        save_all_r    <= 1'b1;
        dir_evt_r     <= 1'b0;
        br_evt_r      <= 1'b0;
        ct_evt_r      <= 1'b0;
        vol_r         <= `V2_VOL_DFLT;
        trans_en_r    <= 1'b1;
        wave_en_r     <= 1'b1;
        vol_evt_r     <= 1'b0;
        menu_sel      <= 3'd0;
        folder_mode_r <= 1'b0;
        set_sel_r     <= 3'd0;
        set_saved_r   <= 3'd0;
        set_confirm_r <= 1'b0;
        contrast_r    <= `V2_ADJ_CT_DFLT;
        bright_r      <= `V2_ADJ_BR_DFLT;
        gif_save_r    <= 1'b0;
        gif_save_en   <= 1'b1;
        gif_save_tgl_r<= 1'b0;
    end else begin
        dir_evt_r <= 1'b0;
        br_evt_r  <= 1'b0;
        ct_evt_r  <= 1'b0;
        vol_evt_r <= 1'b0;
        gif_save_r <= 1'b0;
        gif_save_tgl_r <= 1'b0;
        if (i_gif_save_load) gif_save_en <= i_gif_save_init;

        if (i_key3_long) begin
            set_confirm_r <= 1'b0;
            if (folder_mode_r) begin
                folder_mode_r <= 1'b0;
                set_sel_r     <= set_saved_r;
            end else if (!cfg_mode_r) begin
                folder_mode_r <= 1'b1;
                set_sel_r     <= set_bmp_eff[set_saved_r]
                                 ? set_saved_r : first_exist(set_bmp_eff);
            end
        end else if (folder_mode_r) begin
            if (key_short) begin
                set_confirm_r <= 1'b0;
                set_sel_r <= next_exist(set_sel_r, set_bmp_eff);
            end else if (i_key3_short) begin
                set_confirm_r <= 1'b0;
                set_sel_r <= prev_exist(set_sel_r, set_bmp_eff);
            end else if (key_auto_short) begin
                set_confirm_r <= 1'b1;
                set_saved_r   <= set_sel_r;
                folder_mode_r <= 1'b0;
            end else begin
                set_confirm_r <= 1'b0;
            end
        end else begin
            set_confirm_r <= 1'b0;
        end

        if (key_long && (!cfg_mode_r || menu_grp))
            menu_sel <= 3'd0;
        else if (key_auto_long && (!cfg_mode_r || !menu_grp))
            menu_sel <= 3'd0;
        else if (cfg_mode_r && key_short)
            menu_sel <= ({1'b0, menu_sel} + 4'd1 >= menu_n) ? 3'd0 : (menu_sel + 3'd1);
        else if (cfg_mode_r && i_key3_short)
            menu_sel <= (menu_sel == 3'd0) ? (menu_n[2:0] - 3'd1) : (menu_sel - 3'd1);

        if (cfg_mode_r) begin
            if (key_auto_short) begin
                case (item_eff)
                    3'd0:    begin scroll_dir_r <= ~scroll_dir_r;
                                   dir_evt_r    <= 1'b1; end
                    3'd1:    begin bright_r     <= (bright_r == 3'sd2) ? -3'sd2
                                                                 : (bright_r + 3'sd1); // −2..+2
                                   br_evt_r     <= 1'b1; end
                    3'd2:    begin contrast_r   <= (contrast_r == 3'd4) ? 3'd0
                                                                  : (contrast_r + 3'd1); // 0..4
                                   ct_evt_r     <= 1'b1; end
                    3'd3:    begin vol_r        <= (vol_r == 3'd3) ? 3'd0
                                                                 : (vol_r + 3'd1);
                                   vol_evt_r    <= 1'b1; end
                    3'd4:    begin subtitle_en_r <= ~subtitle_en_r; end
                    3'd5:    begin ts_en_r       <= ~ts_en_r; end
                    3'd6:    scope_r       <= ~scope_r;
                    3'd7:    sw_rev_r      <= ~sw_rev_r;
                    4'd8:    trans_en_r    <= ~trans_en_r;
                    4'd9:    begin wave_en_r <= ~wave_en_r; end
                    4'd10: begin
                        if (i_logo_mode) begin
                            gif_save_en    <= ~gif_save_en;
                            gif_save_tgl_r <= 1'b1;
                        end else begin
                            state_en_r <= ~state_en_r;
                        end
                    end
                    4'd11:   save_all_r    <= ~save_all_r;
                    default: ;
                endcase
            end
        end
        if (i_gif_load) begin
            bright_r      <= i_gif_br;
            contrast_r    <= i_gif_ct;
            scroll_dir_r  <= i_gif_dir;
            vol_r         <= i_gif_vol;
            subtitle_en_r <= i_gif_sub;
            ts_en_r       <= i_gif_ts;
            wave_en_r     <= i_gif_wave;
        end else if (i_sw_defaults) begin
            state_en_r    <= i_rest_save_en;
            sw_rev_r      <= 1'b0;
            scope_r       <= 1'b0;
            subtitle_en_r <= 1'b1;
            ts_en_r       <= 1'b1;
            trans_en_r    <= 1'b1;
            wave_en_r     <= 1'b1;
            scroll_dir_r  <= 1'b0;
            bright_r      <= `V2_ADJ_BR_DFLT;
            contrast_r    <= `V2_ADJ_CT_DFLT;
            vol_r         <= `V2_VOL_DFLT;
            save_all_r    <= i_rest_save_all;
            set_saved_r   <= i_rest_set;
            set_sel_r     <= i_rest_set;
            folder_mode_r <= 1'b0;
        end else if (i_rest_en) begin
            state_en_r   <= i_rest_save_en;
            save_all_r   <= i_rest_save_all;
            if (i_rest_enable) begin
                sw_rev_r      <= i_rest_swrev;
                scope_r       <= i_rest_scope;
                subtitle_en_r <= i_rest_sub;
                ts_en_r       <= i_rest_ts;
                trans_en_r    <= i_rest_trans;
                wave_en_r     <= i_rest_wave;
            end
            set_saved_r   <= i_rest_set;
            set_sel_r     <= i_rest_set;
        end else if (i_seed_en) begin
            bright_r   <= i_seed_br;
            contrast_r <= i_seed_ct;
            scroll_dir_r <= i_seed_dir;
            vol_r      <= i_seed_vol;
        end
    end
end

assign cfg_subtitle_en = subtitle_en_r;
assign cfg_ts_en       = ts_en_r;
assign cfg_layer_order = 1'b0;
assign cfg_scroll_dir  = scroll_dir_r;
assign cfg_scope       = scope_r;
assign cfg_sw_dir      = sw_rev_r;
assign cfg_state_en    = state_en_r;
assign cfg_save_all    = save_all_r;
assign o_adj_dir_evt   = dir_evt_r;
assign o_adj_br_evt    = br_evt_r;
assign o_adj_ct_evt    = ct_evt_r;
assign o_adj_vol_evt   = vol_evt_r;
assign cfg_bright      = bright_r;
assign cfg_contrast    = contrast_r;
assign cfg_volume      = vol_r;
assign cfg_menu_sel    = folder_mode_r ? 4'd12 : item_eff;
assign cfg_item_val    = folder_mode_r ? {1'b0, set_sel_r} :
                         (item_eff == 4'd0) ? {2'b0, scroll_dir_r}
                        : (item_eff == 4'd1) ? ({2'b0, bright_r} + 3'd2)
                        : (item_eff == 4'd2) ? contrast_r
                        : (item_eff == 4'd3) ? vol_r            // VOLUME
                        : (item_eff == 4'd4) ? {2'b0, subtitle_en_r}
                        : (item_eff == 4'd5) ? {2'b0, ts_en_r}
                        : (item_eff == 4'd6) ? {2'b0, scope_r}
                        : (item_eff == 4'd7) ? {2'b0, sw_rev_r}
                        : (item_eff == 4'd8) ? {2'b0, trans_en_r}
                        : (item_eff == 4'd9) ? {2'b0, wave_en_r}
                        : (item_eff == 4'd10) ? (i_logo_mode ? {2'b0, gif_save_en} : {2'b0, state_en_r})
                        : (item_eff == 4'd11) ? {2'b0, save_all_r}
                        :                       {2'b0, set_saved_r};
assign cfg_set_saved   = set_saved_r;
assign o_menu_visible  = cfg_mode_r | folder_mode_r;
assign o_imgline_visible = 1'b0;
assign o_set_confirm   = set_confirm_r;

reg [31:0] frame_div;
reg        frame_tick;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        frame_div  <= 32'd0;
        frame_tick <= 1'b0;
    end else begin
        frame_tick <= 1'b0;
        if (frame_div >= TICKS_PER_FRAME - 1) begin
            frame_div  <= 32'd0;
            frame_tick <= 1'b1;
        end else begin
            frame_div <= frame_div + 32'd1;
        end
    end
end

reg        auto_en_r;
reg [19:0] auto_cnt_r;
reg        auto_next;

wire [19:0] cycle_n = (cfg_cycle_frames < 20'd1) ? 20'd1 : cfg_cycle_frames;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        auto_en_r  <= 1'b0;
        auto_cnt_r <= 20'd0;
        auto_next  <= 1'b0;
    end else begin
        auto_next <= 1'b0;
        if (key_auto_short && !cfg_mode_r && !folder_mode_r && !i_logo_mode) begin
            auto_en_r  <= ~auto_en_r;
            auto_cnt_r <= 20'd0;
        end else if (!auto_en_r) begin
            auto_cnt_r <= 20'd0;
        end else if (frame_tick) begin
            if (auto_cnt_r >= cycle_n - 20'd1) begin
                if (!i_disp_pending) begin
                    auto_cnt_r <= 20'd0;
                    auto_next  <= 1'b1;
                end
            end else begin
                auto_cnt_r <= auto_cnt_r + 20'd1;
            end
        end
    end
end

assign o_auto_en = auto_en_r;

reg [31:0] pulse_cnt;
always @(posedge clk or posedge rst) begin
    if (rst) pulse_cnt <= 32'd0;
    else if ((key_short & ~cfg_mode_r & ~folder_mode_r) || auto_next)  pulse_cnt <= PULSE_CYCLES;
    else if (pulse_cnt != 32'd0)            pulse_cnt <= pulse_cnt - 32'd1;
end

assign o_key_next_synth = (pulse_cnt != 32'd0) ? 1'b0 : 1'b1;
assign o_gif_save_en    = gif_save_en;
assign o_gif_save_toggle= gif_save_tgl_r;

endmodule
