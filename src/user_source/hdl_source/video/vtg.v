`include "../user_source/hdl_source/params/display_params.vh"

module vtg #(
    parameter [15:0] H_ACTIVE = `V2_H_ACTIVE,
    parameter [15:0] H_FP     = `V2_H_FP,
    parameter [15:0] H_SYNC   = `V2_H_SYNC,
    parameter [15:0] H_BP     = `V2_H_BP,
    parameter [15:0] V_ACTIVE = `V2_V_ACTIVE,
    parameter [15:0] V_FP     = `V2_V_FP,
    parameter [15:0] V_SYNC   = `V2_V_SYNC,
    parameter [15:0] V_BP     = `V2_V_BP,
    parameter        HS_POL   = `V2_HS_POL,
    parameter        VS_POL   = `V2_VS_POL
)(
    input               clk,
    input               rst,
    output reg          read_req,
    input               read_req_ack,
    output              hs,
    output              vs,
    output              de,
    output [15:0]       x,
    output [15:0]       y
);

localparam [15:0] H_TOTAL   = H_ACTIVE + H_FP + H_SYNC + H_BP;
localparam [15:0] V_TOTAL   = V_ACTIVE + V_FP + V_SYNC + V_BP;
localparam [15:0] H_ACT_BEG = H_FP + H_SYNC + H_BP - 16'd1;
localparam [15:0] V_ACT_BEG = V_FP + V_SYNC + V_BP - 16'd1;

reg [15:0] h_cnt;
reg [15:0] v_cnt;
reg        hs_reg;
reg        vs_reg;
reg        h_active;
reg        v_active;
reg [15:0] x_r;
reg [15:0] y_r;

wire video_active = h_active & v_active;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        h_cnt <= 16'd0;
    else if (h_cnt == H_TOTAL - 16'd1)
        h_cnt <= 16'd0;
    else
        h_cnt <= h_cnt + 16'd1;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        v_cnt <= 16'd0;
    else if (h_cnt == H_FP - 16'd1) begin
        if (v_cnt == V_TOTAL - 16'd1)
            v_cnt <= 16'd0;
        else
            v_cnt <= v_cnt + 16'd1;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        hs_reg <= 1'b0;
    else if (h_cnt == H_FP - 16'd1)
        hs_reg <= HS_POL;
    else if (h_cnt == H_FP + H_SYNC - 16'd1)
        hs_reg <= ~HS_POL;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        h_active <= 1'b0;
    else if (h_cnt == H_ACT_BEG)
        h_active <= 1'b1;
    else if (h_cnt == H_TOTAL - 16'd1)
        h_active <= 1'b0;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        vs_reg <= 1'b0;
    else if ((v_cnt == V_FP - 16'd1) && (h_cnt == H_FP - 16'd1))
        vs_reg <= VS_POL;
    else if ((v_cnt == V_FP + V_SYNC - 16'd1) && (h_cnt == H_FP - 16'd1))
        vs_reg <= ~VS_POL;
end

always @(posedge clk or posedge rst) begin
    if (rst)
        v_active <= 1'b0;
    else if ((v_cnt == V_ACT_BEG) && (h_cnt == H_FP - 16'd1))
        v_active <= 1'b1;
    else if ((v_cnt == V_TOTAL - 16'd1) && (h_cnt == H_FP - 16'd1))
        v_active <= 1'b0;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst)
        x_r <= 16'd0;
    else if (h_cnt == H_TOTAL - 16'd1)
        x_r <= 16'd0;
    else if (h_cnt >= H_ACT_BEG)
        x_r <= h_cnt - H_ACT_BEG;
end

always @(posedge clk or posedge rst) begin
    if (rst)
        y_r <= 16'd0;
    else if ((v_cnt == V_TOTAL - 16'd1) && (h_cnt == H_FP - 16'd1))
        y_r <= 16'd0;
    else if ((v_cnt >= V_ACT_BEG) && (h_cnt == H_FP - 16'd1))
        y_r <= v_cnt - V_ACT_BEG;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [2:0]  hs_d;
reg [2:0]  vs_d;
reg [2:0]  de_d;
reg [15:0] x_d0, x_d1, x_d2;
reg [15:0] y_d0, y_d1, y_d2;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        hs_d <= 3'b0;
        vs_d <= 3'b0;
        de_d <= 3'b0;
    end else begin
        hs_d <= {hs_d[1:0], hs_reg};
        vs_d <= {vs_d[1:0], vs_reg};
        de_d <= {de_d[1:0], video_active};
    end
end

always @(posedge clk or posedge rst) begin
    if (rst) begin
        x_d0 <= 16'd0; x_d1 <= 16'd0; x_d2 <= 16'd0;
        y_d0 <= 16'd0; y_d1 <= 16'd0; y_d2 <= 16'd0;
    end else begin
        x_d0 <= x_r; x_d1 <= x_d0; x_d2 <= x_d1;
        y_d0 <= y_r; y_d1 <= y_d0; y_d2 <= y_d1;
    end
end

assign hs = hs_d[2];
assign vs = vs_d[2];
assign de = de_d[2];
assign x  = x_d2;
assign y  = y_d2;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg vs_raw_d0;

always @(posedge clk or posedge rst) begin
    if (rst)
        vs_raw_d0 <= 1'b0;
    else
        vs_raw_d0 <= vs_reg;
end

always @(posedge clk or posedge rst) begin
    if (rst)
        read_req <= 1'b0;
    else if (vs_raw_d0 & ~vs_reg)
        read_req <= 1'b1;
    else if (read_req_ack)
        read_req <= 1'b0;
end

endmodule
