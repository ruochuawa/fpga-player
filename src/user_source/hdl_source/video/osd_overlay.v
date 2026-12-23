`include "../user_source/hdl_source/params/display_params.vh"

module osd_overlay #(
    parameter PANEL_W = `V2_H_ACTIVE,
    parameter PANEL_H = `V2_V_ACTIVE,
    parameter COLS    = `V2_OSD_COLS,
    parameter BAND_H  = `V2_OSD_BAND_H
)(
    input  wire        clk,             // video_clk
    input  wire        rst,             // = rst_all

    input  wire        i_de,
    input  wire        i_vs,
    input  wire [23:0] i_rgb,           // = vout_data
    input  wire        i_en,

    input  wire        i_src,
    input  wire [1:0]  i_gear,          // cfg_cycle_sel
    input  wire        i_mode,          // cfg_disp_mode
    input  wire [4:0]  i_img,           // img_idx
    input  wire [3:0]  i_adj_item,
    input  wire [2:0]  i_adj_val,

    input  wire        i_audio_valid,
    input  wire [23:0] i_audio_l,

    output wire [23:0] o_rgb,           // = vout_data_osd
    output wire        o_front_buf,
    output wire        o_cover
);

wire        we_w, we_i;
wire [8:0]  wc_w, wc_i;
wire [7:0]  wh_w, wh_i;

osd_wave #(.COLS(COLS), .BAND_H(BAND_H)) u_wave (
    .clk(clk), .rst(rst),
    .i_vs(i_vs), .i_audio_valid(i_audio_valid), .i_audio_l(i_audio_l),
    .o_wr_en(we_w), .o_wr_col(wc_w), .o_wr_h(wh_w)
);

osd_info #(.COLS(COLS), .BAND_H(BAND_H)) u_info (
    .clk(clk), .rst(rst), .i_vs(i_vs),
    .i_gear(i_gear), .i_mode(i_mode), .i_img(i_img),
    .i_item(i_adj_item), .i_val(i_adj_val),
    .o_wr_en(we_i), .o_wr_col(wc_i), .o_wr_h(wh_i)
);

wire        wr_en  = i_src ? we_i : we_w;
wire [8:0]  wr_col = i_src ? wc_i : wc_w;
wire [7:0]  wr_h   = i_src ? wh_i : wh_w;

osd_layer #(.PANEL_W(PANEL_W), .PANEL_H(PANEL_H)) u_layer (
    .clk(clk), .rst(rst),
    .i_de(i_de), .i_vs(i_vs), .i_rgb(i_rgb), .i_en(i_en),
    .i_wr_en(wr_en), .i_wr_col(wr_col), .i_wr_h(wr_h),
    .o_rgb(o_rgb), .o_front_buf(o_front_buf), .o_cover(o_cover)
);

endmodule
