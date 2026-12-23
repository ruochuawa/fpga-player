`include "../user_source/hdl_source/params/display_params.vh"

module video_adj #(
    parameter integer BR_STEP = `V2_ADJ_BR_STEP
)(
    input  wire [23:0]       i_rgb,
    input  wire [2:0]        i_contrast,   // 0..4
    input  wire signed [2:0] i_bright,     // −2..+2
    output wire [23:0]       o_rgb
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [7:0] adj8;
    input [7:0]        x;
    input [2:0]        cont;
    input signed [2:0] br;
    reg signed [8:0]  d;
    reg signed [10:0] s1;
    reg signed [11:0] t;
    begin
        d = $signed({1'b0, x}) - 9'sd128;
        case (cont)
            3'd0:    s1 = (d + (d <<< 1)) >>> 2;   // ×0.75
            3'd1:    s1 = d;
            3'd2:    s1 = (d + (d <<< 2)) >>> 2;   // ×1.25
            3'd3:    s1 = (d + (d <<< 1)) >>> 1;   // ×1.5
            default: s1 = (d <<< 1);               // ×2
        endcase
        t = 12'sd128 + s1 + (br * BR_STEP);
        if (t < 12'sd0)        adj8 = 8'h00;
        else if (t > 12'sd255) adj8 = 8'hFF;
        else                   adj8 = t[7:0];
    end
endfunction

assign o_rgb = { adj8(i_rgb[23:16], i_contrast, i_bright),
                 adj8(i_rgb[15: 8], i_contrast, i_bright),
                 adj8(i_rgb[ 7: 0], i_contrast, i_bright) };

endmodule
