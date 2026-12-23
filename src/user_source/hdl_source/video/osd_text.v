`include "../user_source/hdl_source/params/display_params.vh"

module osd_text #(
    parameter PANEL_W   = `V2_H_ACTIVE,          // 640
    parameter PANEL_H   = `V2_V_ACTIVE,          // 480
    parameter MAX_CH    = `V2_M9_MAX_CH,         // 64
    parameter CELL_W    = `V2_M9_CELL_W,         // 8
    parameter CELL_H    = `V2_M9_CELL_H,         // 8
    parameter SCALE     = `V2_M9_SCALE,
    parameter BAND_ROW  = `V2_M9_BAND_ROW,
    parameter TEXT_RGB  = `V2_M9_TEXT_RGB,
    parameter COLOR_ONE = 0,
    parameter BOLD = 0,
    parameter TINY_FONT = 0,
    parameter PARAM_FONT = 0,
    parameter integer VSTEP = 1
)(
    input  wire        clk,             // video_clk 25MHz
    input  wire        rst,

    input  wire        i_de,
    input  wire        i_vs,
    input  wire [23:0] i_rgb,
    input  wire        i_en,
    input  wire        i_has_text,

    input  wire [15:0] i_scroll_x,
    input  wire [9:0]  i_x_off,

    input  wire        i_wr_en,
    input  wire [6:0]  i_wr_idx,
    input  wire [`V2_M9_GLYPH_W-1:0] i_wr_glyph,
    input  wire        i_line_clr,

    output wire [23:0] o_rgb,
    output wire        o_cover,
    output wire        o_in_band,
    output wire        o_clr_busy
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer SC_SH    = (SCALE  == 2) ? 1 : 0;
localparam integer CELLPX   = CELL_W * SCALE;
localparam integer CELL_SH  = (CELLPX == 16) ? 4 : (CELLPX == 8) ? 3 : 4;
localparam integer VSH      = (VSTEP == 2) ? 1 : 0;
localparam integer BH       = (CELL_H / VSTEP) * SCALE;
localparam integer BAND_TOP = PANEL_H - BAND_ROW - BH;
localparam [8:0]   BAND_TOP9 = BAND_TOP;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [`V2_M9_GLYPH_W-1:0] line_glyph [0:MAX_CH-1];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg  [9:0] x;
reg  [8:0] y;
reg        de_d, vs_d;
reg        de_r;
wire       vs_start = vs_d & ~i_vs;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        x <= 10'd0; y <= 9'd0; de_d <= 1'b0; vs_d <= 1'b0;
    end else begin
        de_d <= i_de;
        vs_d <= i_vs;
        if (vs_start)              y <= 9'd0;
        else if (de_d & ~i_de)     y <= y + 9'd1;
        if (!i_de)                 x <= 10'd0;
        else if (x != PANEL_W-1)   x <= x + 10'd1;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire        x_in    = (x >= i_x_off);
wire [9:0]  x_rel   = x_in ? (x - i_x_off) : 10'd0;
wire [15:0] x1      = {6'd0, x_rel} + 16'd1 + i_scroll_x;
wire [9:0]  ch_i    = x1[9:0] >> CELL_SH;
wire [9:0]  in_cell = x1[9:0] - (ch_i << CELL_SH);
wire [3:0]  fcol    = in_cell >> SC_SH;
wire [6:0]  ch_cl   = (ch_i < MAX_CH) ? ch_i[6:0] : (MAX_CH-1);
wire        ch_ok   = (ch_i < MAX_CH);

wire        in_band = (y >= BAND_TOP) && (y < (BAND_TOP + BH));
wire [3:0]  frow    = ((y - BAND_TOP9) >> SC_SH) << VSH;

reg        in_band_r, has_r, en_r;
reg [3:0]  frow_r;
reg [3:0]  fcol_r;
reg [6:0]  ch_r;
reg        x_in_r;
reg        ch_ok_r;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        in_band_r <= 1'b0; has_r <= 1'b0; en_r <= 1'b0;
        frow_r <= 4'd0;    fcol_r <= 4'd0; ch_r <= 7'd0; x_in_r <= 1'b0; ch_ok_r <= 1'b0;
        de_r   <= 1'b0;
    end else begin
        in_band_r <= in_band;
        has_r     <= i_has_text;
        en_r      <= i_en;
        frow_r    <= frow;
        fcol_r    <= fcol;
        ch_r      <= ch_cl;
        x_in_r    <= x_in;
        ch_ok_r   <= ch_ok;
        de_r      <= i_de;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [`V2_M9_GLYPH_W-1:0] u_font_nglyph;
