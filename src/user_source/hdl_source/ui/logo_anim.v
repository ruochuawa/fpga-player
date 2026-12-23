module logo_anim #(
    parameter integer CLK_FREQ_HZ = 50_000_000,
    parameter integer GAP_MS      = 70,
    parameter integer PULSE_MS    = 30
)(
    input  wire clk,            // sd_card_clk (50MHz)
    input  wire rst,
    input  wire i_active,
    input  wire i_pending,      // bmp_loader.o_next_req_pending
    output reg  o_key_low
);

localparam integer GAP_CYC   = (CLK_FREQ_HZ / 1000) * GAP_MS;
localparam integer PULSE_CYC = (CLK_FREQ_HZ / 1000) * PULSE_MS;

reg [25:0] cnt;
reg        active_d;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        cnt       <= 26'd0;
        active_d  <= 1'b0;
        o_key_low <= 1'b0;
    end else if (!i_active) begin
        cnt       <= 26'd0;
        active_d  <= 1'b0;
        o_key_low <= 1'b0;
    end else if (!active_d) begin
        active_d  <= 1'b1;
        cnt       <= GAP_CYC[25:0];
        o_key_low <= 1'b0;
    end else if (o_key_low) begin
        if (cnt == 26'd0) begin
            o_key_low <= 1'b0;
            cnt       <= GAP_CYC[25:0];
        end else begin
            cnt <= cnt - 26'd1;
        end
    end else if (i_pending) begin
        cnt <= GAP_CYC[25:0];
    end else if (cnt == 26'd0) begin
        o_key_low <= 1'b1;
        cnt       <= PULSE_CYC[25:0];
    end else begin
        cnt <= cnt - 26'd1;
    end
end

endmodule
