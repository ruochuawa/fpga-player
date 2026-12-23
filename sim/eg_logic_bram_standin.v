// 仿真用替身：代替安路芯片自带的存储块 EG_LOGIC_BRAM。
// 不是安路官方模型，只实现本工程用到的功能；接口时序照厂商生成的 ram_infer_* 写。
// 加 +define+BRAM_X 时，没写过的格子读出来是未知值（更严格）；默认是 0。
`timescale 1ns/1ps
module EG_LOGIC_BRAM #(
    parameter DATA_WIDTH_A = 9, DATA_WIDTH_B = DATA_WIDTH_A,
    parameter ADDR_WIDTH_A = 10, ADDR_WIDTH_B = ADDR_WIDTH_A,
    parameter DATA_DEPTH_A = 1 << ADDR_WIDTH_A, DATA_DEPTH_B = 1 << ADDR_WIDTH_B,
    parameter BYTE_ENABLE = 0, BYTE_A = 1, BYTE_B = 1,
    parameter MODE = "DP", REGMODE_A = "NOREG", REGMODE_B = "NOREG",
    parameter WRITEMODE_A = "NORMAL", WRITEMODE_B = "NORMAL",
    parameter RESETMODE = "SYNC", INIT_FILE = "NONE", FORCE_KEEP = "OFF"
) (
    output [DATA_WIDTH_A-1:0] doa, output [DATA_WIDTH_B-1:0] dob,
    input  [DATA_WIDTH_A-1:0] dia, input  [DATA_WIDTH_B-1:0] dib,
    input  cea, ocea, clka, wea, rsta, ceb, oceb, clkb, web, rstb,
    input  bea, beb,
    input  [ADDR_WIDTH_A-1:0] addra, input [ADDR_WIDTH_B-1:0] addrb
);
    reg [DATA_WIDTH_A-1:0] mem [0:DATA_DEPTH_A-1];
    reg [DATA_WIDTH_A-1:0] a1 = 0, a2 = 0;
    reg [DATA_WIDTH_B-1:0] b1 = 0, b2 = 0;
    integer i;
    initial begin
        if (DATA_WIDTH_A != DATA_WIDTH_B || DATA_DEPTH_A != DATA_DEPTH_B || BYTE_ENABLE != 0) begin
            $display("FAIL: EG_LOGIC_BRAM stand-in: unsupported configuration"); $finish;
        end
`ifndef BRAM_X
        for (i = 0; i < DATA_DEPTH_A; i = i + 1) mem[i] = 0;
`endif
        if (INIT_FILE != "NONE" && INIT_FILE != "") $readmemb(INIT_FILE, mem);
    end
    wire ra = (RESETMODE == "ASYNC") & rsta, rb = (RESETMODE == "ASYNC") & rstb;
    always @(posedge clka) if (cea && wea) mem[addra] <= dia;
    always @(posedge clka or posedge ra)
        if (ra) a1 <= 0; else if (rsta) a1 <= 0; else if (cea && MODE != "PDPW") a1 <= mem[addra];
    always @(posedge clka or posedge ra)
        if (ra) a2 <= 0; else if (rsta) a2 <= 0; else if (ocea) a2 <= a1;
    always @(posedge clkb or posedge rb)
        if (rb) b1 <= 0; else if (rstb) b1 <= 0; else if (ceb) b1 <= mem[addrb];
    always @(posedge clkb or posedge rb)
        if (rb) b2 <= 0; else if (rstb) b2 <= 0; else if (oceb) b2 <= b1;
    assign doa = (REGMODE_A == "OUTREG") ? a2 : a1;
    assign dob = (REGMODE_B == "OUTREG") ? b2 : b1;
endmodule
