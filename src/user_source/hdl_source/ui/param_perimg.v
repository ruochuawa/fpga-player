`include "../user_source/hdl_source/params/display_params.vh"

module param_perimg #(
    parameter NIMG = 32
)(
    input  wire                 clk,
    input  wire                 rst,        // = rst_all

    input  wire [4:0]           i_img_idx,
    input  wire                 i_cfg_mode,
    input  wire [3:0]           i_menu_sel,
    input  wire                 i_scope,
    input  wire                 i_logo_mode,
    input  wire signed [2:0]    i_br_in,
    input  wire [2:0]           i_ct_in,
    input  wire                 i_dir_in,
    input  wire [2:0]           i_vol_in,

    input  wire                 i_br_evt,
    input  wire                 i_ct_evt,
    input  wire                 i_dir_evt,
    input  wire                 i_vol_evt,

    input  wire [4:0]           i_dump_idx,
    output wire signed [2:0]    o_dump_br,
    output wire [2:0]           o_dump_ct,
    output wire                 o_dump_dir,
    output wire                 o_dump_br_ovr,
    output wire                 o_dump_ct_ovr,
    output wire                 o_dump_dir_ovr,
    output wire signed [2:0]    o_dump_g_br,
    output wire [2:0]           o_dump_g_ct,
    output wire                 o_dump_g_dir,
    output wire [2:0]           o_dump_vol,
    output wire                 o_dump_vol_ovr,
    output wire [2:0]           o_dump_g_vol,

    input  wire [7:0]           i_rest_idx,
    input  wire                 i_rest_vld,
    input  wire [7:0]           i_rest_byte,
    input  wire                 i_rest_commit,
    input  wire                 i_rest_scope,
    input  wire                 i_rest_clear,

    output wire signed [2:0]    o_br,
    output wire [2:0]           o_ct,
    output wire                 o_dir,      // → marquee_gen.i_dir
    output wire [2:0]           o_vol,

    output wire                 o_seed_en,
    output wire signed [2:0]    o_seed_br,
    output wire [2:0]           o_seed_ct,
    output wire                 o_seed_dir,
    output wire [2:0]           o_seed_vol
);

localparam [1:0] MENU_DIR = 2'd0,
                 MENU_BR  = 2'd1,
                 MENU_CT  = 2'd2;
localparam [1:0] MENU_VOL = 2'd3;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg signed [2:0] br_tbl  [0:NIMG-1];
reg        [2:0] ct_tbl  [0:NIMG-1];
reg              dir_tbl [0:NIMG-1];
reg        [2:0] vol_tbl [0:NIMG-1];
reg              br_ovr  [0:NIMG-1];
reg              ct_ovr  [0:NIMG-1];
reg              dir_ovr [0:NIMG-1];
reg              vol_ovr [0:NIMG-1];

reg signed [2:0] g_br;
reg        [2:0] g_ct;
reg              g_dir;
reg        [2:0] g_vol;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [4:0] img_d;
always @(posedge clk or posedge rst) begin
    if (rst) img_d <= 5'd0;
    else     img_d <= i_img_idx;
end
wire img_chg = (i_img_idx != img_d);

reg cfg_d;
always @(posedge clk or posedge rst) begin
    if (rst) cfg_d <= 1'b0;
    else     cfg_d <= i_cfg_mode;
end
wire cfg_enter = i_cfg_mode & ~cfg_d;

reg scope_d;
always @(posedge clk or posedge rst) begin
    if (rst) scope_d <= 1'b0;
    else if (i_rest_commit) scope_d <= i_rest_scope;
    else     scope_d <= i_scope;
end
wire scope_rise = i_scope & ~scope_d;

reg scope_rise_r;
always @(posedge clk or posedge rst) begin
    if (rst) scope_rise_r <= 1'b0;
    else     scope_rise_r <= scope_rise;
end

wire seed_any = img_chg | cfg_enter | scope_rise_r;

assign o_seed_en  = seed_any;
assign o_seed_br  = o_br;
assign o_seed_ct  = o_ct;
assign o_seed_dir = o_dir;
assign o_seed_vol = o_vol;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire br_evt  = i_cfg_mode && (i_menu_sel == MENU_BR)  && i_br_evt;
wire ct_evt  = i_cfg_mode && (i_menu_sel == MENU_CT)  && i_ct_evt;
wire dir_evt = i_cfg_mode && (i_menu_sel == MENU_DIR) && i_dir_evt;
wire vol_evt = i_cfg_mode && (i_menu_sel == MENU_VOL) && i_vol_evt;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [4:0] rest_img = (i_rest_idx[7:1]) - 5'd1;      // (idx-2)>>1
wire       rest_is_val = i_rest_vld && (i_rest_idx >= 8'd3)
                         && (i_rest_idx < 8'd66) && i_rest_idx[0];

always @(posedge clk)
    if (br_evt  && !i_scope && !i_logo_mode)          br_tbl[i_img_idx]  <= i_br_in;
    else if (rest_is_val)                             br_tbl[rest_img]   <= i_rest_byte[7:5];

always @(posedge clk)
    if (ct_evt  && !i_scope && !i_logo_mode)          ct_tbl[i_img_idx]  <= i_ct_in;
    else if (rest_is_val)                             ct_tbl[rest_img]   <= i_rest_byte[4:2];

always @(posedge clk)
    if (dir_evt && !i_scope && !i_logo_mode)          dir_tbl[i_img_idx] <= i_dir_in;
    else if (rest_is_val)                             dir_tbl[rest_img]  <= i_rest_byte[1];

wire [4:0] rest_vol_img = i_rest_idx - 8'd67;
wire       rest_vol_val = i_rest_vld && (i_rest_idx >= 8'd67) && (i_rest_idx < 8'd99);
always @(posedge clk)
    if (vol_evt && !i_scope && !i_logo_mode)          vol_tbl[i_img_idx]  <= i_vol_in;
    else if (rest_vol_val)                            vol_tbl[rest_vol_img] <= i_rest_byte[2:0];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
integer k;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        g_br  <= `V2_ADJ_BR_DFLT;
        g_ct  <= `V2_ADJ_CT_DFLT;
        g_dir <= 1'b0;
        g_vol <= `V2_VOL_DFLT;
        for (k = 0; k < NIMG; k = k + 1) begin
            br_ovr[k] <= 1'b0; ct_ovr[k] <= 1'b0; dir_ovr[k] <= 1'b0; vol_ovr[k] <= 1'b0;
        end
    end else if (i_rest_clear) begin
        g_br  <= `V2_ADJ_BR_DFLT;
        g_ct  <= `V2_ADJ_CT_DFLT;
        g_dir <= 1'b0;
        g_vol <= `V2_VOL_DFLT;
        for (k = 0; k < NIMG; k = k + 1) begin
            br_ovr[k] <= 1'b0; ct_ovr[k] <= 1'b0; dir_ovr[k] <= 1'b0; vol_ovr[k] <= 1'b0;
        end
    end else if (scope_rise) begin
        g_br  <= `V2_ADJ_BR_DFLT;
        g_ct  <= `V2_ADJ_CT_DFLT;
        g_dir <= 1'b0;
        g_vol <= `V2_VOL_DFLT;
        for (k = 0; k < NIMG; k = k + 1) begin
            br_ovr[k] <= 1'b0; ct_ovr[k] <= 1'b0; dir_ovr[k] <= 1'b0; vol_ovr[k] <= 1'b0;
        end
    end else if (i_rest_vld && (i_rest_idx == 8'd1)) begin
        g_br  <= i_rest_byte[7:5];
        g_ct  <= i_rest_byte[4:2];
        g_dir <= i_rest_byte[1];
    end else if (i_rest_vld && (i_rest_idx >= 8'd2) && (i_rest_idx < 8'd66) && !i_rest_idx[0]) begin
        br_ovr[rest_img]  <= i_rest_byte[7];
        ct_ovr[rest_img]  <= i_rest_byte[6];
        dir_ovr[rest_img] <= i_rest_byte[5];
    end else if (i_rest_vld && (i_rest_idx >= 8'd67) && (i_rest_idx < 8'd99)) begin
        vol_ovr[rest_vol_img] <= i_rest_byte[3];
    end else if (i_rest_vld && (i_rest_idx == 8'd99)) begin
        g_vol <= i_rest_byte[2:0];
    end else begin
        if (br_evt) begin
            if (i_scope || i_logo_mode) g_br <= i_br_in;
            else                        br_ovr[i_img_idx] <= 1'b1;
        end
        if (ct_evt) begin
            if (i_scope || i_logo_mode) g_ct <= i_ct_in;
            else                        ct_ovr[i_img_idx] <= 1'b1;
        end
        if (dir_evt) begin
            if (i_scope || i_logo_mode) g_dir <= i_dir_in;
            else                        dir_ovr[i_img_idx] <= 1'b1;
        end
        if (vol_evt) begin
            if (i_scope || i_logo_mode) g_vol <= i_vol_in;
            else                        vol_ovr[i_img_idx] <= 1'b1;
        end
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
assign o_br  = (!i_logo_mode && br_ovr[i_img_idx])  ? br_tbl[i_img_idx]  : g_br;
assign o_ct  = (!i_logo_mode && ct_ovr[i_img_idx])  ? ct_tbl[i_img_idx]  : g_ct;
assign o_dir = (!i_logo_mode && dir_ovr[i_img_idx]) ? dir_tbl[i_img_idx] : g_dir;
assign o_vol = (!i_logo_mode && vol_ovr[i_img_idx]) ? vol_tbl[i_img_idx] : g_vol;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
assign o_dump_br      = br_tbl[i_dump_idx];
assign o_dump_ct      = ct_tbl[i_dump_idx];
assign o_dump_dir     = dir_tbl[i_dump_idx];
assign o_dump_br_ovr  = br_ovr[i_dump_idx];
assign o_dump_ct_ovr  = ct_ovr[i_dump_idx];
assign o_dump_dir_ovr = dir_ovr[i_dump_idx];
assign o_dump_g_br    = g_br;
assign o_dump_g_ct    = g_ct;
assign o_dump_g_dir   = g_dir;
assign o_dump_vol     = vol_tbl[i_dump_idx];
assign o_dump_vol_ovr = vol_ovr[i_dump_idx];
assign o_dump_g_vol   = g_vol;

endmodule
