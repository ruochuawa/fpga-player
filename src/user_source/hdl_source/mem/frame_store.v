`timescale 1ns/1ps

`include "../user_source/hdl_source/params/display_params.vh"

module frame_store #(
    parameter ADDR_BITS    = 21,
    parameter BURST_SIZE   = 256,
    parameter BURST_BITS   = 9,
    parameter FIFO_DEPTH   = 512,
    parameter FRAME_WIDTH  = `V2_H_ACTIVE,
    parameter FRAME_HEIGHT = `V2_V_ACTIVE,
    parameter TRANS_W      = `V2_TRANS_W,
    parameter TRANS_STEP   = `V2_TRANS_STEP
)(
    input                       rst,
    input                       mem_clk,
    input                       Sdr_init_done,
    input                       Sdr_init_ref_vld,
    input                       Sdr_busy,
    input                       Sdr_rd_en,
    input  [31:0]               Sdr_rd_dout,

    output                      App_rd_en,
    output [ADDR_BITS-1:0]      App_rd_addr,
    output                      App_wr_en,
    output [ADDR_BITS-1:0]      App_wr_addr,
    output [31:0]               App_wr_din,
    output [3:0]                App_wr_dm,

    input                       write_clk,
    input                       write_req,
    output                      write_req_ack,
    output                      write_finish,
    input                       write_en,
    input  [31:0]               write_data,
    input  [1:0]                write_buf_sel,
    input                       i_wr_vflip,
    input  [ADDR_BITS-1:0]      write_len,
    output [BURST_BITS-1:0]     o_wr_used,
    output [ADDR_BITS-1:0]      o_write_cnt,

    input                       read_clk,
    input                       read_req,
    output                      read_req_ack,
    output                      read_finish,
    input                       read_en,
    output [31:0]               read_data,
    input  [1:0]                read_buf_sel,
    input  [ADDR_BITS-1:0]      read_len,
    output [BURST_BITS-1:0]     o_rdusedw,
    output                      o_app_rd_busy,
    output                      o_wr_busy,
    output [1:0]                o_disp_sel,

    input                       i_trans_en,
    input  [1:0]                i_trans_old_sel,
    output                      o_trans_busy,
    output [9:0]                o_trans_boundary,
    output                      o_trans_done_pulse
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
function [ADDR_BITS-1:0] buf_base;
    input [1:0] sel;
    begin
        case (sel)
            2'd0:    buf_base = `V2_BUF0_ADDR;
            2'd1:    buf_base = `V2_BUF1_ADDR;
            2'd2:    buf_base = `V2_BUF2_ADDR;
            default: buf_base = `V2_BUF3_ADDR;
        endcase
    end
endfunction

localparam [ADDR_BITS-1:0] VFLIP_ROW0_OFF  = (FRAME_HEIGHT - 1) * FRAME_WIDTH;
localparam [ADDR_BITS-1:0] VFLIP_LINE_JUMP = (FRAME_WIDTH * 2) - 1;
localparam [15:0]          VFLIP_LAST_COL  = FRAME_WIDTH - 1;

localparam [BURST_BITS-1:0] BURST_SIZE_N = BURST_SIZE;
localparam [ADDR_BITS-1:0]  ZERO_A       = {ADDR_BITS{1'b0}};
reg vflip_lat;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [BURST_BITS-1:0] wr_fifo_rdusedw;
wire [BURST_BITS-1:0] wr_fifo_wrusedw;
reg                   wr_fifo_aclr;

wfifo_32_32_512 u_wr_fifo (
    .clkr       (mem_clk),
    .clkw       (write_clk),
    .rst        (wr_fifo_aclr),
    .we         (write_en),
    .re         (App_wr_en),
    .di         (write_data),
    .empty_flag (),
    .full_flag  (),
    .wrusedw    (wr_fifo_wrusedw),
    .rdusedw    (wr_fifo_rdusedw),
    .dout       (App_wr_din)
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [BURST_BITS-1:0] rd_fifo_wrusedw;
reg                   rd_fifo_aclr;

rfifo_32_32_512 u_rd_fifo (
    .clkr       (read_clk),
    .clkw       (mem_clk),
    .rst        (rd_fifo_aclr),
    .we         (Sdr_rd_en),
    .re         (read_en),
    .di         (Sdr_rd_dout),
    .empty_flag (),
    .full_flag  (),
    .wrusedw    (rd_fifo_wrusedw),
    .rdusedw    (),
    .dout       (read_data)
);

reg rd_grant, wr_grant;
reg rd_burst_done, wr_burst_done;


// ===========================================================================
// ===========================================================================
localparam W_IDLE  = 3'd0,
           W_ACK   = 3'd1,
           W_CHECK = 3'd2,
           W_WAIT  = 3'd3,
           W_END   = 3'd4;

reg [2:0]            w_state;
reg                  w_want;
reg [BURST_BITS-1:0] w_cur_len;
reg [ADDR_BITS-1:0]  w_remain;
reg [ADDR_BITS-1:0]  write_cnt;
wire [ADDR_BITS-1:0] w_left = w_remain - w_cur_len;
reg                  into_burst_r;
reg [ADDR_BITS-1:0]  wr_addr_r;
reg [15:0]           wr_col;

reg                  write_req_d0, write_req_d1, write_req_d2;
reg [ADDR_BITS-1:0]  write_len_d0, write_len_d1;
reg [1:0]            write_sel_d0, write_sel_d1;

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        write_req_d0 <= 1'b0;
        write_req_d1 <= 1'b0;
        write_req_d2 <= 1'b0;
        write_len_d0 <= ZERO_A;
        write_len_d1 <= ZERO_A;
        write_sel_d0 <= 2'd0;
        write_sel_d1 <= 2'd0;
    end else begin
        write_req_d0 <= write_req;
        write_req_d1 <= write_req_d0;
        write_req_d2 <= write_req_d1;
        write_len_d0 <= write_len;
        write_len_d1 <= write_len_d0;
        write_sel_d0 <= write_buf_sel;
        write_sel_d1 <= write_sel_d0;
    end
end

wire into_burst_now = (w_remain != ZERO_A) &&
                      ((w_remain <= wr_fifo_rdusedw) || (wr_fifo_rdusedw > BURST_SIZE_N));

always @(posedge mem_clk or posedge rst)
    if (rst) into_burst_r <= 1'b0;
    else     into_burst_r <= into_burst_now;

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        w_state      <= W_IDLE;
        w_want       <= 1'b0;
        w_cur_len    <= {BURST_BITS{1'b0}};
        w_remain     <= ZERO_A;
        write_cnt    <= ZERO_A;
        wr_fifo_aclr <= 1'b0;
        vflip_lat    <= 1'b0;
    end else begin
        case (w_state)
            W_IDLE: begin
                if (write_req_d2 && Sdr_init_done)
                    w_state <= W_ACK;
            end

            W_ACK: begin
                vflip_lat    <= i_wr_vflip;
                w_remain     <= write_len_d1;
                w_cur_len    <= (write_len_d1 > BURST_SIZE) ? BURST_SIZE_N
                                                            : write_len_d1[BURST_BITS-1:0];
                write_cnt    <= ZERO_A;
                wr_fifo_aclr <= 1'b1;
                if (write_req_d2 == 1'b0) begin
                    wr_fifo_aclr <= 1'b0;
                    w_state      <= W_CHECK;
                end
            end

            W_CHECK: begin
                if (write_req_d2)
                    w_state <= W_ACK;
                else if (into_burst_r)
                    w_state <= W_WAIT;
            end

            W_WAIT: begin
                w_want <= 1'b1;
                if (wr_burst_done) begin
                    w_want    <= 1'b0;
                    write_cnt <= write_cnt + w_cur_len;
                    w_remain  <= w_left;
                    if (write_req_d2) begin
                        w_state <= W_ACK;
                    end else if (w_left != ZERO_A) begin
                        w_cur_len <= (w_left > BURST_SIZE) ? BURST_SIZE_N
                                                           : w_left[BURST_BITS-1:0];
                        w_state   <= W_CHECK;
                    end else begin
                        w_state <= W_END;
                    end
                end
            end

            W_END: w_state <= W_IDLE;

            default: w_state <= W_IDLE;
        endcase
    end
end

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        wr_addr_r <= ZERO_A;
        wr_col    <= 16'd0;
    end else if (w_state == W_ACK) begin
        wr_addr_r <= buf_base(write_sel_d1) + (vflip_lat ? VFLIP_ROW0_OFF : ZERO_A);
        wr_col    <= 16'd0;
    end else if (App_wr_en) begin
        if (vflip_lat) begin
            if (wr_col == VFLIP_LAST_COL) begin
                wr_col    <= 16'd0;
                wr_addr_r <= wr_addr_r - VFLIP_LINE_JUMP;
            end else begin
                wr_col    <= wr_col + 16'd1;
                wr_addr_r <= wr_addr_r + 1'b1;
            end
        end else begin
            wr_addr_r <= wr_addr_r + 1'b1;
        end
    end
end

// ===========================================================================
// ===========================================================================
localparam R_IDLE  = 3'd0,
           R_ACK   = 3'd1,
           R_CHECK = 3'd2,
           R_WAIT  = 3'd3,
           R_END   = 3'd4;

reg [2:0]            r_state;
reg                  r_want;
reg [BURST_BITS-1:0] r_cur_len;
reg [ADDR_BITS-1:0]  r_remain;
reg [ADDR_BITS-1:0]  rd_addr_r;
wire [ADDR_BITS-1:0] r_left = r_remain - r_cur_len;
reg [1:0]            disp_sel_r;
reg                  fifo_room_r;

reg                  read_req_d0, read_req_d1, read_req_d2;
reg [ADDR_BITS-1:0]  read_len_d0, read_len_d1;
reg [1:0]            read_sel_d0, read_sel_d1;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [15:0] TRANS_W16    = TRANS_W;
localparam [15:0] TRANS_STEP16 = TRANS_STEP;

reg                  read_trans_en_d0,  read_trans_en_d1;
reg [1:0]            read_trans_old_d0, read_trans_old_d1;

reg                  trans_run;
reg [15:0]           b_next;
reg                  trans_lat;
reg [15:0]           b_lat;
reg [1:0]            sel_old_lat;

reg [15:0]           seg_remain;
reg                  seg_is_2;

reg [ADDR_BITS-1:0]  row_new_c, row_new_n;
reg [ADDR_BITS-1:0]  old_seg_c, old_seg_n;

wire [15:0] b_this       = read_trans_en_d1 ? 16'd0
                         : (trans_run ? b_next : TRANS_W16);
wire        trans_this   = read_trans_en_d1 | (trans_run & (b_next < TRANS_W16));
wire [1:0]  sel_old_this = read_trans_en_d1 ? read_trans_old_d1 : sel_old_lat;

wire [15:0] b_next_p     = (b_next > (TRANS_W16 - TRANS_STEP16)) ? TRANS_W16
                                                                 : (b_next + TRANS_STEP16);
wire        trans_run_p  = read_trans_en_d1 ? 1'b1
                         : (trans_run ? (b_next < TRANS_W16) : 1'b0);
wire        trans_done   = trans_run & ~trans_run_p;

wire [ADDR_BITS-1:0] seg_end_jump = seg_is_2
                                  ? ((b_lat == 16'd0) ? old_seg_n : row_new_n)
                                  : old_seg_c;
wire                 seg_last = trans_lat & (seg_remain == 16'd1);

reg  r_in_ack_r;
wire r_ack_first = (r_state == R_ACK) && !r_in_ack_r;

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        read_req_d0 <= 1'b0;
        read_req_d1 <= 1'b0;
        read_req_d2 <= 1'b0;
        read_len_d0 <= ZERO_A;
        read_len_d1 <= ZERO_A;
        read_sel_d0 <= 2'd0;
        read_sel_d1 <= 2'd0;
        read_trans_en_d0  <= 1'b0;
        read_trans_en_d1  <= 1'b0;
        read_trans_old_d0 <= 2'd0;
        read_trans_old_d1 <= 2'd0;
    end else begin
        read_req_d0 <= read_req;
        read_req_d1 <= read_req_d0;
        read_req_d2 <= read_req_d1;
        read_len_d0 <= read_len;
        read_len_d1 <= read_len_d0;
        read_sel_d0 <= read_buf_sel;
        read_sel_d1 <= read_sel_d0;
        read_trans_en_d0  <= i_trans_en;
        read_trans_en_d1  <= read_trans_en_d0;
        read_trans_old_d0 <= i_trans_old_sel;
        read_trans_old_d1 <= read_trans_old_d0;
    end
end

wire rd_fifo_room = (rd_fifo_wrusedw < (FIFO_DEPTH - BURST_SIZE));

always @(posedge mem_clk or posedge rst)
    if (rst) fifo_room_r <= 1'b0;
    else     fifo_room_r <= rd_fifo_room;

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        r_state      <= R_IDLE;
        r_want       <= 1'b0;
        r_cur_len    <= {BURST_BITS{1'b0}};
        r_remain     <= ZERO_A;
        disp_sel_r   <= 2'd0;
        rd_fifo_aclr <= 1'b0;
        trans_lat    <= 1'b0;
        trans_run    <= 1'b0;
        b_lat        <= TRANS_W16;
        b_next       <= TRANS_STEP16;
        sel_old_lat  <= 2'd0;
    end else begin
        case (r_state)
            R_IDLE: begin
                if (read_req_d2 && Sdr_init_done)
                    r_state <= R_ACK;
            end

            R_ACK: begin
                rd_fifo_aclr <= 1'b1;
                r_remain     <= read_len_d1;
                r_cur_len    <= (read_len_d1 > BURST_SIZE) ? BURST_SIZE_N
                                                           : read_len_d1[BURST_BITS-1:0];
                disp_sel_r   <= read_sel_d1;
                if (r_ack_first) begin
                    trans_lat   <= trans_this;
                    b_lat       <= b_this;
                    sel_old_lat <= sel_old_this;
                    trans_run   <= trans_run_p;
                    b_next      <= read_trans_en_d1 ? TRANS_STEP16 : b_next_p;
                end
                if (read_req_d2 == 1'b0) begin
                    rd_fifo_aclr <= 1'b0;
                    r_state      <= R_CHECK;
                end
            end

            R_CHECK: begin
                if (read_req_d2)
                    r_state <= R_ACK;
                else if (fifo_room_r && (r_remain != ZERO_A))
                    r_state <= R_WAIT;
            end

            R_WAIT: begin
                r_want <= 1'b1;
                if (rd_burst_done) begin
                    r_want   <= 1'b0;
                    r_remain <= r_left;
                    if (read_req_d2) begin
                        r_state <= R_ACK;
                    end else if (r_left != ZERO_A) begin
                        r_cur_len <= (r_left > BURST_SIZE) ? BURST_SIZE_N
                                                           : r_left[BURST_BITS-1:0];
                        r_state   <= R_CHECK;
                    end else begin
                        r_state <= R_END;
                    end
                end
            end

            R_END: r_state <= R_IDLE;

            default: r_state <= R_IDLE;
        endcase
    end
end

always @(posedge mem_clk or posedge rst)
    if (rst) r_in_ack_r <= 1'b0;
    else     r_in_ack_r <= (r_state == R_ACK);

always @(posedge mem_clk or posedge rst) begin
    if (rst) rd_addr_r <= ZERO_A;
    else if (r_ack_first) rd_addr_r <= (trans_this && (b_this == 16'd0))
                                       ? buf_base(sel_old_this)
                                       : buf_base(read_sel_d1);
    else if (App_rd_en) begin
        if (seg_last) rd_addr_r <= seg_end_jump;
        else          rd_addr_r <= rd_addr_r + 1'b1;
    end
end

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        seg_remain <= TRANS_W16;
        seg_is_2   <= 1'b0;
    end else if (r_ack_first) begin
        seg_remain <= (b_this == 16'd0) ? FRAME_WIDTH : b_this;
        seg_is_2   <= (b_this == 16'd0);
    end else if (App_rd_en && trans_lat && (r_state != R_ACK)) begin
        if (seg_remain == 16'd1) begin
            if (!seg_is_2) begin
                seg_is_2   <= 1'b1;
                seg_remain <= FRAME_WIDTH - b_lat;
            end else begin
                seg_is_2   <= (b_lat == 16'd0);
                seg_remain <= (b_lat == 16'd0) ? FRAME_WIDTH : b_lat;
            end
        end else begin
            seg_remain <= seg_remain - 16'd1;
        end
    end
end

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        row_new_c <= ZERO_A;
        row_new_n <= ZERO_A;
        old_seg_c <= ZERO_A;
        old_seg_n <= ZERO_A;
    end else if (r_ack_first) begin
        row_new_c <= buf_base(read_sel_d1);
        row_new_n <= buf_base(read_sel_d1) + FRAME_WIDTH;
        old_seg_c <= buf_base(sel_old_this) + b_this;
        old_seg_n <= buf_base(sel_old_this) + FRAME_WIDTH + b_this;
    end else if (App_rd_en && trans_lat && (r_state != R_ACK) && seg_last && seg_is_2) begin
        row_new_c <= row_new_n;
        row_new_n <= row_new_n + FRAME_WIDTH;
        old_seg_c <= old_seg_n;
        old_seg_n <= old_seg_n + FRAME_WIDTH;
    end
end

// ===========================================================================
// ===========================================================================
// ===========================================================================
localparam A_IDLE    = 2'd0,
           A_RD      = 2'd1,
           A_RD_TAIL = 2'd2,
           A_WR      = 2'd3;

reg [1:0]            arb_state;
reg [BURST_BITS:0]   arb_cnt;
reg [3:0]            rd_tail_cnt;
reg [BURST_BITS-1:0] arb_len;
reg                  app_rd_en_r, app_wr_en_r;

reg                  rd_req_seen, wr_req_seen;

always @(posedge mem_clk or posedge rst) begin
    if (rst) begin
        arb_state     <= A_IDLE;
        arb_cnt       <= {(BURST_BITS+1){1'b0}};
        rd_tail_cnt   <= 4'd0;
        arb_len       <= {BURST_BITS{1'b0}};
        app_rd_en_r   <= 1'b0;
        app_wr_en_r   <= 1'b0;
        rd_grant      <= 1'b0;
        wr_grant      <= 1'b0;
        rd_req_seen   <= 1'b0;
        wr_req_seen   <= 1'b0;
        rd_burst_done <= 1'b0;
        wr_burst_done <= 1'b0;
    end else begin
        rd_burst_done <= 1'b0;
        wr_burst_done <= 1'b0;
        if (!r_want) rd_req_seen <= 1'b0;
        if (!w_want) wr_req_seen <= 1'b0;
        case (arb_state)
            A_IDLE: begin
                if (r_want && !rd_req_seen && Sdr_init_done) begin
                    arb_state   <= A_RD;
                    arb_len     <= r_cur_len;
                    arb_cnt     <= {(BURST_BITS+1){1'b0}};
                    rd_req_seen <= 1'b1;
                    rd_grant    <= 1'b1;
                    app_rd_en_r <= 1'b1;
                end else if (w_want && !wr_req_seen && Sdr_init_done) begin
                    arb_state   <= A_WR;
                    arb_len     <= w_cur_len;
                    arb_cnt     <= {(BURST_BITS+1){1'b0}};
                    wr_req_seen <= 1'b1;
                    wr_grant    <= 1'b1;
                    app_wr_en_r <= 1'b1;
                end
            end

            A_RD: begin
                if (arb_cnt + 1'b1 >= arb_len) begin
                    app_rd_en_r <= 1'b0;
                    rd_grant    <= 1'b0;
                    rd_tail_cnt <= 4'd0;
                    arb_state   <= A_RD_TAIL;
                end else begin
                    arb_cnt <= arb_cnt + 1'b1;
                end
            end

            A_RD_TAIL: begin
                if (rd_tail_cnt == 4'd10) begin
                    rd_burst_done <= 1'b1;
                    arb_state     <= A_IDLE;
                end else begin
                    rd_tail_cnt <= rd_tail_cnt + 1'b1;
                end
            end

            A_WR: begin
                if (arb_cnt + 1'b1 >= arb_len) begin
                    app_wr_en_r   <= 1'b0;
                    wr_grant      <= 1'b0;
                    wr_burst_done <= 1'b1;
                    arb_state     <= A_IDLE;
                end else begin
                    arb_cnt <= arb_cnt + 1'b1;
                end
            end

            default: arb_state <= A_IDLE;
        endcase
    end
end

assign App_rd_en   = app_rd_en_r;
assign App_wr_en   = app_wr_en_r;
assign App_rd_addr = rd_addr_r;
assign App_wr_addr = wr_addr_r;

assign App_wr_dm     = 4'b0000;
assign write_req_ack = (w_state == W_ACK);
assign write_finish  = (w_state == W_END);
assign read_req_ack  = (r_state == R_ACK);
assign read_finish   = (r_state == R_END);
assign o_wr_used     = wr_fifo_wrusedw;
assign o_rdusedw     = wr_fifo_rdusedw;
assign o_write_cnt   = write_cnt;
assign o_app_rd_busy = (arb_state == A_RD) || (arb_state == A_RD_TAIL);
assign o_wr_busy     = wr_grant;
assign o_disp_sel    = disp_sel_r;

assign o_trans_busy       = trans_run;
assign o_trans_boundary   = b_lat[9:0];
assign o_trans_done_pulse = trans_done;

endmodule
