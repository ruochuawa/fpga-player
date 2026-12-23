`include "../user_source/hdl_source/params/display_params.vh"

module osd_info #(
    parameter COLS = `V2_OSD_COLS,       // 320
    parameter BAND_H = `V2_OSD_BAND_H
)(
    input  wire        clk,             // video_clk 25MHz
    input  wire        rst,
    input  wire        i_vs,

    input  wire [1:0]  i_gear,          // cfg_cycle_sel
    input  wire        i_mode,
    input  wire [4:0]  i_img,
    input  wire [3:0]  i_item,
    input  wire [2:0]  i_val,

    output reg         o_wr_en,
    output reg  [8:0]  o_wr_col,
    output reg  [7:0]  o_wr_h
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [7:0] h_of;
    input [8:0] c;
    input [1:0] gear;
    input       mode;
    input [4:0] img;
    input [3:0] item;
    input [2:0] val;
    reg [7:0]   h;
    begin
        if      (c <  COLS/3)      h = ({4'd0, item} + 8'd1) << 4;
        else if (c < (COLS/3)*2)   h = ({2'd0, val}  + 8'd1) << 4;
        else                       h = ({3'd0, img}  + 8'd1) << 1;
        if (h > BAND_H[7:0]) h = BAND_H[7:0];
        if (h < 8'd2)        h = 8'd2;
        h_of = h;
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg       vs_d;
reg       run;
reg [8:0] sc;

wire vs_start = vs_d & ~i_vs;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        vs_d <= 1'b0; run <= 1'b0; sc <= 9'd0;
        o_wr_en <= 1'b0; o_wr_col <= 9'd0; o_wr_h <= 8'd0;
    end else begin
        vs_d    <= i_vs;
        o_wr_en <= 1'b0;

        if (vs_start) begin
            run <= 1'b1;
            sc  <= 9'd0;
        end else if (run) begin
            o_wr_en  <= 1'b1;
            o_wr_col <= sc;
            o_wr_h   <= h_of(sc, i_gear, i_mode, i_img, i_item, i_val);
            if (sc >= COLS[8:0]-9'd1) run <= 1'b0;
            else                      sc <= sc + 9'd1;
        end
    end
end

endmodule
