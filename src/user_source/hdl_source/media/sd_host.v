module sd_host #(
    parameter SPI_LOW_SPEED_DIV  = 248,
    parameter SPI_HIGH_SPEED_DIV = 0,
    parameter TIMEOUT_BIT        = 23,
    parameter PROBE_BIT          = 25
)(
    input             clk,
    input             rst,

    output            SD_nCS,
    output            SD_DCLK,
    output            SD_MOSI,
    input             SD_MISO,

    input             i_sec_read,
    input      [31:0] i_sec_addr,
    output     [7:0]  o_sec_data,
    output            o_sec_data_valid,
    output            o_sec_read_end,

    output            o_init_done,
    output            o_ccs_valid,
    output            o_card_type,
    output            o_busy,
    output            o_timeout,
    output            o_card_lost,
    output            o_reinit,
    output            o_probe_ok,
    output     [3:0]  o_state_code
);

wire        sd_sec_read_w;
wire [31:0] sec_addr_w;
wire        sd_init_done_w;
wire        ccs_valid_w;
wire        card_type_w;

reg         req_pending;
reg [TIMEOUT_BIT-1:0] to_cnt;

reg         card_lost;
reg  [3:0]  lost_cnt;
reg         byte_seen;
reg  [PROBE_BIT-1:0] probe_cnt;
reg         probe_active;
reg         probe_ok;
wire        sec_dv_w, sec_end_w;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------

wire probe_tick = card_lost && (probe_cnt == {PROBE_BIT{1'b1}});

always @(posedge clk or posedge rst) begin
    if (rst) begin
        probe_cnt <= {PROBE_BIT{1'b0}};
    end else if (!card_lost || probe_tick) begin
        probe_cnt <= {PROBE_BIT{1'b0}};
    end else begin
        probe_cnt <= probe_cnt + 1'b1;
    end
end

assign o_reinit = probe_tick;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        req_pending  <= 1'b0;
        probe_active <= 1'b0;
        to_cnt       <= {TIMEOUT_BIT{1'b0}};
    end else if (!req_pending) begin
        to_cnt <= {TIMEOUT_BIT{1'b0}};
        if (i_sec_read) begin
            req_pending  <= 1'b1;
            probe_active <= 1'b0;
        end else if (probe_tick) begin
            req_pending  <= 1'b1;
            probe_active <= 1'b1;
        end
    end else if (sec_dv_w || sec_end_w) begin
        req_pending  <= 1'b0;
        probe_active <= 1'b0;
    end else if (to_cnt == {TIMEOUT_BIT{1'b1}}) begin
        req_pending  <= 1'b0;
        probe_active <= 1'b0;
    end else begin
        to_cnt <= to_cnt + 1'b1;
    end
end

reg timeout_sticky;
always @(posedge clk or posedge rst) begin
    if (rst)
        timeout_sticky <= 1'b0;
    else if (req_pending && (to_cnt == {TIMEOUT_BIT{1'b1}}))
        timeout_sticky <= 1'b1;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam integer LOST_N = 8;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        lost_cnt  <= 4'd0;
        card_lost <= 1'b0;
        byte_seen <= 1'b0;
        probe_ok  <= 1'b0;
    end else if (card_lost && probe_active && sec_dv_w) begin
        card_lost <= 1'b0;
        lost_cnt  <= 4'd0;
        probe_ok  <= 1'b1;
    end else if (!card_lost) begin
        if (i_sec_read)        byte_seen <= 1'b0;
        if (o_sec_data_valid)  byte_seen <= 1'b1;
        if (o_sec_read_end) begin
            if (!byte_seen) begin
                if (lost_cnt >= LOST_N-1) card_lost <= 1'b1;
                else                      lost_cnt <= lost_cnt + 4'd1;
            end else begin
                lost_cnt <= 4'd0;
            end
        end
    end
end

assign sd_sec_read_w = req_pending;
assign sec_addr_w    = probe_active ? 32'd0 : i_sec_addr;
assign o_busy        = req_pending;
assign o_timeout     = timeout_sticky;
assign o_card_lost   = card_lost;
assign o_probe_ok    = probe_ok;
assign o_init_done   = sd_init_done_w;
assign o_ccs_valid   = ccs_valid_w;
assign o_card_type   = card_type_w;

assign o_sec_data_valid = card_lost ? 1'b0 : sec_dv_w;
assign o_sec_read_end   = card_lost ? 1'b0 : sec_end_w;

assign o_state_code  = !sd_init_done_w ? 4'h0 :
                       req_pending     ? 4'h2 :
                                         4'h1;

sd_card_top #(
    .SPI_LOW_SPEED_DIV  (SPI_LOW_SPEED_DIV ),
    .SPI_HIGH_SPEED_DIV (SPI_HIGH_SPEED_DIV)
) sd_card_top_m1(
    .clk                    (clk            ),
    .rst                    (rst            ),
    .SD_nCS                 (SD_nCS         ),
    .SD_DCLK                (SD_DCLK        ),
    .SD_MOSI                (SD_MOSI        ),
    .SD_MISO                (SD_MISO        ),
    .sd_init_done           (sd_init_done_w ),
    .sd_sec_read            (sd_sec_read_w  ),
    .sd_sec_read_addr       (sec_addr_w     ),
    .sd_sec_read_data       (o_sec_data     ),
    .sd_sec_read_data_valid (sec_dv_w         ),
    .sd_sec_read_end        (sec_end_w        ),
    .i_reinit               (o_reinit         ),
    .sd_sec_write           (1'b0           ),
    .sd_sec_write_addr      (32'd0          ),
    .sd_sec_write_data      (8'd0           ),
    .sd_sec_write_data_req  (               ),
    .sd_sec_write_end       (               ),
    .o_ccs_valid            (ccs_valid_w    ),
    .o_card_type            (card_type_w    )
);

endmodule
