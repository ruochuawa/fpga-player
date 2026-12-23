// ============================================================================
// 数据来源：GNU Unifont（GPL + 字体嵌入例外，免费可再分发）。
// ============================================================================
`include "../user_source/hdl_source/params/display_params.vh"

// Word-for-word data from the former initialized array, in the adjacent binary .dat file.
// The native ROM retains one-clock read latency and explicitly drives every input.
module osd_font16 (input wire clk, input wire [`V2_M9_GLYPH_W+3:0] addr, output wire [15:0] data, output wire [`V2_M9_GLYPH_W-1:0] nglyph);
localparam integer NGLYPH = 681;
assign nglyph = NGLYPH[`V2_M9_GLYPH_W-1:0];
EG_LOGIC_BRAM #(
    .DATA_WIDTH_A(16), .DATA_WIDTH_B(16), .ADDR_WIDTH_A(`V2_M9_GLYPH_W+4), .ADDR_WIDTH_B(`V2_M9_GLYPH_W+4),
    .DATA_DEPTH_A(10896), .DATA_DEPTH_B(10896),
    .MODE("SP"), .BYTE_ENABLE(0), .FORCE_KEEP("ON"),
    .REGMODE_A("NOREG"), .REGMODE_B("NOREG"), .RESETMODE("SYNC"),
    .INIT_FILE("osd_font16.dat")
) u_rom (
    .clka(clk), .cea(1'b1), .ocea(1'b1), .wea(1'b0), .rsta(1'b0), .bea(1'b0),
    .addra(addr), .dia(16'b0), .doa(data),
    .clkb(1'b0), .ceb(1'b0), .oceb(1'b0), .web(1'b0), .rstb(1'b0), .beb(1'b0),
    .addrb({(`V2_M9_GLYPH_W+4){1'b0}}), .dib(16'b0), .dob()
);
endmodule
