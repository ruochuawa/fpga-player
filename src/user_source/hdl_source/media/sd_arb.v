module sd_arb (
    input  wire        clk,
    input  wire        rst,
    input  wire        i_scan_busy,
    input  wire        i_card_lost,

    input  wire        i_mc_req,
    input  wire [31:0] i_mc_addr,
    input  wire        i_bmp_req,
    input  wire [31:0] i_bmp_addr,
    input  wire        i_aud_req,
    input  wire [31:0] i_aud_addr,
    input  wire        i_txt_req,
    input  wire [31:0] i_txt_addr,

    output wire        o_req,
    output wire [31:0] o_addr,
    input  wire        i_data_valid,
    input  wire [7:0]  i_data,
    input  wire        i_read_end,

    output wire        o_mc_dv,   output wire o_mc_end,
    output wire        o_bmp_dv,  output wire o_bmp_end,
    output wire        o_aud_dv,  output wire o_aud_end,
    output wire        o_txt_dv,  output wire o_txt_end,

    output wire [2:0]  o_owner
);

localparam [2:0] G_IDLE = 3'd0, G_BUSY = 3'd1;
localparam [2:0] G_MC = 3'd1, G_BMP = 3'd2, G_AUD = 3'd3, G_TXT = 3'd4;

reg [2:0] g_st, g_cur;
reg [2:0] pend_mc, pend_bmp, pend_aud, pend_txt;
reg       mc_d, bmp_d, aud_d, txt_d;

wire mc_rise  = i_mc_req  & ~mc_d;
wire bmp_rise = i_bmp_req & ~bmp_d;
wire aud_rise = i_aud_req & ~aud_d;
wire txt_rise = i_txt_req & ~txt_d;

reg [31:0] lat_addr;
reg        o_req_r;
reg        lost_end;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        g_st <= G_IDLE; g_cur <= G_MC;
        pend_mc <= 3'd0; pend_bmp <= 3'd0; pend_aud <= 3'd0; pend_txt <= 3'd0;
        mc_d <= 1'b0; bmp_d <= 1'b0; aud_d <= 1'b0; txt_d <= 1'b0;
        lat_addr <= 32'd0; o_req_r <= 1'b0;
        lost_end <= 1'b0;
    end else begin
        mc_d  <= i_mc_req;
        bmp_d <= i_bmp_req;
        aud_d <= i_aud_req;
        txt_d <= i_txt_req;
        o_req_r <= 1'b0;
        lost_end <= 1'b0;

        if (mc_rise  && pend_mc  != 3'd7) pend_mc  <= pend_mc  + 3'd1;
        if (bmp_rise && pend_bmp != 3'd7) pend_bmp <= pend_bmp + 3'd1;
        if (aud_rise && pend_aud != 3'd7) pend_aud <= pend_aud + 3'd1;
        if (txt_rise && pend_txt != 3'd7) pend_txt <= pend_txt + 3'd1;

        case (g_st)
        G_IDLE: begin
            if (i_card_lost) begin
                if (pend_mc != 3'd0 &&
                    (i_scan_busy || (pend_aud == 3'd0 && pend_txt == 3'd0 && pend_bmp == 3'd0))) begin
                    pend_mc  <= pend_mc - 3'd1;
                    g_cur    <= G_MC;
                    lost_end <= 1'b1;
                end else if (pend_aud != 3'd0) begin
                    pend_aud <= pend_aud - 3'd1;
                    g_cur    <= G_AUD;
                    lost_end <= 1'b1;
                end else if (pend_txt != 3'd0) begin
                    pend_txt <= pend_txt - 3'd1;
                    g_cur    <= G_TXT;
                    lost_end <= 1'b1;
                end else if (pend_bmp != 3'd0) begin
                    pend_bmp <= pend_bmp - 3'd1;
                    g_cur    <= G_BMP;
                    lost_end <= 1'b1;
                end
            end
            else if (i_scan_busy) begin
                if (pend_mc != 3'd0) begin
                    pend_mc <= pend_mc - 3'd1;
                    g_cur   <= G_MC;  lat_addr <= i_mc_addr;
                    o_req_r <= 1'b1;  g_st <= G_BUSY;
                end
            end else if (pend_aud != 3'd0) begin
                pend_aud <= pend_aud - 3'd1;
                g_cur    <= G_AUD; lat_addr <= i_aud_addr;
                o_req_r  <= 1'b1;  g_st <= G_BUSY;
            end else if (pend_txt != 3'd0) begin
                pend_txt <= pend_txt - 3'd1;
                g_cur    <= G_TXT; lat_addr <= i_txt_addr;
                o_req_r  <= 1'b1;  g_st <= G_BUSY;
            end else if (pend_bmp != 3'd0) begin
                pend_bmp <= pend_bmp - 3'd1;
                g_cur    <= G_BMP; lat_addr <= i_bmp_addr;
                o_req_r  <= 1'b1;  g_st <= G_BUSY;
            end
        end

        G_BUSY: if (i_read_end) g_st <= G_IDLE;

        default: g_st <= G_IDLE;
        endcase
    end
end

assign o_owner = g_cur;
assign o_req   = o_req_r;
assign o_addr  = lat_addr;

wire mc_take  = (g_st == G_BUSY) && (g_cur == G_MC );
wire bmp_take = (g_st == G_BUSY) && (g_cur == G_BMP);
wire aud_take = (g_st == G_BUSY) && (g_cur == G_AUD);
wire txt_take = (g_st == G_BUSY) && (g_cur == G_TXT);

assign o_mc_dv  = i_data_valid & mc_take;
assign o_mc_end = (i_read_end  & mc_take)  | (lost_end & (g_cur == G_MC ));
assign o_bmp_dv  = i_data_valid & bmp_take;
assign o_bmp_end = (i_read_end  & bmp_take) | (lost_end & (g_cur == G_BMP));
assign o_aud_dv  = i_data_valid & aud_take;
assign o_aud_end = (i_read_end  & aud_take) | (lost_end & (g_cur == G_AUD));
assign o_txt_dv  = i_data_valid & txt_take;
assign o_txt_end = (i_read_end  & txt_take) | (lost_end & (g_cur == G_TXT));

endmodule
