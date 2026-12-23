`include "../user_source/hdl_source/params/display_params.vh"

module osd_wave #(
    parameter COLS          = `V2_OSD_COLS,           // 320
    parameter BAND_H        = `V2_OSD_BAND_H,
    parameter SMP_PER_FRAME = `V2_OSD_SMP_PER_FRAME,
    parameter GAIN_SH       = `V2_OSD_GAIN_SH         // 8
)(
    input  wire        clk,             // video_clk 25MHz
    input  wire        rst,

    input  wire        i_vs,
    input  wire        i_audio_valid,
    input  wire [23:0] i_audio_l,

    output reg         o_wr_en,
    output reg  [8:0]  o_wr_col,
    output reg  [7:0]  o_wr_h
);

localparam [7:0] HMAX = BAND_H[7:0];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [15:0] smp = i_audio_l[23:8];
wire [14:0] mag = smp[15] ? ~smp[14:0] : smp[14:0];       // ≈ |v|

wire [7:0]  h_raw = mag >> GAIN_SH;
wire [7:0]  h     = (h_raw > HMAX) ? HMAX : h_raw;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg        vs_d;
reg [8:0]  col;      // 0..COLS-1
reg [10:0] acc;
reg [7:0]  peak;

wire [10:0] acc_nxt = acc + COLS[10:0];
wire        col_adv = (acc_nxt >= SMP_PER_FRAME[10:0]);

always @(posedge clk or posedge rst) begin
    if (rst) begin
        vs_d <= 1'b0; col <= 9'd0; acc <= 11'd0; peak <= 8'd0;
        o_wr_en <= 1'b0; o_wr_col <= 9'd0; o_wr_h <= 8'd0;
    end else begin
        vs_d    <= i_vs;
        o_wr_en <= 1'b0;

        if (vs_d & ~i_vs) begin
            col  <= 9'd0;
            acc  <= 11'd0;
            peak <= 8'd0;
        end else if (i_audio_valid) begin
            o_wr_en  <= 1'b1;
            o_wr_col <= col;
            o_wr_h   <= (h > peak) ? h : peak;
            if (h > peak) peak <= h;

            if (col_adv) begin
                acc  <= acc_nxt - SMP_PER_FRAME[10:0];
                peak <= 8'd0;
                if (col < COLS[8:0]-9'd1) col <= col + 9'd1;
            end else begin
                acc <= acc_nxt;
            end
        end
    end
end

endmodule
