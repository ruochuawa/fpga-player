module board_status #(
    parameter BUZZER_DIV_HALF = 25000,
    parameter BUZZER_WIN      = 1000,
    parameter BUZZER_ON       = 200,
    parameter BUZZER_ACT_BIT  = 23
)(
    input               clk,
    input               rst_n,

    input      [3:0]    i_audio_level,      // {LED4..LED1}
    input               i_audio_valid,
    input      [3:0]    i_state_code,
    input      [3:0]    i_fail_code,
    input      [3:0]    i_sel6,             // {hdr_bad_seen, 1'b0, img_idx[1:0]}
    input      [3:0]    i_flag_nibble,      // {display_valid, load_busy, app_rd_busy, bmp_ready}
    input      [15:0]   i_dbg_cnt16,

    input      [3:0]    i_page,
    input      [15:0]   i_bmp_cnt,
    input      [15:0]   i_wav_cnt,
    input      [15:0]   i_pair_cnt,
    input      [15:0]   i_item_cnt,

    input               i_cfg_mode,
    input               i_cfg_subtitle_en,
    input      [1:0]    i_cfg_cycle_sel,
    input      [7:0]    i_cfg_cycle_trim,
    input      [19:0]   i_cfg_cycle_frames,

    output     [3:0]    o_led,
    output              o_buzzer,
    output     [7:0]    seg_sel,
    output     [7:0]    seg_data
);

assign o_led = i_audio_level;

assign o_buzzer = 1'b1;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

wire [3:0] p0_d0 = i_flag_nibble;
wire [3:0] p0_d1 = i_dbg_cnt16[15:12];
wire [3:0] p0_d2 = i_dbg_cnt16[11:8];
wire [3:0] p0_d3 = i_dbg_cnt16[7:4];
wire [3:0] p0_d4 = i_dbg_cnt16[3:0];
wire [3:0] p0_d5 = i_fail_code;
wire [3:0] p0_d6 = i_sel6;

wire [27:0] p1_val = {i_bmp_cnt[7:0], i_wav_cnt[7:0], i_item_cnt[7:0], i_pair_cnt[3:0]};

wire [3:0] p2_d0 = {2'd0, i_cfg_subtitle_en, i_cfg_mode};
wire [3:0] p2_d1 = {2'd0, i_cfg_cycle_sel};
wire [3:0] p2_d2 = i_cfg_cycle_trim[7:4];
wire [3:0] p2_d3 = i_cfg_cycle_trim[3:0];
wire [3:0] p2_d4 = i_cfg_cycle_frames[11:8];
wire [3:0] p2_d5 = i_cfg_cycle_frames[7:4];
wire [3:0] p2_d6 = i_cfg_cycle_frames[3:0];

wire [3:0] dig_0 = (i_page == 4'd1) ? p1_val[27:24] : (i_page == 4'd2) ? p2_d0 : p0_d0;
wire [3:0] dig_1 = (i_page == 4'd1) ? p1_val[23:20] : (i_page == 4'd2) ? p2_d1 : p0_d1;
wire [3:0] dig_2 = (i_page == 4'd1) ? p1_val[19:16] : (i_page == 4'd2) ? p2_d2 : p0_d2;
wire [3:0] dig_3 = (i_page == 4'd1) ? p1_val[15:12] : (i_page == 4'd2) ? p2_d3 : p0_d3;
wire [3:0] dig_4 = (i_page == 4'd1) ? p1_val[11:8]  : (i_page == 4'd2) ? p2_d4 : p0_d4;
wire [3:0] dig_5 = (i_page == 4'd1) ? p1_val[7:4]   : (i_page == 4'd2) ? p2_d5 : p0_d5;
wire [3:0] dig_6 = (i_page == 4'd1) ? p1_val[3:0]   : (i_page == 4'd2) ? p2_d6 : p0_d6;

wire [3:0] dig_7 = i_state_code;

wire [6:0] seg_0, seg_1, seg_2, seg_3, seg_4, seg_5, seg_6, seg_7;

seg_decoder u_seg_dec_0(.bin_data(dig_0), .seg_data(seg_0));
seg_decoder u_seg_dec_1(.bin_data(dig_1), .seg_data(seg_1));
seg_decoder u_seg_dec_2(.bin_data(dig_2), .seg_data(seg_2));
seg_decoder u_seg_dec_3(.bin_data(dig_3), .seg_data(seg_3));
seg_decoder u_seg_dec_4(.bin_data(dig_4), .seg_data(seg_4));
seg_decoder u_seg_dec_5(.bin_data(dig_5), .seg_data(seg_5));
seg_decoder u_seg_dec_6(.bin_data(dig_6), .seg_data(seg_6));
seg_decoder u_seg_dec_7(.bin_data(dig_7), .seg_data(seg_7));

seg_scan u_seg_scan_8(
    .clk        (clk),
    .rst_n      (rst_n),
    .seg_sel    (seg_sel),
    .seg_data   (seg_data),
    .seg_data_0 ({1'b1, seg_0}),
    .seg_data_1 ({1'b1, seg_1}),
    .seg_data_2 ({1'b1, seg_2}),
    .seg_data_3 ({1'b1, seg_3}),
    .seg_data_4 ({1'b1, seg_4}),
    .seg_data_5 ({1'b1, seg_5}),
    .seg_data_6 ({1'b1, seg_6}),
    .seg_data_7 ({1'b1, seg_7})
);

endmodule
