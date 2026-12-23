module refetch_timer #(
    parameter integer TICKS = 250_000_000
)(
    input  wire        clk,
    input  wire        rst,

    input  wire        i_busy,

    output reg         o_tick
);

reg [31:0] cnt;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        cnt    <= 32'd0;
        o_tick <= 1'b0;
    end else begin
        o_tick <= 1'b0;
        if (i_busy) begin
            cnt <= 32'd0;
        end else if (cnt >= TICKS[31:0]) begin
            cnt    <= 32'd0;
            o_tick <= 1'b1;
        end else begin
            cnt <= cnt + 32'd1;
        end
    end
end

endmodule
