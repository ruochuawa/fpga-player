`include "../user_source/hdl_source/params/display_params.vh"

module gif_cfg (
    input  wire        clk,
    input  wire        rst_all,
    input  wire        rst_n,

    input  wire [2:0]        i_sel,
    input  wire              i_logo_mode,
    input  wire signed [2:0] i_br,
    input  wire [2:0]        i_ct,
    input  wire              i_dir,
    input  wire [2:0]        i_vol,
    input  wire              i_sub,
    input  wire              i_ts,
    input  wire              i_wave,
    input  wire              i_edit,
    input  wire              i_save_strobe,

    input  wire        i_rest_vld,
    input  wire [7:0]  i_rest_idx,
    input  wire [7:0]  i_rest_byte,

    output wire [127:0] o_tbl,
    output wire [2:0]   o_last_sel,
    output wire [2:0]   o_rest_sel,
    output wire         o_valid,
    output wire         o_save_en_rest,
    output reg          o_save_en_load,

    output reg          o_rest_commit,

    output wire signed [2:0] o_br,
    output wire [2:0]        o_ct,
    output wire              o_dir,
    output wire [2:0]        o_vol,
    output wire              o_sub,
    output wire              o_ts,
    output wire              o_wave
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [7:0] ta [0:7];     // {br, ct, 2'b0}
reg [7:0] tb [0:7];     // {vol, dir, sub, ts, wave, 1'b0}
reg [2:0] last_sel;
reg [2:0] rest_sel;
reg       rest_en;

localparam signed [2:0] BR_DFLT = `V2_ADJ_BR_DFLT;
localparam        [2:0] CT_DFLT = `V2_ADJ_CT_DFLT;

wire [7:0] ta_def = {BR_DFLT, CT_DFLT, 2'b00};
wire [7:0] tb_def = {`V2_VOL_DFLT, 1'b0, 1'b1, 1'b1, 1'b1, 1'b0};
wire       ta_ok  = (i_rest_byte != 8'hFF) &&
                    (i_rest_byte[7:5] != 3'b011) && (i_rest_byte[7:5] != 3'b100) &&
                    (i_rest_byte[4:2] <= 3'd4);
wire       tb_ok  = (i_rest_byte != 8'hFF) && (i_rest_byte[7:5] <= 3'd3);

integer k;
always @(posedge clk or negedge rst_n) begin
    if (!rst_n) begin
        last_sel <= 3'd0;
        rest_sel <= 3'd0;
        rest_en  <= 1'b0;
        for (k = 0; k < 8; k = k + 1) begin
            ta[k] <= {BR_DFLT, CT_DFLT, 2'b00};
            tb[k] <= {`V2_VOL_DFLT, 1'b0, 1'b1, 1'b1, 1'b1, 1'b0};
        end
    end else if (i_rest_vld && (i_rest_idx >= 8'd102) && (i_rest_idx <= 8'd118)) begin
        if (i_rest_idx == 8'd102) begin
            rest_sel <= i_rest_byte[2:0];
            rest_en  <= i_rest_byte[3];
        end else if (rest_en && i_rest_idx[0])          // 103,105,...117 → ta
            ta[(i_rest_idx - 8'd103) >> 1] <= ta_ok ? i_rest_byte : ta_def;
        else if (rest_en)                               // 104,106,...118 → tb
            tb[(i_rest_idx - 8'd103) >> 1] <= tb_ok ? i_rest_byte : tb_def;
    end else if (i_logo_mode) begin
        last_sel <= i_sel;
        if (i_edit || i_save_strobe) begin
            ta[i_sel] <= {i_br, i_ct, 2'b00};
            tb[i_sel] <= {i_vol, i_dir, i_sub, i_ts, i_wave, 1'b0};
        end
    end
end

assign o_tbl = {tb[7], ta[7], tb[6], ta[6], tb[5], ta[5], tb[4], ta[4],
                tb[3], ta[3], tb[2], ta[2], tb[1], ta[1], tb[0], ta[0]};

assign o_last_sel = last_sel;
assign o_rest_sel = rest_sel;

wire [7:0] va = ta[i_sel];
wire [7:0] vb = tb[i_sel];
assign o_br   = va[7:5];
assign o_ct   = va[4:2];
assign o_vol  = vb[7:5];
assign o_dir  = vb[4];
assign o_sub  = vb[3];
assign o_ts   = vb[2];
assign o_wave = vb[1];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg magic_g, magic_s;
reg valid_r;
always @(posedge clk or posedge rst_all) begin
    if (rst_all) begin
        magic_g <= 1'b0; magic_s <= 1'b0;
        valid_r <= 1'b0; o_rest_commit <= 1'b0; o_save_en_load <= 1'b0;
    end else begin
        o_rest_commit <= 1'b0; o_save_en_load <= 1'b0;
        if (i_rest_vld) begin
            if (i_rest_idx == 8'd100) magic_g <= (i_rest_byte == 8'h47);   // 'G'
            if (i_rest_idx == 8'd102) o_save_en_load <= 1'b1;
            if (i_rest_idx == 8'd101) begin
                magic_s <= (i_rest_byte == 8'h53);                          // 'S'
                valid_r <= magic_g && (i_rest_byte == 8'h53);
            end
            if (i_rest_idx == 8'd118 && magic_g && magic_s && rest_en)
                o_rest_commit <= 1'b1;
        end
    end
end
assign o_valid = valid_r;
assign o_save_en_rest = rest_en;

endmodule
