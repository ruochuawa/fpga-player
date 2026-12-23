`include "../user_source/hdl_source/params/display_params.vh"

module marquee_gen #(
    parameter integer PANEL_W    = `V2_H_ACTIVE,               // 640
    parameter integer CLK_FREQ   = 25_000_000,
    parameter integer PX_PER_SEC = `V2_M9_SCROLL_PX_PER_SEC    // 60
)(
    input  wire        clk,
    input  wire        rst,

    input  wire        i_restart,
    input  wire [11:0] i_span,
    input  wire        i_dir,

    output reg  [9:0]  o_x_off,        // → osd_text.i_x_off
    output reg  [15:0] o_scroll,       // → osd_text.i_scroll_x
    output wire [11:0] o_px
);

`ifdef V2_M9_SCROLL_OFF
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [11:0] text_w = i_span - PANEL_W[11:0];
assign o_px = 12'd0;
assign o_scroll = 16'd0;
always @* begin
    if (text_w >= PANEL_W[11:0])      o_x_off = 10'd0;
    else                              o_x_off = (PANEL_W[11:0] - text_w) >> 1;
end

`else
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer DIV = (CLK_FREQ / PX_PER_SEC < 1) ? 1 : (CLK_FREQ / PX_PER_SEC);
localparam [11:0] W12 = PANEL_W;
localparam [9:0]  W10 = PANEL_W;

reg [18:0] div;
reg [11:0] px;

reg dir_d;
always @(posedge clk or posedge rst) begin
    if (rst) dir_d <= 1'b0;
    else     dir_d <= i_dir;
end
wire dir_chg = (i_dir != dir_d);

always @(posedge clk or posedge rst) begin
    if (rst) begin
        div <= 19'd0;
        px  <= 12'd0;
    end else if (dir_chg) begin
        div <= 19'd0;
        px  <= (px < W12) ? (W12 - px) : 12'd0;
    end else if (i_restart || (px >= i_span)) begin
        div <= 19'd0;
        px  <= 12'd0;
    end else if (div == DIV[18:0]) begin
        div <= 19'd0;
        px  <= px + 12'd1;
    end else begin
        div <= div + 19'd1;
    end
end

assign o_px = px;

always @* begin
    if (i_dir) begin
        o_x_off  = (px >= W12) ? (W10 + 10'd1) : px[9:0];
        o_scroll = 16'd0;
    end else begin
        if (px >= W12) begin
            o_x_off  = 10'd0;
            o_scroll = {4'd0, px} - {4'd0, W12};
        end else begin
            o_x_off  = W10 - px[9:0];
            o_scroll = 16'd0;
        end
    end
end

`endif

endmodule
