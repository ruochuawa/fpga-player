`include "../user_source/hdl_source/params/display_params.vh"

module audio_top #(
    parameter PIX_CLK_HZ = `V2_PIX_CLK_HZ,
    parameter AUDIO_FS   = `V2_AUDIO_FS,
    parameter ACR_N      = `V2_ACR_N
)(
    input  wire        I_pix_clk,
    input  wire        I_rst,

    input  wire        I_src_valid,
    input  wire [23:0] I_src_left,
    input  wire [23:0] I_src_right,

    output reg         O_audio_valid,
    output reg  [23:0] O_left,
    output reg  [23:0] O_right,
    output wire        O_acr_valid,
    output wire [19:0] O_acr_cts,
    output wire [19:0] O_acr_n,
    output wire        O_cts_anomaly,

    output wire        O_src_tick
);

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    wire tick;

    acr_gen #(
        .PIX_CLK_HZ (PIX_CLK_HZ),
        .AUDIO_FS   (AUDIO_FS),
        .ACR_N      (ACR_N)
    ) u_acr_gen (
        .I_clk         (I_pix_clk),
        .I_rst         (I_rst),
        .O_tick        (tick),
        .O_acr_valid   (O_acr_valid),
        .O_acr_cts     (O_acr_cts),
        .O_acr_n       (O_acr_n),
        .O_cts_anomaly (O_cts_anomaly)
    );

    // ------------------------------------------------------------------
    // ------------------------------------------------------------------
    reg [23:0] hold_l;
    reg [23:0] hold_r;
    reg        have_src;

    always @(posedge I_pix_clk or posedge I_rst) begin
        if (I_rst) begin
            hold_l         <= 24'd0;
            hold_r         <= 24'd0;
            have_src       <= 1'b0;
            O_audio_valid  <= 1'b0;
            O_left         <= 24'd0;
            O_right        <= 24'd0;
        end else begin
            if (I_src_valid) begin
                hold_l   <= I_src_left;
                hold_r   <= I_src_right;
                have_src <= 1'b1;
            end

            O_audio_valid <= tick;
            if (tick) begin
                O_left  <= have_src ? hold_l : 24'd0;
                O_right <= have_src ? hold_r : 24'd0;
            end
        end
    end

    assign O_src_tick = tick;

endmodule
