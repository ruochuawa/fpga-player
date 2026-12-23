`include "../user_source/hdl_source/params/display_params.vh"

module osd_layer #(
    parameter PANEL_W  = `V2_H_ACTIVE,          // 640
    parameter PANEL_H  = `V2_V_ACTIVE           // 480
)(
    input  wire        clk,             // video_clk 25MHz
    input  wire        rst,

    input  wire        i_de,
    input  wire        i_vs,
    input  wire [23:0] i_rgb,
    input  wire        i_en,

    input  wire        i_wr_en,
    input  wire [8:0]  i_wr_col,
    input  wire [7:0]  i_wr_h,

    output wire [23:0] o_rgb,           // = vout_data_osd
    output wire        o_front_buf,
    output wire        o_cover
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [7:0] layer_ram [0:`V2_OSD_RAM_DEPTH-1] ;  /* fehdl force_ram=1, ram_style="bram"*/

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg  [9:0] x;       // 0..639
reg  [8:0] y;       // 0..479
reg        de_d;
reg        vs_d;
reg        front_buf;

wire vs_start = vs_d & ~i_vs;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        x <= 10'd0; y <= 9'd0; de_d <= 1'b0; vs_d <= 1'b0; front_buf <= 1'b0;
    end else begin
        de_d <= i_de;
        vs_d <= i_vs;

        if (vs_start)         y <= 9'd0;
        else if (de_d & ~i_de) y <= y + 9'd1;

        if (!i_de)                 x <= 10'd0;
        else if (x != PANEL_W-1)   x <= x + 10'd1;

        if (vs_start)         front_buf <= ~front_buf;
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [10:0] x1  = {1'b0, x} + 11'd1;
wire [8:0]  col = x1[9:1];
wire [9:0]  rd_addr = {front_buf, col};

reg  [7:0]  rd_h;

always @(posedge clk) begin
    rd_h <= layer_ram[rd_addr];
end

wire [9:0] sum   = {1'b0, y} + {2'b0, rd_h};
wire       cover = i_en & i_de & (sum >= PANEL_H[9:0]);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [9:0]  up  = PANEL_H[9:0] - {1'b0, y};
wire [6:0]  u7  = up[6:0];
// ---------------------------------------------------------------------------
wire [5:0]  hi = rd_h[6:1];
reg  [12:0] rcp;                               // ≈ 4096 / h′
always @* begin
    case (hi)
        6'd 0: rcp = 13'd2048;
        6'd 1: rcp = 13'd2048;
        6'd 2: rcp = 13'd1024;
        6'd 3: rcp = 13'd 683;
        6'd 4: rcp = 13'd 512;
        6'd 5: rcp = 13'd 410;
        6'd 6: rcp = 13'd 341;
        6'd 7: rcp = 13'd 293;
        6'd 8: rcp = 13'd 256;
        6'd 9: rcp = 13'd 228;
        6'd10: rcp = 13'd 205;
        6'd11: rcp = 13'd 186;
        6'd12: rcp = 13'd 171;
        6'd13: rcp = 13'd 158;
        6'd14: rcp = 13'd 146;
        6'd15: rcp = 13'd 137;
        6'd16: rcp = 13'd 128;
        6'd17: rcp = 13'd 120;
        6'd18: rcp = 13'd 114;
        6'd19: rcp = 13'd 108;
        6'd20: rcp = 13'd 102;
        6'd21: rcp = 13'd  98;
        6'd22: rcp = 13'd  93;
        6'd23: rcp = 13'd  89;
        6'd24: rcp = 13'd  85;
        6'd25: rcp = 13'd  82;
        6'd26: rcp = 13'd  79;
        6'd27: rcp = 13'd  76;
        6'd28: rcp = 13'd  73;
        6'd29: rcp = 13'd  71;
        6'd30: rcp = 13'd  68;
        6'd31: rcp = 13'd  66;
        6'd32: rcp = 13'd  64;
        6'd33: rcp = 13'd  62;
        6'd34: rcp = 13'd  60;
        6'd35: rcp = 13'd  59;
        6'd36: rcp = 13'd  57;
        6'd37: rcp = 13'd  55;
        6'd38: rcp = 13'd  54;
        6'd39: rcp = 13'd  53;
        6'd40: rcp = 13'd  51;
        default: rcp = 13'd51;
    endcase
end

wire [19:0] gp = {6'd0, u7} * rcp;
wire [13:0] g14 = gp[19:4];                    // >>4 → 0..~1024
wire [7:0]  g   = (g14 > 14'd255) ? 8'd255 : g14[7:0];
wire [3:0]  gi  = g[7:4];

reg  [23:0] col_rgb;
always @* begin
    case (gi)
        4'd 0: col_rgb = 24'h00FFFF;   // R= 0 G=255
        4'd 1: col_rgb = 24'h00EAFF;   // R= 0 G=234
        4'd 2: col_rgb = 24'h00D6FF;   // R= 0 G=214
        4'd 3: col_rgb = 24'h00C1FF;   // R= 0 G=193
        4'd 4: col_rgb = 24'h00ACFF;   // R= 0 G=172
        4'd 5: col_rgb = 24'h0097FF;   // R= 0 G=151
        4'd 6: col_rgb = 24'h0083FF;   // R= 0 G=131
        4'd 7: col_rgb = 24'h006EFF;   // R= 0 G=110
        4'd 8: col_rgb = 24'h006EFF;   // R= 0 G=110
        4'd 9: col_rgb = 24'h185EFF;   // R= 24 G= 94
        4'd10: col_rgb = 24'h314FFF;   // R= 49 G= 79
        4'd11: col_rgb = 24'h493FFF;   // R= 73 G= 63
        4'd12: col_rgb = 24'h612FFF;   // R= 97 G= 47
        4'd13: col_rgb = 24'h791FFF;   // R=121 G= 31
        4'd14: col_rgb = 24'h9210FF;   // R=146 G= 16
        4'd15: col_rgb = 24'hAA00FF;   // R=170 G= 0
        default: col_rgb = 24'hAA00FF;
    endcase
end

wire [9:0] mix_r = ({2'b0, col_rgb[23:16]} + {1'b0, col_rgb[23:16], 1'b0})
                 + {2'b0, i_rgb[23:16]};
wire [9:0] mix_g = ({2'b0, col_rgb[15: 8]} + {1'b0, col_rgb[15: 8], 1'b0})
                 + {2'b0, i_rgb[15: 8]};
wire [9:0] mix_b = ({2'b0, col_rgb[ 7: 0]} + {1'b0, col_rgb[ 7: 0], 1'b0})
                 + {2'b0, i_rgb[ 7: 0]};
wire [23:0] rgb_mix = {mix_r[9:`V2_OSD_ALPHA_SH], mix_g[9:`V2_OSD_ALPHA_SH],
                       mix_b[9:`V2_OSD_ALPHA_SH]};

assign o_rgb      = cover ? rgb_mix : i_rgb;
assign o_front_buf = front_buf;
assign o_cover     = cover;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg  [10:0] clr_cnt;
reg        clr_run;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        clr_cnt <= 11'd0;
        clr_run <= 1'b1;
    end else if (clr_run) begin
        if (clr_cnt >= `V2_OSD_RAM_DEPTH-1) clr_run <= 1'b0;
        else                                clr_cnt <= clr_cnt + 11'd1;
    end
end

wire        wr_en   = clr_run ? 1'b1 : i_wr_en;
wire [9:0]  wr_addr = clr_run ? clr_cnt[9:0] : {~front_buf, i_wr_col};
wire [7:0]  wr_data = clr_run ? 8'd0 : i_wr_h;

always @(posedge clk) begin
    if (wr_en) layer_ram[wr_addr] <= wr_data;
end

endmodule
