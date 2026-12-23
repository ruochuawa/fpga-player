module key_press_debounce #(
    parameter integer CLK_FREQ_HZ = 100_000_000,
    parameter integer DEBOUNCE_MS = 20,
    parameter integer LONG_MS     = 1000,
    parameter integer INST_ID     = 0,
    parameter integer USE_MS_TICK = 0
)(
    input  wire clk,
    input  wire rst,
    input  wire i_ms_tick,
    input  wire button_in,
    output reg  press_pulse,
    output reg  short_pulse,
    output reg  long_pulse
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer CYC_PER_MS      = (CLK_FREQ_HZ / 1000 < 1) ? 1 : (CLK_FREQ_HZ / 1000);
localparam integer DEBOUNCE_CYCLES = CYC_PER_MS * DEBOUNCE_MS;
localparam integer LONG_CYCLES     = CYC_PER_MS * LONG_MS;
localparam integer INST_TAG = INST_ID;
localparam [31:0]  DEB_N  = (DEBOUNCE_CYCLES < 1) ? 32'd1 : DEBOUNCE_CYCLES;
localparam [31:0]  LONG_N = (LONG_CYCLES     < 1) ? 32'd1 : LONG_CYCLES;
localparam integer DEB_MS = (DEBOUNCE_MS < 1) ? 1 : DEBOUNCE_MS;
localparam integer LNG_MS = (LONG_MS     < 1) ? 1 : LONG_MS;

function integer clog2u;
    input integer v;
    integer i;
    begin clog2u = 0; for (i = v - 1; i > 0; i = i >> 1) clog2u = clog2u + 1; end
endfunction
localparam integer DEB_BITS = (DEB_MS < 2) ? 1 : clog2u(DEB_MS);
localparam integer LNG_BITS = (LNG_MS < 2) ? 1 : clog2u(LNG_MS);

localparam integer MS_MODE = (USE_MS_TICK != 0) && (DEBOUNCE_MS >= 1) && (LONG_MS >= 1);

reg [15:0] tick_cnt;
reg        tick_r;
always @(posedge clk or posedge rst) begin
    if (rst) begin
        tick_cnt <= 16'd0; tick_r <= 1'b0;
    end else if (!MS_MODE) begin
        if (tick_cnt >= (CYC_PER_MS - 1)) begin
            tick_cnt <= 16'd0; tick_r <= 1'b1;
        end else begin
            tick_cnt <= tick_cnt + 16'd1; tick_r <= 1'b0;
        end
    end else begin
        tick_cnt <= 16'd0; tick_r <= 1'b0;
    end
end
wire ms_tick = MS_MODE ? i_ms_tick : tick_r;

reg button_sync0;
reg button_sync1;
reg button_stable;
localparam integer CNT_W = MS_MODE ? DEB_BITS : 32;
localparam integer HLD_W = MS_MODE ? LNG_BITS : 32;
reg [CNT_W-1:0] cnt;
reg [HLD_W-1:0] hold_cnt;
reg        long_fired;

wire              tick_en = MS_MODE ? ms_tick : 1'b1;
localparam [31:0] DEB_TH  = MS_MODE ? DEB_MS : DEB_N;
localparam [31:0] LNG_TH  = MS_MODE ? (LNG_MS - 1) : LONG_N;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        button_sync0  <= 1'b1;
        button_sync1  <= 1'b1;
        button_stable <= 1'b1;
        cnt           <= 32'd0;
        press_pulse   <= 1'b0;
        short_pulse   <= 1'b0;
        long_pulse    <= 1'b0;
        hold_cnt      <= 32'd0;
        long_fired    <= 1'b0;
    end else begin
        button_sync0 <= button_in;
        button_sync1 <= button_sync0;
        press_pulse  <= 1'b0;
        short_pulse  <= 1'b0;
        long_pulse   <= 1'b0;

        if (button_sync1 == button_stable) begin
            cnt <= 32'd0;
            if ((button_stable == 1'b0) && !long_fired && tick_en) begin
                if (hold_cnt >= LNG_TH) begin
                    long_pulse <= 1'b1;
                    long_fired <= 1'b1;
                end else begin
                    hold_cnt <= hold_cnt + 32'd1;
                end
            end
        end else begin
            if (tick_en) begin
                if (cnt >= DEB_TH - 32'd1) begin
                    if (button_stable && !button_sync1) begin
                        press_pulse <= 1'b1;
                        hold_cnt    <= 32'd0;
                        long_fired  <= 1'b0;
                    end else begin
                        if (!long_fired) short_pulse <= 1'b1;
                    end
                    button_stable <= button_sync1;
                    cnt           <= 32'd0;
                end else begin
                    cnt <= cnt + 32'd1;
                end
            end
        end
    end
end

endmodule
