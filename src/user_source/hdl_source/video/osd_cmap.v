// ============================================================================
// ============================================================================
`include "../user_source/hdl_source/params/display_params.vh"

// Word-for-word data from the former initialized array, in the adjacent binary .dat file.
// The native ROM retains one-clock read latency and explicitly drives every input.
module osd_cmap (input wire clk, input wire [9:0] idx, output wire [15:0] cp, output wire [9:0] nglyph);
localparam integer NGLYPH = 681;
assign nglyph = NGLYPH[9:0];
EG_LOGIC_BRAM #(
    .DATA_WIDTH_A(16), .DATA_WIDTH_B(16), .ADDR_WIDTH_A(10), .ADDR_WIDTH_B(10),
    .DATA_DEPTH_A(681), .DATA_DEPTH_B(681),
    .MODE("SP"), .BYTE_ENABLE(0), .FORCE_KEEP("ON"),
    .REGMODE_A("NOREG"), .REGMODE_B("NOREG"), .RESETMODE("SYNC"),
    .INIT_FILE("osd_cmap.dat")
) u_rom (
    .clka(clk), .cea(1'b1), .ocea(1'b1), .wea(1'b0), .rsta(1'b0), .bea(1'b0),
    .addra(idx), .dia(16'b0), .doa(cp),
    .clkb(1'b0), .ceb(1'b0), .oceb(1'b0), .web(1'b0), .rstb(1'b0), .beb(1'b0),
    .addrb({10{1'b0}}), .dib(16'b0), .dob()
);
endmodule
