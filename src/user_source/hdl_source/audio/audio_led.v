module audio_led (
    input  wire        clk,
    input  wire        rst,
    input  wire        i_valid,
    input  wire [23:0] i_left,
    input  wire [23:0] i_right,
    output reg  [3:0]  o_level       // {LED4,LED3,LED2,LED1}
);

wire [7:0] l8 = i_left [23:16];
wire [7:0] r8 = i_right[23:16];
wire [7:0] al = l8[7] ? (~l8 + 8'd1) : l8;
wire [7:0] ar = r8[7] ? (~r8 + 8'd1) : r8;
wire [7:0] mag = (al > ar) ? al : ar;

reg  [7:0]  peak;
reg  [14:0] tick;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        peak <= 8'd0;
        tick <= 15'd0;
    end else begin
        if (i_valid && (mag >= peak)) begin
            peak <= mag;
            tick <= 15'd0;
        end else if (tick == 15'h7FFF) begin
            tick <= 15'd0;
            if (peak != 8'd0) peak <= peak - 8'd1;
        end else begin
            tick <= tick + 15'd1;
        end
    end
end

wire [3:0] lvl = { (peak > 8'd80),
                   (peak > 8'd32),
                   (peak > 8'd8),
                   (peak > 8'd2) };

always @(posedge clk or posedge rst) begin
    if (rst) o_level <= 4'd0;
    else     o_level <= lvl;
end

endmodule
