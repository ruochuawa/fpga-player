module audio_vol (
    input  wire        clk,
    input  wire        rst,

    input  wire        i_valid,
    input  wire [23:0] i_left,
    input  wire [23:0] i_right,
    input  wire [2:0]  i_gain,

    output reg         o_valid,
    output reg  [23:0] o_left,
    output reg  [23:0] o_right
);

function [23:0] vol_sh;
    input [23:0] s;
    input [2:0]  g;
    begin
        case (g)
        3'd0:    vol_sh = $signed(s) >>> 3;   // 1/8
        3'd1:    vol_sh = $signed(s) >>> 2;   // 1/4
        3'd2:    vol_sh = $signed(s) >>> 1;   // 1/2
        default: vol_sh = s;
        endcase
    end
endfunction

always @(posedge clk or posedge rst) begin
    if (rst) begin
        o_valid <= 1'b0;
        o_left  <= 24'd0;
        o_right <= 24'd0;
    end else begin
        o_valid <= i_valid;
        if (i_valid) begin
            o_left  <= vol_sh(i_left,  i_gain);
            o_right <= vol_sh(i_right, i_gain);
        end
    end
end

endmodule
