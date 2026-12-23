`include "../user_source/hdl_source/params/display_params.vh"

module layer_mix (
    input  wire [23:0] i_base,
    input  wire [23:0] i_ovl_rgb,
    input  wire        i_ovl_cover,
    input  wire [23:0] i_txt_rgb,
    input  wire        i_txt_cover,
    input  wire        i_order,
    output wire [23:0] o_rgb
);

wire [23:0] m0 = i_txt_cover ? i_txt_rgb : i_ovl_rgb;
wire [23:0] m1 = i_ovl_cover ? i_ovl_rgb : i_txt_rgb;

assign o_rgb = i_order ? m1 : m0;

endmodule
