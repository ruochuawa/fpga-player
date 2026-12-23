`include "../user_source/hdl_source/params/display_params.vh"

module txt_reader #(
    parameter MAX_CH   = `V2_M9_MAX_CH,
    parameter RETRY_MAX= 4,
    parameter [16:0] RECV_TO = 17'h1FFFF,
    parameter [17:0] DEC_TO  = 18'd200000
)(
    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    input  wire        clk_w,
    input  wire        rst,

    input  wire        i_go,
    input  wire [27:0] i_clus,

    input  wire [31:0] i_data_sec,
    input  wire [7:0]  i_spc,

    output reg         o_sec_read,
    output reg  [31:0] o_sec_addr,
    input  wire        i_data_valid,
    input  wire [7:0]  i_data,
    input  wire        i_read_end,

    output reg         o_busy,
    output reg         o_fail,
    output wire [6:0]  o_ch_cnt,
    output wire [2:0]  o_st,
    output reg         o_go_seen,
    output reg         o_fin_seen,
    output reg         o_byte_seen,
    output reg  [6:0]  o_ch_max,
    output wire [27:0] o_lat_clus,
    output wire [2:0]  o_spc_lg2,
    output reg  [7:0]  o_first_byte,
    output reg  [9:0]  o_byte_cnt,
    output wire [3:0]  o_retry,
    output reg         o_bad_utf8,
    output wire [2:0]  o_dec_st,

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    input  wire        clk_r,
    input  wire [5:0]  i_rd_addr,
    output wire [`V2_M9_GLYPH_W-1:0] o_rd_data,

    output reg         o_toggle,
    output reg         o_has_text
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [2:0]
    T_IDLE = 3'd0,
    T_CLR  = 3'd1,
    T_ADDR = 3'd2,
    T_RECV = 3'd3,
    T_FIN  = 3'd4,
    T_DECW = 3'd5;

localparam [5:0] MAX_CH_M1 = MAX_CH[5:0] - 6'd1;

reg [2:0]  st;
reg [27:0] lat_clus;
reg [5:0]  clr_i;
reg [6:0]  ch_n;
reg [2:0]  retry;
reg        stopped;
reg        got_byte;
reg        pend;
reg [16:0] to;
reg [17:0] dto;

// txt_ram is instantiated explicitly below so all byte-enable pins have drivers.

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// cp_ram is instantiated explicitly below with the original synchronous read.
wire [15:0] cp_rd;
reg  [5:0] cp_ra;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [2:0] spc_lg2;
always @* begin
    case (i_spc)
        8'd1:    spc_lg2 = 3'd0;
        8'd2:    spc_lg2 = 3'd1;
        8'd4:    spc_lg2 = 3'd2;
        8'd8:    spc_lg2 = 3'd3;
        8'd16:   spc_lg2 = 3'd4;
        8'd32:   spc_lg2 = 3'd5;
        8'd64:   spc_lg2 = 3'd6;
        default: spc_lg2 = 3'd7;        // 128
    endcase
end

wire [31:0] clus_off = (lat_clus - 28'd2) << spc_lg2;

wire [7:0] up_ch = ((i_data >= 8'h61) && (i_data <= 8'h7A)) ? (i_data - 8'h20) : i_data;

assign o_ch_cnt = ch_n;
assign o_lat_clus = lat_clus;
assign o_spc_lg2  = spc_lg2;
assign o_st     = st;
assign o_retry  = {1'b0, retry};

wire is_eol = (i_data == 8'h0D) || (i_data == 8'h0A);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg        dec_emit;
reg [15:0] dec_cp;
reg [1:0]  dec_need;
reg [20:0] dec_acc;
reg        dec_bad;

reg [1:0]  u_need;
reg [20:0] u_acc;

wire        b_cont = (i_data >= 8'h80) && (i_data <= 8'hBF);
wire        b_2    = (i_data >= 8'hC2) && (i_data <= 8'hDF);
wire        b_3    = (i_data >= 8'hE0) && (i_data <= 8'hEF);
wire        b_4    = (i_data >= 8'hF0) && (i_data <= 8'hF4);

always @* begin
    dec_emit = 1'b0;
    dec_cp   = 16'h0000;
    dec_need = u_need;
    dec_acc  = u_acc;
    dec_bad  = 1'b0;
    if (u_need != 2'd0) begin
        if (b_cont) begin
            dec_acc  = {u_acc[14:0], i_data[5:0]};
            dec_need = u_need - 2'd1;
            if (u_need == 2'd1) begin
                dec_need = 2'd0;
                dec_emit = (dec_acc[20:16] == 5'd0) && (dec_acc[15:0] != 16'hFEFF)
                           && (dec_acc[15:0] >= 16'h00A0);
                dec_cp   = dec_acc[15:0];
            end
        end else begin
            dec_bad  = 1'b1;
            dec_need = 2'd0;
        end
    end else begin
        if (b_2) begin
            dec_acc  = {13'd0, i_data[4:0]};
            dec_need = 2'd1;
        end else if (b_3) begin
            dec_acc  = {12'd0, i_data[3:0]};
            dec_need = 2'd2;
        end else if (b_4) begin
            dec_acc  = {13'd0, i_data[2:0]};
            dec_need = 2'd3;
        end else if ((i_data >= 8'h20) && (i_data <= 8'h7E)) begin
            dec_emit = 1'b1;
            dec_cp   = {8'h00, up_ch};
        end else if (i_data >= 8'h80) begin
            dec_bad  = 1'b1;
        end
    end
end

wire dec_store = (st == T_RECV) && i_data_valid && !stopped && dec_emit && (ch_n < MAX_CH[6:0]);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [15:0] cm_cp;
wire [9:0]  cm_nglyph;
reg  [9:0]  cm_idx;
osd_cmap u_cmap (.clk(clk_w), .idx(cm_idx), .cp(cm_cp), .nglyph(cm_nglyph));

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [2:0]
    D_IDLE = 3'd0,
    D_CPRQ = 3'd1,
    D_CPVL = 3'd2,
    D_CMRQ = 3'd3,
    D_CMW1 = 3'd4,
    D_CMVL = 3'd5,
    D_CMW2 = 3'd6,
    D_WR   = 3'd7;

reg [2:0]  d_st;
reg [6:0]  d_i;
reg [9:0]  d_j;
reg [15:0] d_cp;
reg [15:0] d_cp_raw;
reg [`V2_M9_GLYPH_W-1:0] d_glyph;
reg        dec_start;
reg        dec_done;

assign o_dec_st = d_st;

always @(posedge clk_w or posedge rst) begin
    if (rst) begin
        d_st     <= D_IDLE;
        d_i      <= 7'd0;
        d_j      <= 10'd0;
        d_cp     <= 16'd0;
        d_cp_raw <= 16'd0;
        d_glyph  <= {`V2_M9_GLYPH_W{1'b0}};
        dec_done <= 1'b0;
        cp_ra    <= 6'd0;
        cm_idx   <= 10'd0;
    end else begin
        dec_done <= 1'b0;
        case (d_st)
        D_IDLE: begin
            if (dec_start) begin
                d_i      <= 7'd0;
                cp_ra    <= 6'd0;
                d_st     <= D_CPRQ;
            end
        end

        D_CPRQ: begin
            cp_ra <= d_i[5:0];
            cm_idx <= 10'd0;
            d_st  <= D_CPVL;
        end

        D_CPVL: begin
            d_st <= D_CMRQ;
        end

        D_CMRQ: begin
            d_cp_raw <= cp_rd;
            d_st     <= D_CMW1;
        end

        D_CMW1: begin
            d_cp <= norm_cp(d_cp_raw);
            d_j  <= 10'd0;
            d_st <= D_CMVL;
        end

        D_CMVL: begin
            if (cm_cp == d_cp) begin
                d_glyph <= d_j;
                d_st    <= D_WR;
            end else if (d_j == cm_nglyph - 10'd1) begin
                d_glyph <= {`V2_M9_GLYPH_W{1'b0}};
                d_st    <= D_WR;
            end else begin
                cm_idx <= d_j + 10'd1;
                d_st   <= D_CMW2;
            end
        end

        D_CMW2: begin
            d_j  <= d_j + 10'd1;
            d_st <= D_CMVL;
        end

        D_WR: begin
            if (d_i == ch_n - 7'd1) begin
                dec_done <= 1'b1;
                d_st     <= D_IDLE;
            end else begin
                d_i  <= d_i + 7'd1;
                d_st <= D_CPRQ;
            end
        end

        default: d_st <= D_IDLE;
        endcase
    end
end

function [15:0] norm_cp;
    input [15:0] c;
    begin
        norm_cp = ((c >= 16'h0061) && (c <= 16'h007A)) ? (c - 16'h0020) : c;
    end
endfunction

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk_w or posedge rst) begin
    if (rst) begin
        st          <= T_IDLE;
        o_sec_read  <= 1'b0;
        o_sec_addr  <= 32'd0;
        o_busy      <= 1'b0;
        o_fail      <= 1'b0;
        o_toggle    <= 1'b0;
        o_has_text  <= 1'b0;
        lat_clus    <= `V2_TXT_CLUS_NONE;
        clr_i       <= 6'd0;
        ch_n        <= 7'd0;
        retry       <= 3'd0;
        stopped     <= 1'b0;
        got_byte    <= 1'b0;
        pend        <= 1'b0;
        to          <= 17'd0;
        o_go_seen   <= 1'b0;
        o_fin_seen  <= 1'b0;
        o_byte_seen <= 1'b0;
        o_ch_max    <= 7'd0;
        u_need      <= 2'd0;
        u_acc       <= 21'd0;
        o_bad_utf8  <= 1'b0;
        dec_start   <= 1'b0;
        dto         <= 18'd0;
    end else begin
        o_sec_read <= 1'b0;
        dec_start  <= 1'b0;

        if (i_go && (st != T_IDLE)) pend <= 1'b1;

        case (st)
        T_IDLE: begin
            o_busy <= 1'b0;
            if (i_go) begin
                lat_clus  <= i_clus;
                clr_i     <= 6'd0;
                ch_n      <= 7'd0;
                retry     <= 3'd0;
                stopped   <= 1'b0;
                got_byte  <= 1'b0;
                pend      <= 1'b0;
                u_need    <= 2'd0;
                u_acc     <= 21'd0;
                o_bad_utf8<= 1'b0;
                o_busy    <= 1'b1;
                o_go_seen <= 1'b1;
                st        <= T_CLR;
            end else if (pend) begin
                pend      <= 1'b0;
                clr_i     <= 6'd0;
                ch_n      <= 7'd0;
                retry     <= 3'd0;
                stopped   <= 1'b0;
                got_byte  <= 1'b0;
                u_need    <= 2'd0;
                u_acc     <= 21'd0;
                o_busy    <= 1'b1;
                o_go_seen <= 1'b1;
                st        <= T_CLR;
            end
        end

        T_CLR: begin
            if (clr_i == MAX_CH_M1) begin
                if (lat_clus == `V2_TXT_CLUS_NONE) begin
                    st <= T_FIN;
                end else begin
                    st <= T_ADDR;
                end
            end else begin
                clr_i <= clr_i + 6'd1;
            end
        end

        T_ADDR: begin
            o_sec_addr <= i_data_sec + clus_off;
            o_sec_read <= 1'b1;
            got_byte   <= 1'b0;
            to         <= 17'd0;
            st         <= T_RECV;
        end

        T_RECV: begin
            to <= to + 17'd1;
            if (i_data_valid) begin
                got_byte    <= 1'b1;
                o_byte_seen <= 1'b1;
                if (!stopped) begin
                    if (is_eol && (u_need == 2'd0)) begin
                        stopped <= 1'b1;
                    end else begin
                        u_need <= dec_need;
                        u_acc  <= dec_acc;
                        if (dec_bad) o_bad_utf8 <= 1'b1;
                        if (dec_store) ch_n <= ch_n + 7'd1;
                    end
                end
            end
            if (i_read_end || (to >= RECV_TO)) begin
                if (!got_byte) begin
                    o_fail <= 1'b1;
                    if (retry >= RETRY_MAX) begin
                        st <= T_FIN;
                    end else begin
                        retry <= retry + 3'd1;
                        clr_i <= 6'd0;
                        st    <= T_CLR;
                    end
                end else if (ch_n == 7'd0) begin
                    st <= T_FIN;
                end else begin
                    dec_start <= 1'b1;
                    dto       <= 18'd0;
                    st        <= T_DECW;
                end
            end
        end

        T_DECW: begin
            if (dec_done) begin
                st <= T_FIN;
            end else if (dto >= DEC_TO) begin
                st <= T_FIN;
            end else begin
                dto <= dto + 18'd1;
            end
        end

        T_FIN: begin
            o_toggle   <= ~o_toggle;
            o_has_text <= (ch_n != 7'd0);
            o_busy     <= 1'b0;
            o_fin_seen <= 1'b1;
            if (ch_n > o_ch_max) o_ch_max <= ch_n;
            st         <= T_IDLE;
        end

        default: st <= T_IDLE;
        endcase
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg        ram_we;
reg  [5:0] ram_wa;
reg  [`V2_M9_GLYPH_W-1:0] ram_wd;

always @* begin
    ram_we = 1'b0;
    ram_wa = clr_i;
    ram_wd = {`V2_M9_GLYPH_W{1'b0}};
    if (st == T_CLR) begin
        ram_we = 1'b1;
        ram_wa = clr_i;
        ram_wd = {`V2_M9_GLYPH_W{1'b0}};
    end else if (d_st == D_WR) begin
        ram_we = 1'b1;
        ram_wa = d_i[5:0];
        ram_wd = d_glyph;
    end
end

EG_LOGIC_BRAM #(
    .DATA_WIDTH_A(`V2_M9_GLYPH_W), .DATA_WIDTH_B(`V2_M9_GLYPH_W),
    .ADDR_WIDTH_A(9), .ADDR_WIDTH_B(9), .DATA_DEPTH_A(512), .DATA_DEPTH_B(512),
    .MODE("PDPW"), .BYTE_ENABLE(0), .FORCE_KEEP("ON"), .REGMODE_A("NOREG"), .REGMODE_B("NOREG"),
    .WRITEMODE_A("NORMAL"), .WRITEMODE_B("READBEFOREWRITE"), .RESETMODE("SYNC")
) u_txt_ram (
    .clka(clk_w), .cea(1'b1), .ocea(1'b1), .wea(ram_we), .rsta(1'b0), .bea(1'b0),
    .addra({3'b0, ram_wa}), .dia(ram_wd), .doa(),
    .clkb(clk_r), .ceb(1'b1), .oceb(1'b1), .web(1'b0), .rstb(1'b0), .beb(1'b0),
    .addrb({3'b0, i_rd_addr}), .dib({`V2_M9_GLYPH_W{1'b0}}), .dob(o_rd_data)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
EG_LOGIC_BRAM #(
    .DATA_WIDTH_A(16), .DATA_WIDTH_B(16),
    .ADDR_WIDTH_A(9), .ADDR_WIDTH_B(9), .DATA_DEPTH_A(512), .DATA_DEPTH_B(512),
    .MODE("PDPW"), .BYTE_ENABLE(0), .FORCE_KEEP("ON"), .REGMODE_A("NOREG"), .REGMODE_B("NOREG"),
    .WRITEMODE_A("NORMAL"), .WRITEMODE_B("READBEFOREWRITE"), .RESETMODE("SYNC")
) u_cp_ram (
    .clka(clk_w), .cea(1'b1), .ocea(1'b1), .wea(dec_store), .rsta(1'b0), .bea(1'b0),
    .addra({3'b0, ch_n[5:0]}), .dia(dec_cp), .doa(),
    .clkb(clk_w), .ceb(1'b1), .oceb(1'b1), .web(1'b0), .rstb(1'b0), .beb(1'b0),
    .addrb({3'b0, cp_ra}), .dib({16{1'b0}}), .dob(cp_rd)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk_w or posedge rst) begin
    if (rst) begin
        o_first_byte <= 8'h00;
        o_byte_cnt   <= 10'd0;
    end else if (st == T_ADDR) begin
        o_first_byte <= 8'h00;
        o_byte_cnt   <= 10'd0;
    end else if (i_data_valid) begin
        if (o_byte_cnt != 10'h3FF) o_byte_cnt <= o_byte_cnt + 10'd1;
        if (o_byte_cnt == 10'd0)   o_first_byte <= i_data;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// Read data is provided by the synchronous B port of u_txt_ram.

endmodule