wire [`V2_M9_GLYPH_W-1:0] gl_safe = (line_glyph[ch_cl] < u_font_nglyph) ? line_glyph[ch_cl]
                                                                    : {`V2_M9_GLYPH_W{1'b0}};
wire [`V2_M9_GLYPH_W+3:0] faddr = {gl_safe, frow};
wire [15:0] font_data;
generate
    if (PARAM_FONT == 1) begin : g_font_param
        osd_font_param u_font (.clk(clk), .addr(faddr), .data(font_data), .nglyph(u_font_nglyph));
    end else if (PARAM_FONT == 2) begin : g_font_menu
        osd_font_menu u_font (.clk(clk), .addr(faddr), .data(font_data), .nglyph(u_font_nglyph));
    end else if (TINY_FONT) begin : g_font_ts
        osd_font_ts u_font (.clk(clk), .addr(faddr), .data(font_data));
        assign u_font_nglyph = `V2_M9_GLYPH_W'd11;
    end else begin : g_font_full
        osd_font16 u_font (.clk(clk), .addr(faddr), .data(font_data), .nglyph(u_font_nglyph));
    end
endgenerate

wire [15:0] msk  = 16'h8000 >> fcol_r;
wire [15:0] fdata = BOLD ? (font_data | (font_data >> 1)) : font_data;
wire       cover = de_r & en_r & has_r & in_band_r & x_in_r & ch_ok_r & (|(fdata & msk));
// ^^^^ ^^^^^^^^^

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [23:0] m9_text_color;
    input [6:0] ci;
    begin
`ifdef V2_M9_COLOR_ONE
        m9_text_color = TEXT_RGB;
`else
        if (COLOR_ONE) m9_text_color = TEXT_RGB;
        else case (ci[2:0])
            3'd0:    m9_text_color = 24'h00FFFF;
            3'd1:    m9_text_color = 24'h00FF00;
            3'd2:    m9_text_color = 24'hFFFF00;
            3'd3:    m9_text_color = 24'hFF8000;
            3'd4:    m9_text_color = 24'hFF2020;
            3'd5:    m9_text_color = 24'hFF00FF;
            3'd6:    m9_text_color = 24'h00FFFF;
            default: m9_text_color = 24'h00FF00;
        endcase
`endif
    end
endfunction

wire [23:0] text_rgb = m9_text_color(ch_r);

reg clr_run;

assign o_cover    = cover;
assign o_in_band  = in_band_r;
assign o_clr_busy = clr_run;
assign o_rgb     = cover ? text_rgb : i_rgb;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [6:0] clr_i;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        clr_i   <= 7'd0;
        clr_run <= 1'b1;
    end else if (i_line_clr) begin
        clr_i   <= 7'd0;
        clr_run <= 1'b1;
    end else if (clr_run) begin
        line_glyph[clr_i] <= {`V2_M9_GLYPH_W{1'b0}};
        if (clr_i == MAX_CH-1) clr_run <= 1'b0;
        else                   clr_i   <= clr_i + 7'd1;
    end else if (i_wr_en && (i_wr_idx < MAX_CH)) begin
        line_glyph[i_wr_idx] <= i_wr_glyph;
    end
end

endmodule
