`include "../user_source/hdl_source/params/display_params.vh"

module ts_writer #(
    parameter integer TICK_DIV = `V2_M9_TS_TICK_DIV,
    parameter integer MAX_CH   = `V2_M9_TS_MAX_CH      // 8
)(
    input  wire        clk,             // = video_clk (25MHz)
    input  wire        rst,

    input  wire        i_clr_busy,

    output reg         o_wr_en,
    output reg  [6:0]  o_wr_idx,
    output reg  [`V2_M9_GLYPH_W-1:0] o_wr_glyph,
    output reg         o_has_text,

    output wire [17:0] o_secs,
    output wire [1:0]  o_state
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [3:0] ss_u, ss_t, mm_u, mm_t, hh_u, hh_t;

wire sat = (hh_t == 4'd2) && (hh_u == 4'd3) && (mm_t == 4'd5) && (mm_u == 4'd9)
        && (ss_t == 4'd5) && (ss_u == 4'd9);

reg [24:0] div_cnt;
wire       tick = (div_cnt == (TICK_DIV - 1));

always @(posedge clk or posedge rst) begin
    if (rst) begin
        div_cnt <= 25'd0;
        ss_u <= 4'd0; ss_t <= 4'd0;
        mm_u <= 4'd0; mm_t <= 4'd0;
        hh_u <= 4'd0; hh_t <= 4'd0;
    end else begin
        if (tick) div_cnt <= 25'd0;
        else      div_cnt <= div_cnt + 25'd1;

        if (tick && !sat) begin
            if (ss_u != 4'd9) begin
                ss_u <= ss_u + 4'd1;
            end else begin
                ss_u <= 4'd0;
                if (ss_t != 4'd5) begin
                    ss_t <= ss_t + 4'd1;
                end else begin
                    ss_t <= 4'd0;
                    if (mm_u != 4'd9) begin
                        mm_u <= mm_u + 4'd1;
                    end else begin
                        mm_u <= 4'd0;
                        if (mm_t != 4'd5) begin
                            mm_t <= mm_t + 4'd1;
                        end else begin
                            mm_t <= 4'd0;
                            if (hh_u != 4'd9) begin
                                hh_u <= hh_u + 4'd1;
                            end else begin
                                hh_u <= 4'd0;
                                if (hh_t != 4'd2) hh_t <= hh_t + 4'd1;
                            end
                        end
                    end
                end
            end
        end
    end
end

wire [17:0] secs_now = hh_t * 18'd36000 + hh_u * 18'd3600
                     + mm_t * 18'd600   + mm_u * 18'd60
                     + ss_t * 18'd10    + ss_u;
assign o_secs = secs_now;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [1:0]
    T_IDLE = 2'd0,
    T_SNAP = 2'd1,
    T_WR   = 2'd2;

reg [1:0] st;
reg       dirty;
reg [3:0] wi;
reg [3:0] s_hu, s_hl, s_mu, s_ml, s_su, s_sl;

assign o_state = st;

function [`V2_M9_GLYPH_W-1:0] ch_glyph;
    input [3:0] k;
    input [3:0] d_hu, d_hl, d_mu, d_ml, d_su, d_sl;
    begin
        case (k)
            4'd0: ch_glyph = {6'd0, d_hu};
            4'd1: ch_glyph = {6'd0, d_hl};
            4'd2: ch_glyph = `V2_M9_GLYPH_W'd10;
            4'd3: ch_glyph = {6'd0, d_mu};
            4'd4: ch_glyph = {6'd0, d_ml};
            4'd5: ch_glyph = `V2_M9_GLYPH_W'd10;
            4'd6: ch_glyph = {6'd0, d_su};
            4'd7: ch_glyph = {6'd0, d_sl};
            default: ch_glyph = {`V2_M9_GLYPH_W{1'b0}};
        endcase
    end
endfunction

always @(posedge clk or posedge rst) begin
    if (rst) begin
        st         <= T_IDLE;
        dirty      <= 1'b1;
        wi         <= 4'd0;
        o_wr_en    <= 1'b0;
        o_wr_idx   <= 7'd0;
        o_wr_glyph <= {`V2_M9_GLYPH_W{1'b0}};
        o_has_text <= 1'b1;
        s_hu <= 4'd0; s_hl <= 4'd0; s_mu <= 4'd0; s_ml <= 4'd0; s_su <= 4'd0; s_sl <= 4'd0;
    end else begin
        o_wr_en <= 1'b0;
        if (tick && !sat) dirty <= 1'b1;

        case (st)
        T_IDLE: begin
            if (dirty && !i_clr_busy) st <= T_SNAP;
        end

        T_SNAP: begin
            s_hu <= hh_t; s_hl <= hh_u;
            s_mu <= mm_t; s_ml <= mm_u;
            s_su <= ss_t; s_sl <= ss_u;
            wi   <= 4'd0;
            st   <= T_WR;
        end

        T_WR: begin
            o_wr_en    <= 1'b1;
            o_wr_idx   <= {3'd0, wi};
            o_wr_glyph <= ch_glyph(wi, s_hu, s_hl, s_mu, s_ml, s_su, s_sl);
            if (wi == (MAX_CH[3:0] - 4'd1)) begin
                wi    <= 4'd0;
                dirty <= 1'b0;
                st    <= T_IDLE;
            end else begin
                wi <= wi + 4'd1;
            end
        end

        default: st <= T_IDLE;
        endcase
    end
end

endmodule
