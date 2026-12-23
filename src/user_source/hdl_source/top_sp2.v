`include "../user_source/hdl_source/params/display_params.vh"

module top(
    input                       clk,
    input                       rst_n,
    input                       key1,
    input                       key2,
    input                       key3,
    input  [3:0]                sw,

    output [7:0]                seg_sel,
    output [7:0]                seg_data,

    output [3:0]                led,

    output                      buzzer,

    // HDMI TMDS
    output                      HDMI_CLK_P,
    output                      HDMI_D2_P,
    output                      HDMI_D1_P,
    output                      HDMI_D0_P,

    // HDMI DDC
    output                      HDMI_DDC_SCL,
    inout                       HDMI_DDC_SDA,

    // TF card SPI
    output                      sd_ncs,
    output                      sd_dclk,
    output                      sd_mosi,
    input                       sd_miso,

    output                      flash_cs_n,
    output                      flash_sck,
    output                      flash_mosi,
    input                       flash_miso,
    output                      flash_hold_n,
    output                      flash_wp_n
);

parameter MEM_DATA_BITS = 32;
parameter ADDR_BITS     = 21;
parameter BUSRT_BITS    = 10;

wire        ovl_cover;
wire        aud_list_busy;
wire gif_sw_evt;
localparam [23:0] FRAME_PIXELS = `V2_FRAME_PIXELS;

wire Sdr_init_done;
wire Sdr_init_ref_vld;
wire Sdr_busy;

wire sd_card_clk;
wire ext_mem_clk;
wire ext_mem_clk_sft;
wire video_clk;
wire hdmi_5x_clk;

wire hs;
wire vs;
wire de;

wire [23:0] vout_data_raw;
wire [23:0] vout_data;
wire        display_valid;

wire        rst_all;

wire [3:0]  state_code;
wire [4:0]  img_idx;
reg  [4:0]  st_rest_img;
reg         st_img_req;
wire        st_img_pulse;
reg         st_img_valid;
reg         boot_logo;
reg         gif_phase;
wire        logo_phase = boot_logo | gif_phase;
reg  [2:0]  logo_sel;
wire [127:0]     gif_tbl;
wire [2:0]       gif_last_sel;
wire             gif_valid;
wire             gif_rest_commit;
wire signed [2:0] gif_br;
wire [2:0]       gif_ct;
wire             gif_dir;
wire [2:0]       gif_vol;
wire             gif_sub, gif_ts, gif_wave;
wire             gif_load;
wire             st_rec_ok, st_rec_bad;

wire [7:0]  gif_bmp;
reg         logo_v0, logo_v1;   // → video_clk
reg         boot_logo_v0, boot_logo_v1;
reg         logo_c0, logo_c1;   // → clk
wire        gif_save_en;
wire        gif_edit;
wire [2:0]  gif_rest_sel;
wire        st_busy;
wire        gif_save_init;
wire        gif_save_load;
wire        gif_save_toggle;
reg         gif_sw_pending;
reg         gif_sw_forced;
reg [25:0]  gif_sw_to;
wire        gif_sw_force = gif_sw_pending && !gif_sw_forced && !st_busy;
wire        gif_sel_busy = gif_sw_pending;
wire        fl_wr_done;
reg [26:0] gif_save_hold;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all)                 gif_save_hold <= 27'd0;
    else if ((gif_edit && gif_phase && gif_save_en) || gif_save_toggle
             || (gif_sw_evt && gif_save_en))
                                  gif_save_hold <= 27'd100_000_000;   // 2s @50MHz
    else if (gif_save_hold != 0) gif_save_hold <= gif_save_hold - 27'd1;
end
wire gif_save_busy = (gif_save_hold != 27'd0);
reg         sw3_s0, sw3_s1;
reg         sw4_s0, sw4_s1;
reg  [1:0]  sw4_rdy;

reg  [4:0]  img_idx_r;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) img_idx_r <= 5'd0;
    else         img_idx_r <= img_idx;
end
wire [4:0]  img_count;
wire        dbg_load_busy;
wire        dbg_next_req_pending;
wire        dbg_bmp_ready;
wire [20:0] dbg_write_cnt;
wire [8:0]  dbg_rdusedw;
wire [4:0]  ld_load_img;
wire        ld_wr_req, ld_wr_en;
wire [31:0] ld_wr_data;
wire [1:0]  ld_wr_buf, ld_rd_buf;
wire        ld_vflip;
wire        ld_next_pend, ld_bmp_ready, ld_load_busy2;
wire        bmp_sec_read;
wire [31:0] bmp_sec_addr;
wire        dbg_app_rd_busy;
reg         dbg_app_rd_busy_s;
wire        dbg_hdr_bad_seen;
wire [19:0] dbg_pixel_cnt;
wire [3:0]  dbg_fail_code;
wire [8:0]  dbg_wr_used;
wire        video_locked;

wire        video_read_req;
wire        video_read_req_ack;
wire        video_read_en;
wire [31:0] video_read_data;

wire        sd_card_write_en;
wire [31:0] sd_card_write_data;
wire        sd_card_write_req;
wire        sd_card_write_req_ack;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg sd_card_wack_s0, sd_card_wack_s1;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) {sd_card_wack_s1, sd_card_wack_s0} <= 2'b00;
    else         {sd_card_wack_s1, sd_card_wack_s0} <= {sd_card_wack_s0, sd_card_write_req_ack};
end
wire        frame_write_finish;
reg         frame_write_toggle_mem;

wire [1:0]  write_buf_idx;
wire [1:0]  disp_buf_idx;

wire [19:0] cfg_cycle_frames;
wire        cfg_disp_mode;
wire        cfg_osd_en;
wire        cfg_av_link;
wire        cfg_subtitle_en;
wire        cfg_layer_order;
wire        cfg_scroll_dir;
wire        cfg_scope;
wire [2:0]  cfg_set_saved;
wire        cfg_save_all;
wire        set_confirm_evt;
wire        key3_long;
wire [7:0]  mc_dir_bmp;
wire        imgline_visible;
wire        cfg_sw_dir;
wire        cfg_ts_en;
wire signed [2:0] cfg_bright;
wire [2:0]        cfg_contrast;
wire [2:0]        cfg_volume;
wire [3:0]        cfg_menu_sel;
wire [2:0]        cfg_item_val;
reg         sub_en_s0, sub_en_s1;
reg         ts_en_s0,  ts_en_s1;
reg [2:0]        adj_ct_s0,   adj_ct_s1;
reg signed [2:0] adj_br_s0,   adj_br_s1;
reg [3:0]        adj_item_s0, adj_item_s1;
reg [2:0]        adj_vol_s0,  adj_vol_s1;
reg              imgline_s0, imgline_s1;
reg [2:0]        adj_val_s0,  adj_val_s1;
wire [1:0]  cfg_cycle_sel;
wire [7:0]  cfg_cycle_trim;
wire        cfg_mode;
wire        menu_visible;
wire        auto_en;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire        mc_sd_ncs,  mc_sd_dclk,  mc_sd_mosi;
wire        mc_scan_busy;
wire        mc_scan_done;
wire        logo_found;
wire [3:0]  mc_err_code;
wire [15:0] mc_bmp_cnt, mc_wav_cnt, mc_pair_cnt, mc_item_cnt;
wire [31:0] mc_data_sec, mc_fat_sec0, mc_root_clus, mc_vol_base;
wire [7:0]  mc_spc;
wire [3:0]  mc_dbg_state;
wire        mc_sec_read;
wire [31:0] mc_sec_addr;
wire [4:0]  ld_bmp_idx, ld_item_idx;
wire [4:0]  mc_bmp_item;
wire [27:0] mc_rd_clus;
wire [4:0]  aud_rd_idx;
wire        mc_rd_iswav;
wire [5:0]  mc_rd_pair;
reg         pair_building;
reg         aud_seen;
reg  [5:0]  pair_i;
reg  [4:0]  pair_bmp_sel, pair_rd_sel;
reg  [1:0]  pair_ph;
reg         pair_done;
wire [4:0]  bmp_idx_m = pair_building ? pair_bmp_sel : ld_bmp_idx;
wire [4:0]  rd_idx_m  = aud_list_busy ? aud_rd_idx
                        : (pair_building ? pair_rd_sel : ld_item_idx);

wire        aud_sec_read;
wire [31:0] aud_sec_addr;
wire        mc_sec_data_valid_g, mc_sec_read_end_g;
wire        bmp_sec_data_valid_g, bmp_sec_read_end_g;
wire        aud_sec_data_valid_g, aud_sec_read_end_g;
wire        txt_sec_read;
wire [31:0] txt_sec_addr;
wire        txt_sec_data_valid_g, txt_sec_read_end_g;
wire [27:0] mc_txt_clus;
wire [2:0]  dbg_sd_owner;
wire [4:0]  aud_wav_cnt;
wire [31:0] mc_rd_size;
wire [4:0]  mc_bmp_item_cnt;
wire [7:0]  mc_sec_data;
wire        mc_sec_data_valid, mc_sec_read_end;
wire        mc_sd_init_done, mc_timeout;
wire [3:0]  mc_state_code;
wire        sd_card_lost;
wire        sd_probe_ok;

wire        scan_busy = mc_scan_busy;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire        bmp_rst;

assign sd_ncs  = mc_sd_ncs;
assign sd_dclk = mc_sd_dclk;
assign sd_mosi = mc_sd_mosi;

wire        sec_read_mux;
wire [31:0] sec_addr_mux;

sd_arb u_sd_arb (
    .clk          (sd_card_clk),
    .rst          (rst_all),
    .i_scan_busy  (scan_busy),
    .i_card_lost  (sd_card_lost),

    .i_mc_req     (mc_sec_read),
    .i_mc_addr    (mc_sec_addr),
    .i_bmp_req    (bmp_sec_read),
    .i_bmp_addr   (bmp_sec_addr),
    .i_aud_req    (aud_sec_read),
    .i_aud_addr   (aud_sec_addr),
    .i_txt_req    (txt_sec_read),
    .i_txt_addr   (txt_sec_addr),

    .o_req        (sec_read_mux),
    .o_addr       (sec_addr_mux),
    .i_data_valid (mc_sec_data_valid),
    .i_data       (mc_sec_data),
    .i_read_end   (mc_sec_read_end),

    .o_mc_dv      (mc_sec_data_valid_g),
    .o_mc_end     (mc_sec_read_end_g),
    .o_bmp_dv     (bmp_sec_data_valid_g),
    .o_bmp_end    (bmp_sec_read_end_g),
    .o_aud_dv     (aud_sec_data_valid_g),
    .o_aud_end    (aud_sec_read_end_g),
    .o_txt_dv     (txt_sec_data_valid_g),
    .o_txt_end    (txt_sec_read_end_g),

    .o_owner      (dbg_sd_owner)
);

