`include "../user_source/hdl_source/params/display_params.vh"

module page_ctrl #(
    parameter integer N_PAGE      = `V2_NUM_PAGES,
    parameter integer CLK_FREQ_HZ = 50_000_000,
    parameter integer DEBOUNCE_MS = 20,
    parameter integer LONG_MS     = 1000,
    parameter integer INST_ID     = 0
)(
    input  wire        clk,
    input  wire        rst,
    input  wire        i_key,
    input  wire        i_hold,

    output reg  [3:0]  o_page,
    output wire        o_key_long,
    output wire        o_key_short
);

wire key_short;

key_press_debounce #(
    .CLK_FREQ_HZ (CLK_FREQ_HZ),
    .DEBOUNCE_MS (DEBOUNCE_MS),
    .LONG_MS     (LONG_MS),
    .INST_ID     (INST_ID)
) u_key3 (
    .clk         (clk),
    .rst         (rst),
    .i_ms_tick   (1'b0),
    .button_in   (i_key),
    .press_pulse (),
    .short_pulse (key_short),
    .long_pulse  (o_key_long)
);

assign o_key_short = key_short;

localparam [3:0] PAGE_MAX = N_PAGE[3:0] - 4'd1;

always @(posedge clk or posedge rst) begin
    if (rst)                        o_page <= 4'd0;
    else if (key_short && !i_hold) o_page <= (o_page == PAGE_MAX) ? 4'd0 : o_page + 4'd1;
end

endmodule
