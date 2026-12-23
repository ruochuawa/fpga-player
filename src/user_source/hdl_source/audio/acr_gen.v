`include "../user_source/hdl_source/params/display_params.vh"

module acr_gen #(
    parameter PIX_CLK_HZ = `V2_PIX_CLK_HZ,
    parameter AUDIO_FS   = `V2_AUDIO_FS,
    parameter ACR_N      = `V2_ACR_N,
    parameter ACC_W      = 32
)(
    input  wire            I_clk,
    input  wire            I_rst,

    output wire            O_tick,
    output reg             O_acr_valid,
    output reg  [19:0]     O_acr_cts,
    output reg  [19:0]     O_acr_n,
    output reg             O_cts_anomaly
);

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    localparam [ACC_W-1:0] FS_INC  = AUDIO_FS[ACC_W-1:0];
    localparam [ACC_W-1:0] PIX_MOD = PIX_CLK_HZ[ACC_W-1:0];

    reg  [ACC_W-1:0] acc;
    wire [ACC_W-1:0] acc_nxt = acc + FS_INC;
    wire             tick    = (acc_nxt >= PIX_MOD);

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    localparam integer AUDIO_DIV = ACR_N >> 7;

    reg  [7:0] tick_cnt;
    wire       acr_evt     = tick && (tick_cnt == AUDIO_DIV[7:0] - 8'd1);
    wire [7:0] tick_cnt_d  = acr_evt ? 8'd0 : (tick ? tick_cnt + 8'd1 : tick_cnt);

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    localparam integer FS_X128    = AUDIO_FS * 128;        // 6_144_000
    localparam integer PIX_DIV    = FS_X128 / ACR_N;       // 1000
    localparam integer CTS_EXPECT = PIX_CLK_HZ / PIX_DIV;  // 25000

    localparam [19:0]  CTS_MIN = CTS_EXPECT[19:0] - 20'd1;
    localparam [19:0]  CTS_MAX = CTS_EXPECT[19:0] + 20'd1;

    reg [19:0] cts_cnt;
    wire [19:0] cts_now = cts_cnt + 20'd1;

    always @(posedge I_clk or posedge I_rst) begin
        if (I_rst) begin
            acc           <= {ACC_W{1'b0}};
            tick_cnt      <= 8'd0;
            cts_cnt       <= 20'd0;
            O_acr_valid   <= 1'b0;
            O_acr_cts     <= 20'd0;
            O_acr_n       <= 20'd0;
            O_cts_anomaly <= 1'b0;
        end else begin
            acc      <= tick ? (acc_nxt - PIX_MOD) : acc_nxt;
            tick_cnt <= tick_cnt_d;

            cts_cnt <= acr_evt ? 20'd0 : cts_now;

            O_acr_valid <= acr_evt;
            if (acr_evt) begin
                O_acr_cts <= cts_now;
                O_acr_n   <= ACR_N[19:0];
            end else begin
                O_acr_cts <= 20'd0;
                O_acr_n   <= 20'd0;
            end

            if (acr_evt)
                O_cts_anomaly <= (cts_now < CTS_MIN) || (cts_now > CTS_MAX);
        end
    end

    assign O_tick = tick;

endmodule