wire [3:0] disp_state_code = scan_busy ? mc_state_code : state_code;
wire [3:0] disp_fail_code  = scan_busy ? 4'h0 :
                             (mc_err_code != 4'hA) ? mc_err_code : dbg_fail_code;

wire App_rd_en;
wire [ADDR_BITS-1:0] App_rd_addr;
wire Sdr_rd_en;
wire [MEM_DATA_BITS-1:0] Sdr_rd_dout;
wire App_wr_en;
wire [ADDR_BITS-1:0] App_wr_addr;
wire [MEM_DATA_BITS-1:0] App_wr_din;
wire [3:0] App_wr_dm;

wire hs_0;
wire vs_0;
wire de_0;

wire        audio_valid;
wire [23:0] audio_left_data;
wire [3:0]  aud_level_v;
reg  [3:0]  aud_lev_s0, aud_lev_s1;
wire [23:0] audio_right_data;
wire        acr_valid;
wire [19:0] acr_cts;
wire [19:0] acr_n;
wire        audio_cts_anomaly;

wire        axis_s_user;
wire        axis_s_valid;
wire        axis_s_last;
wire [23:0] axis_s_data;
wire        axis_s_ready;

wire        edid_trig;
wire        edid_valid;
wire [7:0]  edid_data;

wire [9:0]  tmds_ch0_data;
wire [9:0]  tmds_ch1_data;
wire [9:0]  tmds_ch2_data;
wire [9:0]  tmds_clk_data;

reg  [19:0] rst_cnt     = 20'd0;
reg         rst_all_reg = 1'b1;

always @(posedge clk) begin
    if (!rst_n) begin
        rst_cnt     <= 20'd0;
        rst_all_reg <= 1'b1;
    end else if (!rst_all_reg) begin
        rst_all_reg <= 1'b0;
    end else if (rst_cnt < 20'd1_000_000) begin
        rst_cnt     <= rst_cnt + 1'b1;
        rst_all_reg <= 1'b1;
    end else begin
        rst_all_reg <= 1'b0;
    end
end

reg         restart_req;
reg         restart_s0, restart_s1;
reg         self_rst;
reg  [19:0] self_cnt;

always @(posedge clk) begin
    if (rst_all) begin restart_s0 <= 1'b0; restart_s1 <= 1'b0; end
    else begin restart_s0 <= restart_req; restart_s1 <= restart_s0; end
end

always @(posedge clk) begin
    if (!rst_n) begin
        self_rst <= 1'b0; self_cnt <= 20'd0;
    end else if (restart_s1 && !self_rst) begin
        self_rst <= 1'b1; self_cnt <= 20'd0;
    end else if (self_rst) begin
        if (self_cnt >= 20'd1_000_000) self_rst <= 1'b0;
        else                           self_cnt <= self_cnt + 20'd1;
    end
end

assign rst_all = rst_all_reg | self_rst;

wire st_boot_done;
assign bmp_rst = rst_all | scan_busy | aud_list_busy | ~st_boot_done | ~pair_done
                 | (logo_phase & ~logo_found);

sys_pll sys_pll_m0(
    .refclk     (clk),
    .clk0_out   (sd_card_clk),
    .clk1_out   (ext_mem_clk),
    .clk2_out   (ext_mem_clk_sft),
    .reset      (1'b0)
);

video_pll video_pll_m0(
    .refclk     (clk),
    .clk0_out   (video_clk),
    .clk1_out   (hdmi_5x_clk),
    .reset      (1'b0)
);


always @(posedge ext_mem_clk or posedge rst_all) begin
    if (rst_all)
        frame_write_toggle_mem <= 1'b0;
    else if (frame_write_finish)
        frame_write_toggle_mem <= ~frame_write_toggle_mem;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg sdr_init_done_s0, sdr_init_done_s1;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) {sdr_init_done_s1, sdr_init_done_s0} <= 2'b00;
    else         {sdr_init_done_s1, sdr_init_done_s0} <= {sdr_init_done_s0, Sdr_init_done};
end

wire key_next_synth;
wire k2_short_sc;

// ===========================================================================
// ===========================================================================
localparam [31:0] REFETCH_TICKS = 32'd250_000_000;
wire refetch_tick;
refetch_timer #(.TICKS(REFETCH_TICKS)) u_refetch_timer (
    .clk    (sd_card_clk),
    .rst    (rst_all),
    .i_busy (dbg_load_busy),
    .o_tick (refetch_tick)
);

reg logo_done;
reg logo_seen;
reg [28:0] logo_cnt;
localparam [28:0] LOGO_3S  = 29'd150_000_000;
localparam [28:0] LOGO_10S = 29'd500_000_000;

always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) {sw3_s1, sw3_s0} <= 2'b00;
    else         {sw3_s1, sw3_s0} <= {sw3_s0, sw[2]};
end

always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) {sw4_s1, sw4_s0} <= 2'b00;
    else         {sw4_s1, sw4_s0} <= {sw4_s0, sw[3]};
end
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) sw4_rdy <= 2'b00;
    else         sw4_rdy <= {sw4_rdy[0], 1'b1};
end
wire sw4_ready = sw4_rdy[1];
reg  sw4_rdy_d;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) sw4_rdy_d <= 1'b0;
    else         sw4_rdy_d <= sw4_ready;
end
wire sw4_boot = sw4_ready & ~sw4_rdy_d;

wire sw3_rise  = sw3_s0 & ~sw3_s1;
wire sw3_fall  = sw3_s1 & ~sw3_s0;
wire sw3_enter = sw3_rise && !logo_phase;
wire sw3_exit  = sw3_fall && gif_phase;

always @(posedge sd_card_clk or negedge rst_n) begin
    if (!rst_n) boot_logo <= 1'b1;
    else if (sw4_boot && !sw4_s1)            boot_logo <= 1'b0;
    else if (logo_done)                      boot_logo <= 1'b0;
end
always @(posedge sd_card_clk or negedge rst_n) begin
    if (!rst_n)                          gif_phase <= 1'b0;
    else if (logo_done)                  gif_phase <= sw3_s1;
    else if (sw4_boot && !sw4_s1)        gif_phase <= sw3_s1;
    else if (sw3_enter)                  gif_phase <= 1'b1;
    else if (sw3_exit)                   gif_phase <= 1'b0;
end

