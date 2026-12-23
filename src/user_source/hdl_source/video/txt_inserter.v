`include "../user_source/hdl_source/params/display_params.vh"

module txt_inserter #(
    parameter MAX_CH = `V2_M9_MAX_CH,     // 64
    parameter CLR_TO = 12'd400
)(
    input  wire        clk,               // = video_clk (25MHz)
    input  wire        rst,

    input  wire        i_toggle,
    input  wire        i_has_text,
    input  wire [`V2_M9_GLYPH_W-1:0] i_rd_data,
    output wire [5:0]  o_rd_addr,

    output reg         o_wr_en,
    output reg  [6:0]  o_wr_idx,
    output reg  [`V2_M9_GLYPH_W-1:0] o_wr_glyph,
    output reg         o_line_clr,
    input  wire        i_clr_busy,
    output reg         o_has_text,
    output reg         o_line_done,

    output reg         o_busy
);

localparam [2:0]
    I_IDLE   = 3'd0,
    I_CLR    = 3'd1,
    I_CLRACK = 3'd2,
    I_CLRDONE= 3'd3,
    I_STREAM = 3'd4;

localparam [5:0] MAX_CH_M1 = MAX_CH[5:0] - 6'd1;

reg [2:0]  st;
reg [6:0]  cnt;

assign o_rd_addr = cnt[5:0];
reg        edge_seen;
reg [11:0] to;
reg        t_tg_s0, t_tg_s1, t_tg_s2;
reg        t_has_s0, t_has_s1;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        st         <= I_IDLE;
        cnt        <= 7'd0;
        edge_seen  <= 1'b0;
        to         <= 12'd0;
        o_wr_en    <= 1'b0;
        o_wr_idx   <= 7'd0;
        o_wr_glyph <= {`V2_M9_GLYPH_W{1'b0}};
        o_line_clr <= 1'b0;
        o_has_text <= 1'b0;
        o_line_done<= 1'b0;
        o_busy     <= 1'b0;
        t_tg_s0 <= 1'b0; t_tg_s1 <= 1'b0; t_tg_s2 <= 1'b0;
        t_has_s0 <= 1'b0; t_has_s1 <= 1'b0;
    end else begin
        t_tg_s0  <= i_toggle;
        t_tg_s1  <= t_tg_s0;
        t_tg_s2  <= t_tg_s1;
        t_has_s0 <= i_has_text;
        t_has_s1 <= t_has_s0;

        o_wr_en    <= 1'b0;
        o_line_clr <= 1'b0;
        o_line_done<= 1'b0;

        if (t_tg_s1 != t_tg_s2) edge_seen <= 1'b1;

        case (st)
        I_IDLE: begin
            o_busy <= 1'b0;
            if (edge_seen) begin
                edge_seen <= 1'b0;
                cnt       <= 7'd0;
                to        <= 12'd0;
                o_busy    <= 1'b1;
                st        <= I_CLR;
            end
        end

        I_CLR: begin
            o_line_clr <= 1'b1;
            st         <= I_CLRACK;
        end

        I_CLRACK: begin
            if (i_clr_busy) st <= I_CLRDONE;
            else if (to >= CLR_TO) st <= I_CLRDONE;
            else to <= to + 12'd1;
        end

        I_CLRDONE: begin
            if (!i_clr_busy) begin
                cnt <= 7'd0;
                st  <= I_STREAM;
            end else if (to >= CLR_TO) begin
                cnt <= 7'd0;
                st  <= I_STREAM;
            end else begin
                to <= to + 12'd1;
            end
        end

        I_STREAM: begin
            if (cnt != 7'd0) begin
                o_wr_en  <= 1'b1;
                o_wr_idx <= cnt - 7'd1;
                o_wr_glyph <= i_rd_data;
            end
            if (cnt == MAX_CH[6:0]) begin
                o_has_text  <= t_has_s1;
                o_line_done <= 1'b1;
                st          <= I_IDLE;
            end else begin
                cnt <= cnt + 7'd1;
            end
        end

        default: st <= I_IDLE;
        endcase
    end
end

endmodule
