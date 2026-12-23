`include "../user_source/hdl_source/params/display_params.vh"

module spi_flash #(
    parameter CLK_FREQ_HZ = 50_000_000,
    parameter SCK_HZ      = 6_250_000,
    parameter POLL_MS     = 1000,
    parameter READ_ONLY   = 0,
    parameter POLL_TO = (CLK_FREQ_HZ / 1000) * POLL_MS
)(
    input  wire        clk,
    input  wire        rst,

    input  wire        i_req,
    input  wire [1:0]  i_cmd,
    input  wire [23:0] i_addr,
    input  wire [15:0] i_len,

    output wire        o_busy,
    output wire        o_done,
    output reg         o_err,

    output wire        o_vld,
    output wire [7:0]  o_data,

    input  wire        i_wvld,
    input  wire [7:0]  i_wdata,
    output wire        o_wrdy,

    output wire        o_cs_n,
    output wire        o_sck,
    output wire        o_mosi,
    input  wire        i_miso,
    output wire        o_hold_n,
    output wire        o_wp_n,
    output wire [3:0]  o_dbg_st
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [1:0]  CMD_ID   = 2'd0,
                  CMD_READ = 2'd1,
                  CMD_PP   = 2'd2,
                  CMD_SE   = 2'd3;

localparam [7:0]  OP_WREN = 8'h06,
                  OP_RDSR = 8'h05,
                  OP_RDID = 8'h9F,
                  OP_READ = 8'h03,
                  OP_PP   = 8'h02,
                  OP_SE   = 8'h20;

localparam integer DIV = (CLK_FREQ_HZ / (2 * SCK_HZ)) - 1;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [2:0]  S_IDLE = 3'd0,
                  S_WREN = 3'd1,
                  S_GAP  = 3'd2,
                  S_RUN  = 3'd3,
                  S_END  = 3'd4,
                  S_POLL = 3'd5,
                  S_FIN  = 3'd6;

reg  [2:0]  st;
reg  [1:0]  cmd_r;
reg  [23:0] addr_r;
reg  [15:0] len_r;
reg  [16:0] cnt;
reg         cs_n_r;
reg  [1:0]  gap;
localparam [1:0] P_CMD = 2'd0, P_STA = 2'd1, P_END = 2'd2;
reg  [1:0]  poll_ph;
reg  [2:0]  pend;
reg  [31:0] to_cnt;
reg         id_ff;
reg         busy_seen;
reg  [1:0]  pgap;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [16:0] hdr_len = (cmd_r == CMD_ID) ? 17'd1 : 17'd4;
wire [16:0] pay_len = (cmd_r == CMD_ID) ? 17'd3 :
                      (cmd_r == CMD_SE) ? 17'd0 : ({1'b0, len_r} + 17'd1);
wire [16:0] total   = hdr_len + pay_len;

wire in_pay   = (cnt >= hdr_len);
wire is_read  = (cmd_r == CMD_ID) || (cmd_r == CMD_READ);
wire is_write = (cmd_r == CMD_PP);
wire busy_cmd = (READ_ONLY == 0) && (is_write || (cmd_r == CMD_SE));

function [7:0] opcode_of;
    input [1:0] c;
    begin
        opcode_of = (c == CMD_ID)   ? OP_RDID :
                    (c == CMD_READ) ? OP_READ :
                    (c == CMD_PP)   ? OP_PP   : OP_SE;
    end
endfunction

function [7:0] byte_at;
    input [16:0] i;
    input [7:0]  wd;
    begin
        if      (i >= hdr_len) byte_at = is_write ? wd : 8'h00;
        else if (i == 17'd0)   byte_at = opcode_of(cmd_r);
        else if (i == 17'd1)   byte_at = addr_r[23:16];
        else if (i == 17'd2)   byte_at = addr_r[15:8];
        else                   byte_at = addr_r[7:0];
    end
endfunction

wire [7:0] spi_din = (st == S_WREN)                        ? OP_WREN :
                     (st == S_POLL && poll_ph == P_CMD)    ? OP_RDSR :
                     (st == S_POLL)                        ? 8'h00   :
                                                             byte_at(cnt, i_wdata);

wire in_poll_cmd = (st == S_POLL) && (poll_ph == P_CMD) && (pgap >= 2'd3);
wire in_poll_sta = (st == S_POLL) && (poll_ph == P_STA);

wire feed_ok = is_write ? i_wvld : 1'b1;
wire want    = (st == S_WREN)                   ? 1'b1 :
               (st == S_RUN) && (cnt < total)   ? feed_ok :
               (in_poll_cmd || in_poll_sta)     ? 1'b1 : 1'b0;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire       spi_ack;
wire [7:0] spi_rx;

spi_master u_spi (
    .sys_clk  (clk),
    .rst      (rst),
    .nCS      (),
    .DCLK     (o_sck),
    .MOSI     (o_mosi),
    .MISO     (i_miso),
    .CPOL     (1'b0),
    .CPHA     (1'b0),
    .nCS_ctrl (1'b0),
    .clk_div  (DIV[15:0]),
    .wr_req   (want),
    .wr_ack   (spi_ack),
    .data_in  (spi_din),
    .data_out (spi_rx)
);

assign o_cs_n   = cs_n_r;
assign o_hold_n = 1'b1;
assign o_wp_n   = 1'b1;

assign o_vld  = spi_ack && (st == S_RUN) && in_pay && is_read;
assign o_data = spi_rx;
assign o_wrdy = spi_ack && (st == S_RUN) && in_pay && is_write;

assign o_busy = (st != S_IDLE);
assign o_done = (st == S_FIN);
assign o_dbg_st = {busy_seen, st};

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst) begin
        st      <= S_IDLE;
        cmd_r   <= CMD_ID;
        addr_r  <= 24'd0;
        len_r   <= 16'd0;
        cnt     <= 17'd0;
        cs_n_r  <= 1'b1;
        gap     <= 2'd0;
        poll_ph <= P_CMD;
        pend    <= 3'd0;
        to_cnt  <= 32'd0;
        id_ff   <= 1'b0;
        o_err   <= 1'b0;
        busy_seen <= 1'b0;
        pgap    <= 2'd0;
    end else begin
        case (st)
        S_IDLE: begin
            cmd_r  <= i_req ? i_cmd  : cmd_r;
            addr_r <= i_req ? i_addr : addr_r;
            len_r  <= i_req ? i_len  : len_r;
            cnt    <= 17'd0;
            gap    <= 2'd0;
            id_ff  <= i_req ? 1'b1 : id_ff;
            o_err  <= i_req ? 1'b0 : o_err;
            busy_seen <= i_req ? 1'b0 : busy_seen;
            if (i_req) begin
                if ((READ_ONLY == 0) && (i_cmd == CMD_PP || i_cmd == CMD_SE)) begin
                    cs_n_r <= 1'b0;
                    st     <= S_WREN;
                end else begin
                    cs_n_r <= 1'b0;
                    st     <= S_RUN;
                end
            end
        end

        S_WREN: begin
            if (spi_ack) begin
                cs_n_r <= 1'b1;
                gap    <= 2'd0;
                st     <= S_GAP;
            end
        end

        S_GAP: begin
            if (gap == 2'd2) begin
                cs_n_r <= 1'b0;
                st     <= S_RUN;
            end else begin
                gap <= gap + 2'd1;
            end
        end

        S_RUN: begin
            if (spi_ack) begin
                cnt <= cnt + 17'd1;
                if (cmd_r == CMD_ID && in_pay && (spi_rx != 8'hFF)) id_ff <= 1'b0;
                if ((cnt + 17'd1) >= total) st <= S_END;
            end
        end

        S_END: begin
            cs_n_r  <= 1'b1;
            poll_ph <= P_CMD;
            pend    <= 3'd0;
            to_cnt  <= 32'd0;
            pgap    <= 2'd0;
            st      <= busy_cmd ? S_POLL : S_FIN;
        end

        S_POLL: begin
            case (poll_ph)
            P_CMD: begin
                if (pgap < 2'd3) begin
                    pgap <= pgap + 2'd1;
                end else begin
                    cs_n_r <= 1'b0;
                    if (spi_ack) poll_ph <= P_STA;
                end
            end
            P_STA: begin
                if (spi_ack) begin poll_ph <= P_END; pend <= 3'd0; end
            end
            default: begin
                cs_n_r <= 1'b1;
                if (spi_rx[0]) busy_seen <= 1'b1;
                if (pend != 3'd3) begin
                    pend <= pend + 3'd1;
                end else if (spi_rx[0] == 1'b0) begin
                    st <= S_FIN;
                end else if (to_cnt >= POLL_TO[31:0]) begin
                    o_err  <= 1'b1;
                    st     <= S_FIN;
                end else begin
                    to_cnt  <= to_cnt + 32'd1;
                    pgap    <= 2'd0;
                    poll_ph <= P_CMD;
                end
            end
            endcase
        end

        S_FIN: begin
            cs_n_r <= 1'b1;
            if (cmd_r == CMD_ID && id_ff) o_err <= 1'b1;
            st     <= S_IDLE;
        end

        default: st <= S_IDLE;
        endcase
    end
end

endmodule