always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        logo_seen <= 1'b0; logo_cnt <= 29'd0; logo_done <= 1'b0;
    end else if (!logo_phase) begin
        logo_seen <= 1'b0; logo_cnt <= 29'd0; logo_done <= 1'b0;
    end else if (mc_scan_done) begin
        if (display_valid && !logo_seen) begin
            logo_seen <= 1'b1;
            logo_cnt  <= 29'd0;
        end else if (logo_seen) begin
            if (boot_logo) begin
                if (logo_cnt >= LOGO_3S - 29'd1) logo_done <= 1'b1;
                else                             logo_cnt  <= logo_cnt + 29'd1;
            end
        end else begin
            if (logo_cnt >= LOGO_10S - 29'd1) logo_done <= 1'b1;
            else                              logo_cnt  <= logo_cnt + 29'd1;
        end
        if (!logo_found || (mc_bmp_cnt == 16'd0)) logo_done <= 1'b1;
        if (gif_edit && gif_phase && gif_save_en) logo_cnt <= 29'd0;
        if (gif_save_busy || gif_sw_pending) logo_done <= 1'b0;
    end
end

wire logo_key_low;
logo_anim #(
    .CLK_FREQ_HZ (50_000_000),
    .GAP_MS      (63),
    .PULSE_MS    (30)
) u_logo_anim (
    .clk       (sd_card_clk),
    .rst       (rst_all),
    .i_active  (logo_phase & logo_seen & (mc_bmp_cnt > 16'd1)),
    .i_pending (dbg_next_req_pending),
    .o_key_low (logo_key_low)
);

bmp_loader #(
    .CLK_FREQ_HZ     (50_000_000),
    .PANEL_W         (`V2_H_ACTIVE),
    .PANEL_H         (`V2_V_ACTIVE),
    .FIFO_DEPTH      (512),
    .RESERVE         (192),
    .AUTO_TICKS      (50_000_000)
) bmp_loader_m0(
    .clk                (sd_card_clk),
    .rst                (bmp_rst),

    .i_scan_done        (mc_scan_done),
    .i_scan_err         (mc_err_code),
    .i_bmp_cnt          (mc_bmp_item_cnt),
    .o_bmp_idx          (ld_bmp_idx),
    .i_bmp_item         (mc_bmp_item),
    .o_item_idx         (ld_item_idx),
    .i_item_clus        (mc_rd_clus),
    .i_item_size        (mc_rd_size),

    .i_data_sec         (mc_data_sec),
    .i_fat_sec0         (mc_fat_sec0),
    .i_spc              (mc_spc),

    .o_sec_read         (bmp_sec_read),
    .o_sec_addr         (bmp_sec_addr),
    .i_sec_data         (mc_sec_data),
    .i_sec_data_valid   (bmp_sec_data_valid_g),
    .i_sec_read_end     (bmp_sec_read_end_g),
    .i_sdr_init_done    (sdr_init_done_s1),

    .write_req          (sd_card_write_req),
    .write_req_ack      (sd_card_wack_s1),
    .write_en           (sd_card_write_en),
    .write_data         (sd_card_write_data),
    .i_wr_finish_tgl    (frame_write_toggle_mem),
    .i_wr_used          (dbg_wr_used),
    .write_buf_sel      (write_buf_idx),
    .read_buf_sel       (disp_buf_idx),
    .o_wr_vflip         (ld_vflip),

    .key_next           ((key_next_synth | logo_phase) & ~logo_key_low),
    .i_rev              (cfg_sw_dir & ~logo_phase),
    .i_logo_zoom        (logo_phase),
    .key_auto           (1'b1),
    .i_refetch_tick     (refetch_tick),
    .i_start_idx        (logo_phase ? 5'd0 : st_rest_img),
    .i_start_en         (st_img_pulse),
    .i_init_idx         (logo_phase ? 5'd0 : (st_img_valid ? st_rest_img : 5'd0)),

    .display_valid      (display_valid),
    .o_img_idx          (img_idx),
    .o_img_count        (img_count),
    .o_load_busy        (dbg_load_busy),
    .o_next_req_pending (dbg_next_req_pending),
    .o_bmp_ready        (dbg_bmp_ready),
    .o_hdr_bad_seen     (dbg_hdr_bad_seen),
    .o_pixel_cnt        (dbg_pixel_cnt),
    .o_fail_code        (dbg_fail_code),
    .o_state_code       (state_code),
    .o_frame_cs         (),
    .o_src_w            (),
    .o_src_h            (),
    .o_stride           (),
    .o_dest_w           (),
    .o_dest_h           (),
    .o_top_down         (),
    .o_bpp              (),
    .o_load_img         (ld_load_img),
    .o_buf_dbg          ()
);

sd_host #(
    .TIMEOUT_BIT        (23)
) sd_host_m0(
    .clk               (sd_card_clk),
    .rst               (rst_all),
    .SD_nCS            (mc_sd_ncs),
    .SD_DCLK           (mc_sd_dclk),
    .SD_MOSI           (mc_sd_mosi),
    .SD_MISO           (sd_miso),

    .i_sec_read        (sec_read_mux),
    .i_sec_addr        (sec_addr_mux),
    .o_sec_data        (mc_sec_data),
    .o_sec_data_valid  (mc_sec_data_valid),
    .o_sec_read_end    (mc_sec_read_end),
    .o_init_done       (mc_sd_init_done),
    .o_ccs_valid       (),
    .o_card_type       (),
    .o_busy            (),
    .o_timeout         (mc_timeout),
    .o_card_lost       (sd_card_lost),
    .o_probe_ok        (sd_probe_ok),
    .o_state_code      (mc_state_code)
);

fat32_read fat32_read_m0(
    .clk               (sd_card_clk),
    .rst               (rst_all),
    .i_start           (st_boot_done),
    .i_dir_sel         (cfg_set_saved),
    .i_logo_sel        (logo_sel),        // 0→GIF1 … 7→GIF8
    .i_logo_mode       (logo_phase),
    .i_logo_is_plain   (boot_logo),
    .o_logo_found      (logo_found),
    .o_gif_bmp         (gif_bmp),

    .o_sec_read        (mc_sec_read),
    .o_sec_addr        (mc_sec_addr),
    .i_sec_data        (mc_sec_data),
    .i_sec_data_valid  (mc_sec_data_valid_g),
    .i_sec_read_end    (mc_sec_read_end_g),
    .i_init_done       (mc_sd_init_done),
    .i_timeout         (mc_timeout),

    .o_scan_busy       (mc_scan_busy),
    .o_scan_done       (mc_scan_done),
    .o_err_code        (mc_err_code),
    .o_bmp_cnt         (mc_bmp_cnt),
    .o_wav_cnt         (mc_wav_cnt),
    .o_pair_cnt        (mc_pair_cnt),
    .o_item_cnt        (mc_item_cnt),
    .o_first_clus      (),

    .i_rd_idx          (rd_idx_m),
    .o_rd_name         (),
    .o_rd_clus         (mc_rd_clus),
    .o_rd_size         (mc_rd_size),
    .o_rd_iswav        (mc_rd_iswav),
    .o_rd_pair         (mc_rd_pair),
    .i_bmp_idx         (bmp_idx_m),
    .o_bmp_item        (mc_bmp_item),
    .o_bmp_item_cnt    (mc_bmp_item_cnt),

    .i_txt_idx         (logo_phase ? 5'd0 : img_idx),
    .o_txt_clus        (mc_txt_clus),
    .o_txt_size        (),
    .o_txt_cnt         (),
    .o_txt_pair_cnt    (),
    .o_rd_istxt        (),
    .o_rd_pair_txt     (),

    .o_data_sec        (mc_data_sec),
    .o_fat_sec0        (mc_fat_sec0),
    .o_root_clus       (mc_root_clus),
    .o_dir_bmp         (mc_dir_bmp),
    .o_dbg_state       (mc_dbg_state),
    .o_bps             (),
    .o_spc             (mc_spc),
    .o_vol_base        (mc_vol_base)
);

wire [3:0] page;
reg  menu_vis_s0, menu_vis_s1;
always @(posedge clk or posedge rst_all) begin
    if (rst_all) {menu_vis_s1, menu_vis_s0} <= 2'b00;
    else         {menu_vis_s1, menu_vis_s0} <= {menu_vis_s0, menu_visible};
end
wire key3_short;

page_ctrl #(
    .N_PAGE      (`V2_NUM_PAGES),
    .CLK_FREQ_HZ (50_000_000),
    .DEBOUNCE_MS (20),
    .LONG_MS     (1000),
    .INST_ID     (0)
) u_page_ctrl (
    .clk        (clk),
    .rst        (rst_all),
    .i_key      (key3),
    .i_hold     (menu_vis_s1 | logo_c1),
    .o_page     (page),
    .o_key_long (key3_long),
    .o_key_short(key3_short)
);

reg  k3_tgl;
always @(posedge clk or posedge rst_all)
    if (rst_all)      k3_tgl <= 1'b0;
    else if (key3_long && !logo_c1) k3_tgl <= ~k3_tgl;

reg  k3t_s0, k3t_s1, k3t_s2;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin k3t_s0 <= 1'b0; k3t_s1 <= 1'b0; k3t_s2 <= 1'b0; end
    else begin
        k3t_s0 <= k3_tgl; k3t_s1 <= k3t_s0; k3t_s2 <= k3t_s1;
    end
end
wire key3_long_sc = k3t_s1 ^ k3t_s2;

reg  k3s_tgl;
always @(posedge clk or posedge rst_all)
    if (rst_all)        k3s_tgl <= 1'b0;
    else if (key3_short) k3s_tgl <= ~k3s_tgl;

reg  k3s_s0, k3s_s1, k3s_s2;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin k3s_s0 <= 1'b0; k3s_s1 <= 1'b0; k3s_s2 <= 1'b0; end
    else begin
        k3s_s0 <= k3s_tgl; k3s_s1 <= k3s_s0; k3s_s2 <= k3s_s1;
    end
end
wire key3_short_sc = k3s_s1 ^ k3s_s2;

wire gif_next_evt = k2_short_sc    && gif_phase && sw3_s1 && !menu_visible;
wire gif_prev_evt = key3_short_sc   && gif_phase && sw3_s1 && !menu_visible;

function [2:0] gif_next_sel;
    input [2:0] cur; input [7:0] bmp;
    integer k; reg [2:0] n, res; reg found;
    begin
        n = cur; res = cur; found = 1'b0;
        for (k = 0; k < 8; k = k + 1) begin
            n = (n == 3'd7) ? 3'd0 : n + 3'd1;
            if (!found && bmp[n]) begin found = 1'b1; res = n; end
        end
        gif_next_sel = found ? res : cur;
    end
endfunction

function [2:0] gif_prev_sel;
    input [2:0] cur; input [7:0] bmp;
    integer k; reg [2:0] n, res; reg found;
    begin
        n = cur; res = cur; found = 1'b0;
        for (k = 0; k < 8; k = k + 1) begin
            n = (n == 3'd0) ? 3'd7 : n - 3'd1;
            if (!found && bmp[n]) begin found = 1'b1; res = n; end
        end
        gif_prev_sel = found ? res : cur;
    end
endfunction

wire [2:0] gif_next_v = gif_next_sel(logo_sel, gif_bmp);
wire [2:0] gif_prev_v = gif_prev_sel(logo_sel, gif_bmp);
wire gif_sw_next = gif_next_evt && (gif_next_v != logo_sel);
wire gif_sw_prev = gif_prev_evt && (gif_prev_v != logo_sel);
assign gif_sw_evt = gif_sw_next || gif_sw_prev;

always @(posedge sd_card_clk or negedge rst_n) begin
    if (!rst_n)              logo_sel <= 3'd0;
    else if (gif_rest_commit) logo_sel <= gif_rest_sel;
    else if (gif_sw_next)     logo_sel <= gif_next_v;
    else if (gif_sw_prev)     logo_sel <= gif_prev_v;
end

reg [3:0] gif_load_dly;
reg [2:0] logo_sel_d;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        gif_load_dly <= 4'd0;
        logo_sel_d   <= 3'd0;
    end else begin
        if (gif_load_dly != 4'hF) gif_load_dly <= gif_load_dly + 4'd1;
        logo_sel_d <= logo_sel;
    end
end
assign gif_load = gif_phase &&
                  ((gif_load_dly == 4'd2) || (logo_sel != logo_sel_d)
                   || gif_rest_commit || st_rec_ok);

reg dbg_app_rd_busy_d;
always @(posedge clk or posedge rst_all) begin
    if (rst_all) begin
        dbg_app_rd_busy_d   <= 1'b0;
        dbg_app_rd_busy_s   <= 1'b0;
    end else begin
        dbg_app_rd_busy_d   <= dbg_app_rd_busy;
        dbg_app_rd_busy_s   <= dbg_app_rd_busy_d;
    end
end

wire        fl_err;
wire        fl_done, fl_vld, fl_busy;
wire [3:0]  fl_dbg_st;
wire [7:0]  fl_data;
reg         fl_req;
reg  [1:0]  fl_st;

reg fl_probe_done;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        fl_req        <= 1'b0;
        fl_st         <= 2'd0;
        fl_probe_done <= 1'b0;
    end else case (fl_st)
        2'd0:    begin fl_req <= 1'b1; fl_st <= 2'd1; end
        2'd1:    begin fl_req <= 1'b0; fl_st <= fl_done ? 2'd2 : 2'd1; end
        default: begin fl_req <= 1'b0; fl_probe_done <= 1'b1; fl_st <= 2'd2; end
    endcase
end


wire        st_en;
wire        st_loaded;
wire [3:0]  st_dbg;
wire        st_req, st_wvld, st_wrdy;
wire [1:0]  st_cmd;
wire [23:0] st_addr;
wire [15:0] st_len;
wire [7:0]  st_wdata;

// [0] {img_idx[4:0], scope, sw_rev, save_en}
// [1] {g_br[2:0], g_ct[2:0], g_dir, 1'b0}
// [2+2i] {br_ovr[i], ct_ovr[i], dir_ovr[i], 5'b0}
// [3+2i] {br[i][2:0], ct[i][2:0], dir[i], 2'b00}
localparam [7:0] ST_PAY_BYTES = 8'd120;
wire [7:0]  st_pay_idx;
wire [7:0]  st_pay_byte;
wire [7:0]  st_rx_idx, st_rx_byte;
wire        st_rx_vld;
wire        st_change;

wire        st_switch_req;              // → flash_state
wire [2:0]  st_switch_to;
wire        st_switch_done;
wire [2:0]  st_set_cur;
wire        st_save_all_cur;
wire [1:0]  st_wr_mode;
wire [2:0]  st_wr_set;
reg         sw_seen;
reg         sw_rest_seen;
reg  [2:0]  sw_target;
reg         sw_bad;
wire        st_sw_defaults = sw_seen & (sw_bad | (sw_rest_seen & ~cfg_save_all));
wire [4:0]  st_pay_img = (st_wr_mode == 2'd2)
                         ? ((sw_bad || (sw_rest_seen && ~cfg_save_all)) ? 5'd0 : st_rest_img)
                         : img_idx;

wire [4:0]  pp_dump_img = (st_pay_idx >= 8'd2 && st_pay_idx < 8'd66)
                          ? ((st_pay_idx - 8'd2) >> 1)
                          : (st_pay_idx >= 8'd67 && st_pay_idx < 8'd99)
                          ? (st_pay_idx - 8'd67) : 5'd0;
wire signed [2:0] pp_dump_br;
wire [2:0]        pp_dump_ct;
wire              pp_dump_dir;
wire              pp_dump_br_ovr, pp_dump_ct_ovr, pp_dump_dir_ovr;
wire signed [2:0] pp_dump_g_br;
wire [2:0]        pp_dump_g_ct;
wire              pp_dump_g_dir;
wire [2:0]        pp_dump_vol;
wire              pp_dump_vol_ovr;
wire [2:0]        pp_dump_g_vol;

state_codec #(.PAY_BYTES(ST_PAY_BYTES)) u_state_codec (
    .i_idx       (st_pay_idx),
    .i_img_idx   (st_pay_img),
    .i_scope     (cfg_scope),
    .i_sw_rev    (cfg_sw_dir),
    .i_save_en   (st_en),
    .i_g_br      (pp_dump_g_br),
    .i_g_ct      (pp_dump_g_ct),
    .i_g_dir     (pp_dump_g_dir),
    .i_sub_en    (cfg_subtitle_en),
    .i_ts_en     (cfg_ts_en),
    .i_trans_en  (cfg_disp_mode),
    .i_wave_en   (cfg_osd_en),
    .i_dump_idx  (pp_dump_img),
    .i_d_br      (pp_dump_br),
    .i_d_ct      (pp_dump_ct),
    .i_d_dir     (pp_dump_dir),
    .i_d_br_ovr  (pp_dump_br_ovr),
    .i_d_ct_ovr  (pp_dump_ct_ovr),
    .i_d_dir_ovr (pp_dump_dir_ovr),
    .i_d_vol     (pp_dump_vol),
    .i_d_vol_ovr (pp_dump_vol_ovr),
    .i_g_vol     (pp_dump_g_vol),
    .i_gif_tbl   (gif_tbl),
    .i_gif_sel   (gif_last_sel),
    .i_gif_valid (gif_valid),
    .i_gif_save_en (gif_save_en),
    .o_byte      (st_pay_byte)
);

reg       st_rest_scope, st_rest_sw, st_rest_save;
reg       st_rest_sub, st_rest_ts;
reg       st_rest_trans, st_rest_wave;
wire      master_live   = sw_seen ? cfg_save_all : st_save_all_cur;
wire      rest_save_eff = master_live & st_rest_save;
wire      rest_save_sw_eff = (sw_seen & sw_bad) ? 1'b1 : st_rest_save;
wire [2:0] st_rest_set_eff = st_sw_defaults ? sw_target : st_set_cur;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        st_rest_img <= 5'd0; st_rest_scope <= 1'b0; st_rest_sw <= 1'b0; st_rest_save <= 1'b0;
    end else if (st_rx_vld && (st_rx_idx == 8'd0)) begin
        st_rest_img   <= st_rx_byte[7:3];
        st_rest_scope <= st_rx_byte[2];
        st_rest_sw    <= st_rx_byte[1];
        st_rest_save  <= st_rx_byte[0];
    end else if (st_rx_vld && (st_rx_idx == 8'd66)) begin   // {4'b0, WAVE, TRANS, TS, SUB}
        st_rest_ts    <= st_rx_byte[1];
        st_rest_sub   <= st_rx_byte[0];
        st_rest_trans <= st_rx_byte[2];
        st_rest_wave  <= st_rx_byte[3];
    end
end
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all)                          st_img_req <= 1'b0;
    else if (st_rec_ok & rest_save_eff & ~sw_seen) st_img_req <= 1'b1;
    else if (st_img_req && !bmp_rst)      st_img_req <= 1'b0;
end
always @(posedge sd_card_clk or posedge rst_all)
    if (rst_all)      st_img_valid <= 1'b0;
    else if (st_rec_ok) st_img_valid <= rest_save_eff;
assign st_img_pulse = st_img_req & ~bmp_rst;

wire st_pp_clear = st_rec_bad | (st_rec_ok & ~rest_save_eff);

wire        fl_arb_req   = fl_probe_done ? st_req   : fl_req;
wire [1:0]  fl_arb_cmd   = fl_probe_done ? st_cmd   : 2'd0;
wire [23:0] fl_arb_addr  = fl_probe_done ? st_addr  : 24'd0;
wire [15:0] fl_arb_len   = fl_probe_done ? st_len   : 16'd0;
wire        fl_arb_wvld  = fl_probe_done ? st_wvld  : 1'b0;
wire [7:0]  fl_arb_wdata = fl_probe_done ? st_wdata : 8'h00;
wire        fl_arb_wrdy;

spi_flash #(
    .CLK_FREQ_HZ (50_000_000),
    .SCK_HZ      (`V2_FLASH_SCK_HZ),
    .POLL_MS     (`V2_FLASH_POLL_MS),
    .READ_ONLY   (0)
) u_spi_flash (
    .clk      (sd_card_clk),
    .rst      (rst_all),
    .i_req    (fl_arb_req),
    .i_cmd    (fl_arb_cmd),
    .i_addr   (fl_arb_addr),
    .i_len    (fl_arb_len),
    .o_busy   (fl_busy),
    .o_done   (fl_done),
    .o_err    (fl_err),
    .o_vld    (fl_vld),
    .o_data   (fl_data),
    .i_wvld   (fl_arb_wvld),
    .i_wdata  (fl_arb_wdata),
    .o_wrdy   (fl_arb_wrdy),
    .o_dbg_st (fl_dbg_st),
    .o_cs_n   (flash_cs_n),
    .o_sck    (flash_sck),
    .o_mosi   (flash_mosi),
    .i_miso   (flash_miso),
    .o_hold_n (flash_hold_n),
    .o_wp_n   (flash_wp_n)
);

flash_state #(
    .CLK_FREQ_HZ (50_000_000),
    .SETTLE_MS   (`V2_STATE_SETTLE_MS),
    .A_BASE      (`V2_STATE_A_BASE),
    .B_BASE      (`V2_STATE_B_BASE),
    .ARC_BASE    (24'h010000),
    .PAY_BYTES   (ST_PAY_BYTES)
) u_flash_state (
    .clk        (sd_card_clk),
    .rst        (rst_all),
    .i_change   (st_change),
    .i_force    (gif_save_toggle | gif_sw_force),
    .i_save_all (cfg_save_all),
    .o_save_all (st_save_all_cur),
    .i_switch_req (st_switch_req),
    .i_switch_to  (st_switch_to),
    .o_switch_done(st_switch_done),
    .o_loaded   (st_loaded),
    .o_boot_done(st_boot_done),
    .o_set      (st_set_cur),
    .o_wr_mode  (st_wr_mode),
    .o_wr_set   (st_wr_set),
    .o_busy     (st_busy),
    .o_dbg      (st_dbg),
    .o_diag     (),
    .o_pay_idx  (st_pay_idx),
    .i_pay_byte (st_pay_byte),
    .o_rx_idx   (st_rx_idx),
    .o_rx_vld   (st_rx_vld),
    .o_rx_byte  (st_rx_byte),
    .o_rec_ok   (st_rec_ok),
    .o_rec_bad  (st_rec_bad),
    .o_wr_done  (fl_wr_done),
    .o_req      (st_req),
    .o_cmd      (st_cmd),
    .o_addr     (st_addr),
    .o_len      (st_len),
    .i_fl_busy  (fl_busy),
    .i_fl_done  (fl_done),
    .i_fl_err   (fl_err),
    .i_fl_st    (fl_dbg_st),
    .i_vld      (fl_vld),
    .i_data     (fl_data),
    .o_wvld     (st_wvld),
    .o_wdata    (st_wdata),
    .i_wrdy     (fl_arb_wrdy)
);

board_status board_status_m0(
    .clk               (clk),
    .rst_n             (rst_n),

    .i_audio_valid     (audio_valid),
    .i_state_code      (disp_state_code),
    .i_flag_nibble     ({display_valid, dbg_load_busy, dbg_app_rd_busy_s, dbg_bmp_ready}),
    .i_dbg_cnt16       (dbg_pixel_cnt[19:4]),
    .i_fail_code       (disp_fail_code),
    .i_sel6            ({dbg_hdr_bad_seen, img_idx_r[2:0]}),

    .i_page            (page),
    .i_bmp_cnt         (mc_bmp_cnt),
    .i_wav_cnt         (mc_wav_cnt),
    .i_pair_cnt        (mc_pair_cnt),
    .i_item_cnt        (mc_item_cnt),

    .i_cfg_mode        (cfg_mode),
    .i_cfg_cycle_sel   (cfg_cycle_sel),
    .i_cfg_cycle_trim  (cfg_cycle_trim),
    .i_cfg_cycle_frames(cfg_cycle_frames),
    .i_cfg_subtitle_en (cfg_subtitle_en),

    .i_audio_level     (aud_lev_s1),
    .o_led             (led),
    .o_buzzer          (buzzer),
    .seg_sel           (seg_sel),
    .seg_data          (seg_data)
);

vtg vtg_m0(
    .clk               (video_clk),
    .rst               (rst_all),
    .read_req          (video_read_req),
    .read_req_ack      (video_read_req_ack),
    .hs                (hs_0),
    .vs                (vs_0),
    .de                (de_0),
    .x                 (),
    .y                 ()
);

video_delay video_delay_m0(
    .video_clk         (video_clk),
    .rst               (rst_all),
    .read_en           (video_read_en),
    .read_data         (video_read_data[31:8]),
    .hs                (hs_0),
    .vs                (vs_0),
    .de                (de_0),
    .hs_r              (hs),
    .vs_r              (vs),
    .de_r              (de),
    .vout_data         (vout_data_raw)
);

assign vout_data = display_valid ? vout_data_raw : 24'd0;

// ===========================================================================
// ===========================================================================
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [23:0] vout_data_adj;
video_adj u_video_adj (
    .i_rgb      (vout_data),
    .i_contrast (adj_ct_s1),
    .i_bright   (adj_br_s1),
    .o_rgb      (vout_data_adj)
);

wire [23:0] vout_data_osd;

reg         osd_en_s0,   osd_en_s1;
reg         osd_src_s0,  osd_src_s1;
reg         osd_mode_s0, osd_mode_s1;    // cfg_disp_mode
reg  [1:0]  osd_gear_s0, osd_gear_s1;    // cfg_cycle_sel
reg  [4:0]  osd_img_s0,  osd_img_s1;     // img_idx
reg  [4:0]  imgcnt_s0,   imgcnt_s1;

always @(posedge video_clk or posedge rst_all) begin
    if (rst_all) begin
        osd_en_s0   <= 1'b0; osd_en_s1   <= 1'b0;
        osd_src_s0  <= 1'b0; osd_src_s1  <= 1'b0;
        imgline_s0  <= 1'b0; imgline_s1  <= 1'b0;
        osd_mode_s0 <= 1'b0; osd_mode_s1 <= 1'b0;
        osd_gear_s0 <= 2'd0; osd_gear_s1 <= 2'd0;
        osd_img_s0  <= 5'd0; osd_img_s1  <= 5'd0;
        imgcnt_s0   <= 5'd0; imgcnt_s1   <= 5'd0;
    end else begin
        osd_en_s0   <= cfg_osd_en;    osd_en_s1   <= osd_en_s0;
        osd_src_s0  <= menu_visible;  osd_src_s1  <= osd_src_s0;
        imgline_s0  <= imgline_visible; imgline_s1 <= imgline_s0;
        osd_mode_s0 <= cfg_disp_mode; osd_mode_s1 <= osd_mode_s0;
        osd_gear_s0 <= cfg_cycle_sel; osd_gear_s1 <= osd_gear_s0;
        osd_img_s0  <= img_idx;       osd_img_s1  <= osd_img_s0;
        imgcnt_s0   <= img_count;     imgcnt_s1   <= imgcnt_s0;
    end
end

osd_overlay u_osd_overlay (
    .clk           (video_clk),
    .rst           (rst_all),
    .i_de          (de),
    .i_vs          (vs),
    .i_rgb         (vout_data_adj),
    .i_en          (osd_en_s1 & ~boot_logo_v1),
    .i_src         (1'b0),
    .i_gear        (osd_gear_s1),
    .i_mode        (osd_mode_s1),
    .i_img         (osd_img_s1),
    .i_adj_item    (adj_item_s1),
    .i_adj_val     (adj_val_s1),
    .i_audio_valid (audio_valid),
    .i_audio_l     (audio_left_data),
    .o_rgb         (vout_data_osd),
    .o_front_buf   (),
    .o_cover       (ovl_cover)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [23:0] vout_data_txt;
wire        txt_cover;

// ---------------------------------------------------------------------------
wire       txt_toggle, txt_has_text;
wire [6:0] txt_ch_cnt;
wire [`V2_M9_GLYPH_W-1:0] txt_rd_data;
wire [5:0] txt_rd_addr;

reg  [27:0] txt_clus_d;
reg         txt_go;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        txt_clus_d <= `V2_TXT_CLUS_NONE;
        txt_go     <= 1'b0;
    end else begin
        txt_go <= 1'b0;
        if (!scan_busy) begin
            if (mc_txt_clus != txt_clus_d) begin
                txt_clus_d <= mc_txt_clus;
                txt_go     <= 1'b1;
            end
        end
    end
end

txt_reader u_txt_reader (
    .clk_w        (sd_card_clk),
    .rst          (rst_all),
    .i_go         (txt_go),
    .i_clus       (txt_clus_d),
    .i_data_sec   (mc_data_sec),
    .i_spc        (mc_spc),
    .o_sec_read   (txt_sec_read),
    .o_sec_addr   (txt_sec_addr),
    .i_data_valid (txt_sec_data_valid_g),
    .i_data       (mc_sec_data),
    .i_read_end   (txt_sec_read_end_g),
    .o_busy       (),
    .o_fail       (),
    .clk_r        (video_clk),
    .i_rd_addr    (txt_rd_addr),
    .o_rd_data    (txt_rd_data),
    .o_toggle     (txt_toggle),
    .o_has_text   (txt_has_text),
    .o_ch_cnt     (txt_ch_cnt),
    .o_st         (),
    .o_go_seen    (),
    .o_fin_seen   (),
    .o_byte_seen  (),
    .o_ch_max     (),
    .o_lat_clus   (),
    .o_spc_lg2    (),
    .o_first_byte (),
    .o_byte_cnt   (),
    .o_retry      (),
    .o_bad_utf8   (),
    .o_dec_st     ()
);

wire        m9_wr_en, m9_line_clr, m9_has_text, m9_clr_busy;
wire        line_done;
wire [6:0]  m9_wr_idx;
wire [`V2_M9_GLYPH_W-1:0] m9_wr_glyph;

txt_inserter u_txt_inserter (
    .clk        (video_clk),
    .rst        (rst_all),
    .i_toggle   (txt_toggle),
    .i_has_text (txt_has_text),
    .i_rd_data  (txt_rd_data),
    .o_rd_addr  (txt_rd_addr),
    .o_wr_en    (m9_wr_en),
    .o_wr_idx   (m9_wr_idx),
    .o_wr_glyph (m9_wr_glyph),
    .o_line_clr (m9_line_clr),
    .i_clr_busy (m9_clr_busy),
    .o_has_text (m9_has_text),
    .o_line_done(line_done),
    .o_busy     ()
);

wire signed [2:0] adj_br_live;
wire [2:0]        adj_ct_live;
wire                 pp_seed_en;
wire signed [2:0]    pp_seed_br;
wire        [2:0]    pp_seed_ct;
wire                 pp_seed_dir;
wire                 adj_dir_live;
wire        [2:0]    adj_vol_live;
wire                 pp_br_evt;
wire                 pp_ct_evt;
wire                 pp_dir_evt;
wire                 pp_vol_evt;
wire        [2:0]    pp_seed_vol;
param_perimg u_param_perimg (
    .clk        (sd_card_clk),
    .rst        (rst_all),
    .i_img_idx  (img_idx),
    .i_cfg_mode (cfg_mode),
    .i_menu_sel (cfg_menu_sel),
    .i_logo_mode (gif_phase),
    .i_br_in    (cfg_bright),
    .i_ct_in    (cfg_contrast),
    .i_dir_in   (cfg_scroll_dir),
    .i_vol_in   (cfg_volume),
    .i_br_evt   (pp_br_evt  & ~logo_phase),
    .i_ct_evt   (pp_ct_evt  & ~logo_phase),
    .i_dir_evt  (pp_dir_evt & ~logo_phase),
    .i_vol_evt  (pp_vol_evt & ~logo_phase),
    .i_dump_idx     (pp_dump_img),
    .o_dump_br      (pp_dump_br),
    .o_dump_ct      (pp_dump_ct),
    .o_dump_dir     (pp_dump_dir),
    .o_dump_br_ovr  (pp_dump_br_ovr),
    .o_dump_ct_ovr  (pp_dump_ct_ovr),
    .o_dump_dir_ovr (pp_dump_dir_ovr),
    .o_dump_g_br    (pp_dump_g_br),
    .o_dump_g_ct    (pp_dump_g_ct),
    .o_dump_g_dir   (pp_dump_g_dir),
    .o_dump_vol     (pp_dump_vol),
    .o_dump_vol_ovr (pp_dump_vol_ovr),
    .o_dump_g_vol   (pp_dump_g_vol),
    .i_rest_idx     (st_rx_idx),
    .i_rest_vld     (st_rx_vld),
    .i_rest_byte    (st_rx_byte),
    .i_rest_commit  (st_rec_ok & rest_save_eff),
    .i_rest_scope   (st_rest_scope),
    .i_rest_clear   (st_pp_clear),
    .i_scope    (cfg_scope),
    .o_br       (adj_br_live),
    .o_ct       (adj_ct_live),
    .o_dir      (adj_dir_live),
    .o_vol      (adj_vol_live),
    .o_seed_en  (pp_seed_en),
    .o_seed_br  (pp_seed_br),
    .o_seed_ct  (pp_seed_ct),
    .o_seed_dir (pp_seed_dir),
    .o_seed_vol (pp_seed_vol)
);

always @(posedge video_clk or posedge rst_all)
    if (rst_all) {logo_v1, logo_v0} <= 2'b00;
    else         {logo_v1, logo_v0} <= {logo_v0, logo_phase};
always @(posedge video_clk or posedge rst_all)
    if (rst_all) {boot_logo_v1, boot_logo_v0} <= 2'b00;
    else         {boot_logo_v1, boot_logo_v0} <= {boot_logo_v0, boot_logo};
always @(posedge clk or posedge rst_all)
    if (rst_all) {logo_c1, logo_c0} <= 2'b00;
    else         {logo_c1, logo_c0} <= {logo_c0, logo_phase};

wire signed [2:0] adj_br_eff  = logo_phase ? cfg_bright      : adj_br_live;
wire [2:0]        adj_ct_eff  = logo_phase ? cfg_contrast    : adj_ct_live;
wire              adj_dir_eff = logo_phase ? cfg_scroll_dir  : adj_dir_live;
wire [2:0]        adj_vol_eff = logo_phase ? cfg_volume      : adj_vol_live;

always @(posedge video_clk or posedge rst_all) begin
    if (rst_all) begin
        sub_en_s0 <= 1'b0; sub_en_s1 <= 1'b0;
        ts_en_s0  <= 1'b0; ts_en_s1  <= 1'b0;
        adj_ct_s0 <= 3'd0; adj_ct_s1 <= 3'd0;
        adj_br_s0 <= 3'sd0; adj_br_s1 <= 3'sd0;
        adj_item_s0 <= 3'd0; adj_item_s1 <= 3'd0;
        adj_val_s0  <= 3'd0; adj_val_s1  <= 3'd0;
        adj_vol_s0  <= `V2_VOL_DFLT; adj_vol_s1 <= `V2_VOL_DFLT;
    end else begin
        sub_en_s0 <= cfg_subtitle_en;
        sub_en_s1 <= sub_en_s0;
        ts_en_s0  <= cfg_ts_en;
        ts_en_s1  <= ts_en_s0;
        adj_ct_s0 <= adj_ct_eff;   adj_ct_s1 <= adj_ct_s0;     // /
        adj_br_s0 <= adj_br_eff;   adj_br_s1 <= adj_br_s0;
        adj_item_s0 <= cfg_menu_sel; adj_item_s1 <= adj_item_s0;
        adj_val_s0  <= cfg_item_val; adj_val_s1  <= adj_val_s0;
        adj_vol_s0  <= adj_vol_eff; adj_vol_s1  <= adj_vol_s0;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [6:0] nch_s0, nch_s1;
always @(posedge video_clk or posedge rst_all) begin
    if (rst_all) begin
        nch_s0 <= 7'd0; nch_s1 <= 7'd0;
    end else begin
        nch_s0 <= txt_ch_cnt;
        nch_s1 <= nch_s0;
    end
end
wire [15:0] text_w = {9'd0, nch_s1} << 4;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [9:0]  m9_xoff;
wire [15:0] m9_scr;
wire [11:0] m9_scr_px;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg dir_s0, dir_s1;
always @(posedge video_clk or posedge rst_all) begin
    if (rst_all) begin dir_s0 <= 1'b0; dir_s1 <= 1'b0; end
    else         begin dir_s0 <= adj_dir_eff; dir_s1 <= dir_s0; end
end

marquee_gen u_marquee (
    .clk        (video_clk),
    .rst        (rst_all),
    .i_restart  (line_done),
    .i_span     (12'd640 + text_w[11:0]),
    .i_dir      (dir_s1),
    .o_x_off    (m9_xoff),
    .o_scroll   (m9_scr),
    .o_px       (m9_scr_px)
);

osd_text u_osd_text (
    .clk          (video_clk),
    .rst          (rst_all),
    .i_de         (de),
    .i_vs         (vs),
    .i_rgb        (vout_data_adj),
    .i_en         (sub_en_s1),
    .i_has_text   (m9_has_text),
    .i_scroll_x   (m9_scr),
    .i_x_off      (m9_xoff),
    .i_wr_en      (m9_wr_en),
    .i_wr_idx     (m9_wr_idx),
    .i_wr_glyph   (m9_wr_glyph),
    .i_line_clr   (m9_line_clr),
    .o_rgb        (vout_data_txt),
    .o_cover      (txt_cover),
    .o_in_band    (),
    .o_clr_busy   (m9_clr_busy)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [23:0] vout_data_ts;
wire [23:0] vout_data_pinfo;
wire [23:0] vout_data_pinfo2;
wire pw_w1_en, pw_w2_en;
wire [6:0]  pw_w1_idx, pw_w2_idx;
wire [`V2_M9_GLYPH_W-1:0] pw_w1_glyph, pw_w2_glyph;
wire pw_has_text, pinfo_clr_busy2;
wire        ts_wr_en, ts_has_text, ts_clr_busy;
wire [6:0]  ts_wr_idx;
wire [`V2_M9_GLYPH_W-1:0] ts_wr_glyph;

ts_writer u_ts_writer (
    .clk         (video_clk),
    .rst         (rst_all),
    .i_clr_busy  (ts_clr_busy),
    .o_wr_en     (ts_wr_en),
    .o_wr_idx    (ts_wr_idx),
    .o_wr_glyph  (ts_wr_glyph),
    .o_has_text  (ts_has_text),
    .o_secs      (),
    .o_state     ()
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [23:0] vout_data_mix;


layer_mix u_layer_mix (
    .i_base      (vout_data_adj),
    .i_ovl_rgb   (vout_data_osd),
    .i_ovl_cover (ovl_cover),
    .i_txt_rgb   (vout_data_txt),
    .i_txt_cover (txt_cover),
    .i_order     (cfg_layer_order),
    .o_rgb       (vout_data_mix)
);

osd_text #(
    .BAND_ROW    (`V2_M9_TS_BAND_ROW),
    .MAX_CH      (`V2_M9_TS_MAX_CH),       // 8
    .TEXT_RGB    (`V2_M9_TS_TEXT_RGB),
    .COLOR_ONE   (1),
    .BOLD        (`V2_M9_TS_BOLD),
    .TINY_FONT   (1)
) u_osd_ts (
    .clk          (video_clk),
    .rst          (rst_all),
    .i_de         (de),
    .i_vs         (vs),
    .i_rgb        (vout_data_mix),
    .i_en         (ts_en_s1 & ~boot_logo_v1),
    .i_has_text   (ts_has_text),
    .i_scroll_x   (16'd0),
    .i_x_off      (`V2_M9_TS_X_OFF),
    .i_wr_en      (ts_wr_en),
    .i_wr_idx     (ts_wr_idx),
    .i_wr_glyph   (ts_wr_glyph),
    .i_line_clr   (1'b0),
    .o_rgb        (vout_data_ts),
    .o_cover      (),
    .o_in_band    (),
    .o_clr_busy   (ts_clr_busy)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
param_writer u_param_writer (
    .clk         (video_clk),
    .rst         (rst_all),
    .i_clr_busy1 (1'b0),
    .i_clr_busy2 (pinfo_clr_busy2),
    .i_img_idx   (osd_img_s1),
    .i_img_cnt   (imgcnt_s1),
    .i_show_img  (~logo_v1),
    .i_item      (adj_item_s1),
    .i_val       (adj_val_s1),
    .o_w1_en     (pw_w1_en),
    .o_w1_idx    (pw_w1_idx),
    .o_w1_glyph  (pw_w1_glyph),
    .o_w2_en     (pw_w2_en),
    .o_w2_idx    (pw_w2_idx),
    .o_w2_glyph  (pw_w2_glyph),
    .o_has_text  (pw_has_text)
);

assign vout_data_pinfo = vout_data_ts;

osd_text #(
    .MAX_CH     (`V2_M10D_MAX_CH),
    .CELL_W     (`V2_M10D_CELL_W),
    .VSTEP      (`V2_M10D_VSTEP),
    .SCALE      (`V2_M10D_SCALE),
    .PARAM_FONT (2),
    .BAND_ROW   (`V2_M10D_ROW2),
    .TEXT_RGB   (`V2_M10D_TEXT_RGB),
    .COLOR_ONE  (1),
    .BOLD       (`V2_M10D_BOLD),
    .TINY_FONT  (0)
) u_osd_pinfo2 (
    .clk        (video_clk),
    .rst        (rst_all),
    .i_de       (de),
    .i_vs       (vs),
    .i_rgb      (vout_data_pinfo),
    .i_en       (osd_src_s1),
    .i_has_text (pw_has_text),
    .i_scroll_x (16'd0),
    .i_x_off    (`V2_M10D_X_OFF),
    .i_wr_en    (pw_w2_en),
    .i_wr_idx   (pw_w2_idx),
    .i_wr_glyph (pw_w2_glyph),
    .i_line_clr (1'b0),
    .o_rgb      (vout_data_pinfo2),
    .o_cover    (),
    .o_in_band  (),
    .o_clr_busy (pinfo_clr_busy2)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

ui_ctrl #(
    .CLK_FREQ_HZ (50_000_000),
    .DEBOUNCE_MS (20),
    .LONG_MS     (1000)
) u_ui_ctrl (
    .clk              (sd_card_clk),
    .rst              (rst_all),

    .i_sw_sel         (sw[1:0]),
    .i_sw_disp        (sw[2]),

    .i_key_cfg        (key1 | boot_logo),
    .i_key_auto       (key2 | boot_logo),
    .i_disp_pending   (dbg_next_req_pending),
    .i_logo_mode      (gif_phase),
    .i_gif_load       (gif_load),
    .i_gif_br         (gif_br),
    .i_gif_ct         (gif_ct),
    .i_gif_dir        (gif_dir),
    .i_gif_vol        (gif_vol),
    .i_gif_sub        (gif_sub),
    .i_gif_ts         (gif_ts),
    .i_gif_wave       (gif_wave),
    .i_gif_save_init  (gif_save_init),
    .i_gif_save_load  (gif_save_load),

    .cfg_cycle_frames (cfg_cycle_frames),
    .cfg_disp_mode    (cfg_disp_mode),
    .cfg_osd_en       (cfg_osd_en),
    .cfg_av_link      (cfg_av_link),
    .cfg_subtitle_en  (cfg_subtitle_en),
    .cfg_layer_order  (cfg_layer_order),
    .cfg_scroll_dir   (cfg_scroll_dir),
    .cfg_scope        (cfg_scope),
    .i_rest_en        (st_rec_ok),
    .i_rest_swrev     (st_rest_sw),
    .i_rest_scope     (st_rest_scope),
    .i_rest_sub       (st_rest_sub),
    .i_rest_trans     (st_rest_trans),
    .i_rest_wave      (st_rest_wave),
    .i_rest_ts        (st_rest_ts),
    .i_rest_set       (st_rest_set_eff),
    .i_sw_defaults    (st_sw_defaults),
    .i_key3_long      (key3_long_sc),
    .i_key3_short     (key3_short_sc),
    .cfg_set_saved    (cfg_set_saved),
    .o_menu_visible   (menu_visible),
    .i_set_bmp        (mc_dir_bmp),
    .o_imgline_visible(imgline_visible),
    .o_set_confirm    (set_confirm_evt),
    .i_rest_save_en   (rest_save_sw_eff),
    .i_rest_enable    (rest_save_eff),
    .i_rest_save_all  (sw_seen ? cfg_save_all : st_save_all_cur),
    .cfg_save_all     (cfg_save_all),
    .cfg_state_en     (st_en),
    .cfg_sw_dir       (cfg_sw_dir),
    .cfg_ts_en        (cfg_ts_en),
    .i_seed_en        (pp_seed_en & ~logo_phase),
    .i_seed_br        (pp_seed_br),
    .i_seed_ct        (pp_seed_ct),
    .i_seed_dir       (pp_seed_dir),
    .i_seed_vol       (pp_seed_vol),
    .o_adj_dir_evt    (pp_dir_evt),
    .o_adj_br_evt     (pp_br_evt),
    .o_adj_ct_evt     (pp_ct_evt),
    .o_adj_vol_evt    (pp_vol_evt),
    .cfg_bright       (cfg_bright),
    .cfg_contrast     (cfg_contrast),
    .cfg_volume       (cfg_volume),
    .cfg_menu_sel     (cfg_menu_sel),
    .cfg_item_val     (cfg_item_val),
    .cfg_cycle_sel    (cfg_cycle_sel),
    .cfg_cycle_trim   (cfg_cycle_trim),

    .o_next_short     (k2_short_sc),
    .o_cfg_mode       (cfg_mode),
    .o_auto_en        (auto_en),
    .o_key_next_synth (key_next_synth),
    .o_gif_save_en    (gif_save_en),
    .o_gif_save_toggle(gif_save_toggle)
);

reg cfg_scope_d, cfg_sw_d, st_en_d, auto_en_d, sub_d, ts_d, sa_d, wave_d, trans_d;
reg [4:0] img_d3;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        cfg_scope_d <= 1'b0; cfg_sw_d <= 1'b0; st_en_d <= 1'b0; auto_en_d <= 1'b0;
        sub_d <= 1'b0; ts_d <= 1'b0; sa_d <= 1'b1; wave_d <= 1'b1; trans_d <= 1'b1; img_d3 <= 5'd0;
    end else begin
        cfg_scope_d <= cfg_scope; cfg_sw_d <= cfg_sw_dir; st_en_d <= st_en;
        auto_en_d   <= auto_en;   img_d3   <= img_idx;
        sub_d       <= cfg_subtitle_en;  ts_d <= cfg_ts_en;
        sa_d        <= cfg_save_all;
        trans_d     <= cfg_disp_mode;
        wave_d      <= cfg_osd_en;
    end
end
wire scope_evt    = cfg_scope  ^ cfg_scope_d;
wire sw_evt       = cfg_sw_dir ^ cfg_sw_d;
wire save_evt     = st_en      ^ st_en_d;
wire sub_evt      = cfg_subtitle_en ^ sub_d;
wire ts_evt       = cfg_ts_en       ^ ts_d;
wire wave_evt     = cfg_osd_en      ^ wave_d;
wire trans_evt    = cfg_disp_mode   ^ trans_d;
wire sa_evt       = cfg_save_all ^ sa_d;
wire img_evt      = (img_idx != img_d3) && !auto_en;
wire auto_off_evt = auto_en_d && !auto_en;
wire res_change   = pp_br_evt | pp_ct_evt | pp_dir_evt
                  | pp_vol_evt | sub_evt | ts_evt | wave_evt | trans_evt
                  | scope_evt | sw_evt | save_evt | sa_evt
                  | img_evt | auto_off_evt;
assign st_change  = (gif_phase & gif_save_en & gif_edit) | (~logo_phase & res_change);

assign gif_edit = pp_br_evt | pp_ct_evt | pp_dir_evt | pp_vol_evt
              | sub_evt | ts_evt | wave_evt;
gif_cfg u_gif_cfg (
    .clk        (sd_card_clk),
    .rst_all    (rst_all),
    .rst_n      (rst_n),
    .i_sel      (logo_sel),
    .i_logo_mode(gif_phase),
    .i_br       (cfg_bright),
    .i_ct       (cfg_contrast),
    .i_dir      (cfg_scroll_dir),
    .i_vol      (cfg_volume),
    .i_sub      (cfg_subtitle_en),
    .i_ts       (cfg_ts_en),
    .i_wave     (cfg_osd_en),
    .i_edit     (gif_edit),
    .i_save_strobe(1'b0),
    .i_rest_vld (st_rx_vld),
    .i_rest_idx (st_rx_idx),
    .i_rest_byte(st_rx_byte),
    .o_tbl      (gif_tbl),
    .o_last_sel (gif_last_sel),
    .o_valid    (gif_valid),
    .o_rest_sel (gif_rest_sel),
    .o_save_en_rest(gif_save_init),
    .o_save_en_load(gif_save_load),
    .o_rest_commit(gif_rest_commit),
    .o_br       (gif_br),
    .o_ct       (gif_ct),
    .o_dir      (gif_dir),
    .o_vol      (gif_vol),
    .o_sub      (gif_sub),
    .o_ts       (gif_ts),
    .o_wave     (gif_wave)
);

reg sw_req_r;
wire res_scan_bad = st_boot_done && mc_scan_done && !logo_phase
                    && ((mc_err_code != 4'hA) || (mc_bmp_cnt == 16'd0));
reg  boot_retry_used;
wire boot_retry_fire = res_scan_bad && !boot_retry_used && !restart_req;
always @(posedge sd_card_clk or negedge rst_n) begin
    if (!rst_n) boot_retry_used <= 1'b0;
    else if (boot_retry_fire) boot_retry_used <= 1'b1;
end

always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        sw_req_r  <= 1'b0;
        sw_seen   <= 1'b0;
        sw_rest_seen <= 1'b0;
        sw_bad    <= 1'b0;
        sw_target <= 3'd0;
        restart_req <= 1'b0;
        gif_sw_pending <= 1'b0; gif_sw_forced <= 1'b0; gif_sw_to <= 26'd0;
    end else begin
        sw_req_r <= set_confirm_evt;
        if (set_confirm_evt) begin
            sw_seen   <= 1'b1;
            sw_rest_seen <= 1'b0;
            sw_target <= cfg_set_saved;
            sw_bad    <= 1'b0;
        end
        if (sw_seen && (st_rec_ok || st_rec_bad)) sw_rest_seen <= 1'b1;
        if (sw_seen && st_rec_bad) sw_bad <= 1'b1;
        if (st_switch_done) restart_req <= 1'b1;
        if (logo_done)      restart_req <= 1'b1;
        if (sw3_enter)      restart_req <= 1'b1;
        if (sw3_exit)       restart_req <= 1'b1;
        if (gif_sw_evt && gif_save_en) begin
            gif_sw_pending <= 1'b1;
            gif_sw_forced  <= 1'b0;
            gif_sw_to      <= 26'd50_000_000;
        end else if (gif_sw_evt) begin
            restart_req <= 1'b1;
        end
        if (gif_sw_pending) begin
            if (gif_sw_to != 0) gif_sw_to <= gif_sw_to - 26'd1;
            if (!gif_sw_forced) begin
                if (!st_busy) gif_sw_forced <= 1'b1;
            end else if (fl_wr_done) begin
                gif_sw_pending <= 1'b0;
                restart_req    <= 1'b1;
            end
            if (gif_sw_to == 26'd1) begin
                gif_sw_pending <= 1'b0;
                restart_req    <= 1'b1;
            end
        end
        if (boot_retry_fire) restart_req <= 1'b1;
    end
end
assign st_switch_req = sw_req_r;
assign st_switch_to  = sw_target;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [1:0] disp_sel_now;
wire       trans_en_w      = cfg_disp_mode && ~logo_v1 && (disp_buf_idx != disp_sel_now);
wire [1:0] trans_old_sel_w = disp_sel_now;

wire        dbg_trans_busy;
wire [9:0]  dbg_trans_boundary;
wire        dbg_trans_done;

frame_store #(
    .ADDR_BITS        (ADDR_BITS),
    .FRAME_WIDTH      (`V2_H_ACTIVE),
    .FRAME_HEIGHT     (`V2_V_ACTIVE)
) frame_store_m0(
    .rst               (rst_all),
    .mem_clk           (ext_mem_clk),
    .Sdr_init_done     (Sdr_init_done),
    .Sdr_init_ref_vld  (Sdr_init_ref_vld),
    .Sdr_busy          (Sdr_busy),
    .Sdr_rd_en         (Sdr_rd_en),
    .Sdr_rd_dout       (Sdr_rd_dout),

    .App_rd_en         (App_rd_en),
    .App_rd_addr       (App_rd_addr),
    .App_wr_en         (App_wr_en),
    .App_wr_addr       (App_wr_addr),
    .App_wr_din        (App_wr_din),
    .App_wr_dm         (App_wr_dm),

    .write_clk         (sd_card_clk),
    .write_req         (sd_card_write_req),
    .write_req_ack     (sd_card_write_req_ack),
    .write_finish      (frame_write_finish),
    .write_en          (sd_card_write_en),
    .write_data        (sd_card_write_data),
    .write_buf_sel     (write_buf_idx),
    .i_wr_vflip        (ld_vflip),
    .write_len         (FRAME_PIXELS[20:0]),
    .o_wr_used         (dbg_wr_used),
    .o_write_cnt       (dbg_write_cnt),

    .read_clk          (video_clk),
    .read_req          (video_read_req),
    .read_req_ack      (video_read_req_ack),
    .read_finish       (),
    .read_en           (video_read_en),
    .read_data         (video_read_data),
    .read_buf_sel      (disp_buf_idx),
    .read_len          (FRAME_PIXELS[20:0]),
    .o_rdusedw         (dbg_rdusedw),
    .o_app_rd_busy     (dbg_app_rd_busy),
    .o_wr_busy         (),

    .o_disp_sel        (disp_sel_now),
    .i_trans_en        (trans_en_w),
    .i_trans_old_sel   (trans_old_sel_w),
    .o_trans_busy      (dbg_trans_busy),
    .o_trans_boundary  (dbg_trans_boundary),
    .o_trans_done_pulse(dbg_trans_done)
);
sdram U3(
    .Clk               (ext_mem_clk),
    .Clk_sft           (ext_mem_clk_sft),
    .Rst               (rst_all),
    .Sdr_init_done     (Sdr_init_done),
    .Sdr_init_ref_vld  (Sdr_init_ref_vld),
    .Sdr_busy          (Sdr_busy),
    .App_wr_en         (App_wr_en),
    .App_wr_addr       (App_wr_addr),
    .App_wr_dm         (App_wr_dm),
    .App_wr_din        (App_wr_din),
    .App_rd_en         (App_rd_en),
    .App_rd_addr       (App_rd_addr),
    .Sdr_rd_en         (Sdr_rd_en),
    .Sdr_rd_dout       (Sdr_rd_dout)
);

wire        wav_valid;
wire [23:0] wav_left;
wire [23:0] wav_right;
wire        vol_valid;
wire [23:0] vol_left;
wire [23:0] vol_right;
wire        src_tick;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg  [5:0]  au_wav_item [0:31];
integer     au_i;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) begin
        pair_building <= 1'b0;
        aud_seen      <= 1'b0;
        pair_done     <= 1'b0;
        pair_i        <= 6'd0;
        pair_ph       <= 2'd0;
        pair_bmp_sel  <= 5'd0;
        pair_rd_sel   <= 5'd0;
        for (au_i = 0; au_i < 32; au_i = au_i + 1) au_wav_item[au_i] <= 6'h3F;
    end else if (!pair_done) begin
        if (!pair_building) begin
            if (aud_list_busy) aud_seen <= 1'b1;
            if (mc_scan_done && (aud_seen && !aud_list_busy || (mc_item_cnt == 16'd0))) begin
                pair_building <= 1'b1;
                pair_i        <= 6'd0;
                pair_ph       <= 2'd0;
            end
        end else begin
            case (pair_ph)
            2'd0: begin pair_bmp_sel <= pair_i[4:0];  pair_ph <= 2'd1; end
            2'd1: begin pair_rd_sel  <= mc_bmp_item;  pair_ph <= 2'd2; end
            default: begin
                au_wav_item[pair_i[4:0]] <= mc_rd_pair;
                if (pair_i == 6'd31) begin
                    pair_building <= 1'b0;
                    pair_done     <= 1'b1;
                end else begin
                    pair_i  <= pair_i + 6'd1;
                    pair_ph <= 2'd0;
                end
            end
            endcase
        end
    end
end
reg  [5:0]  au_wav_sel;
always @(posedge sd_card_clk or posedge rst_all) begin
    if (rst_all) au_wav_sel <= 6'h3F;
    else         au_wav_sel <= au_wav_item[img_idx];
end

wav_player u_wav_player (
    .clk          (video_clk),
    .rst          (rst_all),
    .i_tick       (src_tick),
    .i_play       (1'b1),
    .o_valid      (wav_valid),
    .o_left       (wav_left),
    .o_right      (wav_right),

    .i_av_link    (cfg_av_link),
    .i_sel_valid  (display_valid),

    .i_sel_item   (au_wav_sel),

    .sd_clk       (sd_card_clk),
    .rst_sd       (rst_all),

    .i_scan_done  (mc_scan_done),
    .i_rd_cnt     (mc_item_cnt[5:0]),
    .o_rd_idx     (aud_rd_idx),
    .i_rd_clus    (mc_rd_clus),
    .i_rd_size    (mc_rd_size),
    .i_rd_iswav   (mc_rd_iswav),
    .i_rd_pair    (mc_rd_pair),
    .o_list_busy  (aud_list_busy),
    .o_wav_cnt    (aud_wav_cnt),

    .i_data_sec   (mc_data_sec),
    .i_fat_sec0   (mc_fat_sec0),
    .i_spc        (mc_spc),
    .o_sec_read   (aud_sec_read),
    .o_sec_addr   (aud_sec_addr),
    .i_sec_data_valid (aud_sec_data_valid_g),
    .i_sec_data   (mc_sec_data),
    .i_sec_end    (aud_sec_read_end_g),

    .o_underrun   (),
    .o_fill       (),
    .o_state_code (),
    .o_hdr_state  (),
    .o_hdr_bad    (),
    .o_cur_idx    (),
    .o_rate_code  (),
    .o_sec_fail   ()
);

audio_vol u_audio_vol(
    .clk      (video_clk),
    .rst      (rst_all),
    .i_valid  (wav_valid),
    .i_left   (wav_left),
    .i_right  (wav_right),
    .i_gain   (adj_vol_s1),             // 0..7 → (n+1)/8
    .o_valid  (vol_valid),
    .o_left   (vol_left),
    .o_right  (vol_right)
);

audio_led u_audio_led (
    .clk      (video_clk),
    .rst      (rst_all),
    .i_valid  (vol_valid),
    .i_left   (vol_left),
    .i_right  (vol_right),
    .o_level  (aud_level_v)
);

always @(posedge clk or posedge rst_all) begin
    if (rst_all) {aud_lev_s1, aud_lev_s0} <= 4'b0000;
    else         {aud_lev_s1, aud_lev_s0} <= {aud_lev_s0, aud_level_v};
end

audio_top u_audio_top(
    .I_pix_clk      (video_clk),
    .I_rst          (rst_all),

    .I_src_valid    (vol_valid),
    .I_src_left     (vol_left),
    .I_src_right    (vol_right),

    .O_audio_valid  (audio_valid),
    .O_left         (audio_left_data),
    .O_right        (audio_right_data),
    .O_acr_valid    (acr_valid),
    .O_acr_cts      (acr_cts),
    .O_acr_n        (acr_n),
    .O_cts_anomaly  (audio_cts_anomaly),
    .O_src_tick     (src_tick)
);

video_rgb_to_axis_640x480 u_video_rgb_to_axis_640x480(
    .I_clk         (video_clk),
    .I_rst         (rst_all),
    .I_vs          (vs),
    .I_de          (de),
    .I_rgb         (vout_data_pinfo2),
    .O_video_user  (axis_s_user),
    .O_video_valid (axis_s_valid),
    .O_video_last  (axis_s_last),
    .O_video_data  (axis_s_data)
);

startup_pulse #(
    .CNT_MAX(20'd100000)
) u_startup_pulse (
    .I_clk   (video_clk),
    .I_rst   (rst_all),
    .O_pulse (edid_trig)
);

hdmi_1_4b_transmitter_core_wrapper #(
    .DEVICE                 ( "EG"       ),
    .HTOTAL                 ( `V2_H_TOTAL ),
    .HSA                    ( `V2_H_SYNC  ),
    .HFP                    ( `V2_H_FP    ),
    .HBP                    ( `V2_H_BP    ),
    .HACTIVE                ( `V2_H_ACTIVE),
    .VTOTAL                 ( `V2_V_TOTAL ),
    .VSA                    ( `V2_V_SYNC  ),
    .VFP                    ( `V2_V_FP    ),
    .VBP                    ( `V2_V_BP    ),
    .VACTIVE                ( `V2_V_ACTIVE),
    .VIDEO_VIC              ( 1          ),
    .VIDEO_TPG              ( "Disable"  ),
    .VIDEO_FORMAT           ( "RGB"      ),
    .AUDIO_SAMPLE_RATE      ( "48K"      ),
    .IIC_SCL_DIV            ( 250        )
) u_hdmi_1_4b_transmitter_core_wrapper(
    .I_pixel_clk        (video_clk),
    .I_rst              (rst_all),
    .I_edid_read_trig   (edid_trig),
    .O_edid_read_valid  (edid_valid),
    .O_edid_read_data   (edid_data),

    .I_axis_s_user      (axis_s_user),
    .I_axis_s_valid     (axis_s_valid),
    .I_axis_s_last      (axis_s_last),
    .I_axis_s_data      (axis_s_data),
    .O_axis_s_ready     (axis_s_ready),

    .I_audio_valid      (audio_valid),
    .I_audio_left_data  (audio_left_data),
    .I_audio_right_data (audio_right_data),
    .I_acr_valid        (acr_valid),
    .I_acr_cts          (acr_cts),
    .I_acr_n            (acr_n),

    .O_video_locked     (video_locked),
    .O_ddc_scl          (HDMI_DDC_SCL),
    .IO_ddc_sda         (HDMI_DDC_SDA),

    .O_ch0_tmds_data    (tmds_ch0_data),
    .O_ch1_tmds_data    (tmds_ch1_data),
    .O_ch2_tmds_data    (tmds_ch2_data),
    .O_clk_tmds_data    (tmds_clk_data)
);

hdmi_phy_wrapper #(
    .DEVICE ( "EG" )
) u_hdmi2phy_wrapper(
    .I_pixel_clk        (video_clk),
    .I_serial_clk       (hdmi_5x_clk),
    .I_rst              (rst_all_reg),
    .I_tmds_channel_0   (tmds_ch0_data),
    .I_tmds_channel_1   (tmds_ch1_data),
    .I_tmds_channel_2   (tmds_ch2_data),
    .I_tmds_channel_clk (tmds_clk_data),
    .O_tmds_ch0_p       (HDMI_D0_P),
    .O_tmds_ch1_p       (HDMI_D1_P),
    .O_tmds_ch2_p       (HDMI_D2_P),
    .O_tmds_clk_p       (HDMI_CLK_P)
);

endmodule
