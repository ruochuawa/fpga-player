`timescale 1ns/1ps

`include "../user_source/hdl_source/params/display_params.vh"

module bmp_loader #(
    parameter CLK_FREQ_HZ   = 50_000_000,
    parameter PANEL_W       = `V2_H_ACTIVE,
    parameter PANEL_H       = `V2_V_ACTIVE,
    parameter FIFO_DEPTH    = 512,
    parameter RESERVE       = 192,
    parameter QSHIFT        = 12,
    parameter RETRY_MAX     = 3,
    parameter SEC_TO_BIT    = 24,
    parameter DRAIN_TO_BIT  = 26,
    parameter AUTO_TICKS    = CLK_FREQ_HZ,
    parameter DEBOUNCE_MS   = 20,
    parameter integer LOGO_ZOOM  = 4,
    parameter integer LOGO_MAX_W = 160,
    parameter integer ZOOM_REQ_W = 160,
    parameter integer ZOOM_REQ_H = 120
)(
    input                       clk,
    input                       rst,

    input                       i_scan_done,
    input      [3:0]            i_scan_err,
    input      [4:0]            i_bmp_cnt,
    output reg [4:0]            o_bmp_idx,
    input      [4:0]            i_bmp_item,
    output reg [4:0]            o_item_idx,
    input      [27:0]           i_item_clus,
    input      [31:0]           i_item_size,

    input      [31:0]           i_data_sec,
    input      [31:0]           i_fat_sec0,
    input      [7:0]            i_spc,

    // ---- sd_host ----
    output reg                  o_sec_read,
    output reg [31:0]           o_sec_addr,
    input      [7:0]            i_sec_data,
    input                       i_sec_data_valid,
    input                       i_sec_read_end,
    input                       i_sdr_init_done,

    output reg                  write_req,
    input                       write_req_ack,
    output reg                  write_en,
    output reg [31:0]           write_data,
    input                       i_wr_finish_tgl,
    input      [8:0]            i_wr_used,
    output reg [1:0]            write_buf_sel,
    output reg [1:0]            read_buf_sel,
    output reg                  o_wr_vflip,

    input                       key_next,
    input      [4:0]            i_start_idx,
    input                       i_start_en,
    input      [4:0]            i_init_idx,
    input                       i_rev,
    input                       i_logo_zoom,
    input                       key_auto,
    input                       i_refetch_tick,

    output reg                  display_valid,
    output     [4:0]            o_img_idx,
    output     [4:0]            o_img_count,
    output reg                  o_load_busy,
    output reg                  o_next_req_pending,
    output reg                  o_bmp_ready,
    output reg                  o_hdr_bad_seen,
    output     [19:0]           o_pixel_cnt,
    output reg [3:0]            o_fail_code,
    output reg [3:0]            o_state_code,
    output reg [31:0]           o_frame_cs,
    output reg [15:0]           o_src_w,
    output reg [15:0]           o_src_h,
    output reg [17:0]           o_stride,
    output reg [15:0]           o_dest_w,
    output reg [15:0]           o_dest_h,
    output reg                  o_top_down,
    output reg [7:0]            o_bpp,
    output reg [4:0]            o_load_img,
    output     [7:0]            o_buf_dbg
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [15:0] PW16   = PANEL_W;
localparam [15:0] PH16   = PANEL_H;
localparam [31:0] FULL   = 32'd1 << QSHIFT;
localparam [23:0] FRAME_WORDS = PANEL_W * PANEL_H;
localparam [8:0]  ROOM_MAX = FIFO_DEPTH - RESERVE;
localparam [4:0]  IMG_MAX  = 5'd31;
localparam [27:0] EOC_MIN  = 28'h0FFFFFF8;

localparam [4:0]  S_IDLE   = 5'd0,
                  S_ITEM   = 5'd1,
                  S_HDRREQ = 5'd2,
                  S_CHK    = 5'd3,
                  S_CALC   = 5'd4,
                  S_CALC2  = 5'd5,
                  S_CALC1  = 5'd20,
                  S_ALLOC  = 5'd6,
                  S_REQ    = 5'd7,
                  S_SKIP   = 5'd8,
                  S_SKIP2  = 5'd17,
                  S_BLK1   = 5'd9,
                  S_ROW    = 5'd10,
                  S_BLK2   = 5'd11,
                  S_DRAIN  = 5'd12,
                  S_DONE   = 5'd13,
                  S_FAIL   = 5'd14,
                  S_SWITCH = 5'd15,
                  S_REFILL = 5'd16,
                  S_WAITACK= 5'd18,
                  S_ITEM2  = 5'd19,
                  S_ROWZ   = 5'd21;

localparam [2:0] Z_READ = 3'd0,
                 Z_LEAD = 3'd1,
                 Z_PRE  = 3'd5,
                 Z_PRE2 = 3'd6,
                 Z_PRE3 = 3'd7,
                 Z_PIX  = 3'd2,
                 Z_TAIL = 3'd3,
                 Z_PAD  = 3'd4;

localparam [2:0]  R_DECIDE = 3'd0, R_DROP = 3'd1, R_LEAD = 3'd2,
                  R_COL = 3'd3, R_TAIL = 3'd4, R_PAD = 3'd5;

localparam [2:0]  B_IDLE = 3'd0, B_FATREQ = 3'd1, B_FATRD = 3'd2,
                  B_FATDONE = 3'd3, B_REQ = 3'd4, B_RD = 3'd5, B_DONE = 3'd6;

localparam [1:0]  BS_EMPTY = 2'd0, BS_FILLING = 2'd1, BS_READY = 2'd2, BS_DISP = 2'd3;

reg                refetch_req;
reg                post_rf;
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [4:0]  st, ret_st;
reg [2:0]  rw_st, by_st;

reg init_pending; // Load the saved index synchronously after reset.
reg [4:0]  img_cnt, tgt_img, job_img, job_item, disp_img_r;
reg        cnt_lat, first_done;
reg [27:0] job_clus;
reg [31:0] job_size;
reg [3:0]  retry_cnt;

wire       next_press, auto_press;
reg        auto_en;
reg [31:0] auto_cnt;

reg [4:0]  boot_req;
reg        boot_pending;
wire boot_take  = (st == S_IDLE) && boot_pending && (img_cnt == 5'd0)
                  && i_scan_done && !cnt_lat && (i_bmp_cnt != 5'd0);
wire boot_apply = (st == S_IDLE) && boot_pending && (img_cnt != 5'd0);

always @(posedge clk or posedge rst) begin
    if (rst) begin
        boot_req <= 5'd0; boot_pending <= 1'b0;
    end else if (i_start_en) begin
        boot_req <= i_start_idx; boot_pending <= 1'b1;
    end else if (boot_apply || boot_take) begin
        boot_pending <= 1'b0;
    end
end

reg [1:0]  bst0, bst1, bst2, bst3;
reg [4:0]  bim0, bim1, bim2, bim3;
reg [31:0] bcs0, bcs1, bcs2, bcs3;
reg [7:0]  bag0, bag1, bag2, bag3;
reg [1:0]  disp_buf, wr_buf, sw_buf;
reg [7:0]  age_cnt;
reg [31:0] cs_run;
reg [23:0] wcnt;

reg [15:0] hdr_magic, hdr_planes, hdr_bpp_raw;
reg [31:0] hdr_flen, hdr_off, hdr_dib, hdr_w_raw, hdr_h_raw, hdr_comp;
reg        hdr_neg;
reg [15:0] hdr_w16, hdr_h16;

reg [15:0] g_w, g_h, g_dw, g_dh, g_x0, g_y0, g_rbase;
reg [17:0] g_stride;
reg        g_flip;
reg [31:0] g_k;
reg [18:0] g_lead_blk, g_tail_blk;
reg [15:0] g_row_lead, g_row_tail;
reg [17:0] g_row_pad;
reg        g_zoom;

reg [23:0] linebuf [0:LOGO_MAX_W-1];
reg        lb_we;
reg [7:0]  lb_waddr;
reg [23:0] lb_wdata;
reg [7:0]  lb_raddr;
reg [23:0] lb_rdata;
reg [23:0] z_px;
reg [7:0]  z_row;
reg [3:0]  z_rep;
reg [7:0]  z_i;
reg [3:0]  z_rx;
reg [2:0]  z_st;

always @(posedge clk) begin
    if (lb_we) linebuf[lb_waddr] <= lb_wdata;
end
always @(posedge clk) begin
    lb_rdata <= linebuf[lb_raddr];
end

reg [13:0] bs_lo, bs_hi, bs_mid;

reg [9:0]  buf_rd, coll_cnt;
reg [31:0] cur_lba;
reg [27:0] cur_clus;
reg [7:0]  sec_in_clus, spc_reg, spc_shift;
reg        need_fat, hdr_wait;
reg [SEC_TO_BIT-1:0] sec_to;
reg [DRAIN_TO_BIT-1:0] drain_to;

reg [31:0] fat_ram [0:127];
reg [31:0] fat_rd_r;
reg [6:0]  fat_idx_d;
reg [31:0] fat_tag;
reg        fat_valid;
reg [9:0]  fat_coll;
reg [31:0] fat_sh;

reg [7:0]  sec_ram [0:511];
reg [7:0]  sec_rd_r;
reg [9:0]  buf_rd_d;

reg [2:0]  wrfin_tgl_sync;
reg        write_fin_seen;

reg [16:0] acc_r, acc_c;
reg [15:0] used_cnt, src_col;
reg [17:0] drop_left;
reg [18:0] black_left;
reg [1:0]  byte_in_pix;
reg [23:0] pix_sh;
reg [4:0]  o_img_idx_r;
reg [4:0]  ack_wait;

integer    i;

key_press_debounce #(.CLK_FREQ_HZ(CLK_FREQ_HZ), .DEBOUNCE_MS(DEBOUNCE_MS), .INST_ID(1)) u_key_next (
    .clk(clk), .rst(rst), .i_ms_tick(1'b0), .button_in(key_next), .press_pulse(next_press));
key_press_debounce #(.CLK_FREQ_HZ(CLK_FREQ_HZ), .DEBOUNCE_MS(DEBOUNCE_MS), .INST_ID(2)) u_key_auto (
    .clk(clk), .rst(rst), .i_ms_tick(1'b0), .button_in(key_auto), .press_pulse(auto_press));

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire room_ok    = (i_wr_used <= ROOM_MAX);

wire        byte_exh = (buf_rd >= 10'd512);
wire        byte_ok  = !byte_exh && (buf_rd == buf_rd_d);
wire [7:0]  buf_byte = sec_rd_r;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        sec_rd_r <= 8'd0; buf_rd_d <= 10'd0; fat_rd_r <= 32'd0; fat_idx_d <= 7'd0;
    end else begin
        sec_rd_r  <= sec_ram[buf_rd[8:0]];
        buf_rd_d  <= buf_rd;
        fat_rd_r  <= fat_ram[cur_clus[6:0]];
        fat_idx_d <= cur_clus[6:0];
    end
end
wire write_finish_pulse = wrfin_tgl_sync[2] ^ wrfin_tgl_sync[1];

wire in0 = (bst0 == BS_READY) && (bim0 == tgt_img);
wire in1 = (bst1 == BS_READY) && (bim1 == tgt_img);
wire in2 = (bst2 == BS_READY) && (bim2 == tgt_img);
wire in3 = (bst3 == BS_READY) && (bim3 == tgt_img);
wire tgt_ready = in0 | in1 | in2 | in3;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [4:0] next_img;
img_step u_img_step (
    .i_cur  (tgt_img),
    .i_cnt  (img_cnt),
    .i_rev  (i_rev),
    .o_next (next_img)
);

wire n0 = (bst0 == BS_READY) && (bim0 == next_img);
wire n1 = (bst1 == BS_READY) && (bim1 == next_img);
wire n2 = (bst2 == BS_READY) && (bim2 == next_img);
wire n3 = (bst3 == BS_READY) && (bim3 == next_img);
wire next_ready = n0 | n1 | n2 | n3;

wire e0 = (bst0 == BS_EMPTY), e1 = (bst1 == BS_EMPTY),
     e2 = (bst2 == BS_EMPTY), e3 = (bst3 == BS_EMPTY);
wire any_empty = e0 | e1 | e2 | e3;
wire [7:0] a0 = (disp_buf == 2'd0) ? 8'hFF : bag0;
wire [7:0] a1 = (disp_buf == 2'd1) ? 8'hFF : bag1;
wire [7:0] a2 = (disp_buf == 2'd2) ? 8'hFF : bag2;
wire [7:0] a3 = (disp_buf == 2'd3) ? 8'hFF : bag3;
wire [1:0] oldest_sel = (a0 <= a1 && a0 <= a2 && a0 <= a3) ? 2'd0 :
                        (a1 <= a2 && a1 <= a3)             ? 2'd1 :
                        (a2 <= a3)                         ? 2'd2 : 2'd3;
wire any_ready = (bst0 == BS_READY) | (bst1 == BS_READY) |
                 (bst2 == BS_READY) | (bst3 == BS_READY);

wire [1:0] alloc_norm = e0 ? 2'd0 : e1 ? 2'd1 : e2 ? 2'd2 : e3 ? 2'd3 : oldest_sel;
wire [1:0] alloc_comb = refetch_req ? (n0 ? 2'd0 : n1 ? 2'd1 : n2 ? 2'd2 : 2'd3)
                                    : alloc_norm;

wire commit_now = (!first_done) || (job_img == tgt_img);
function [1:0] nxt_bst;
    input [1:0] idx;
    input [1:0] cur;
    begin
        if (wr_buf == idx)                     nxt_bst = commit_now ? BS_DISP : BS_READY;
        else if (commit_now && (disp_buf == idx)) nxt_bst = BS_READY;
        else                                   nxt_bst = cur;
    end
endfunction

wire [31:0] bs_tw  = {16'd0, hdr_w16} * {19'd0, bs_mid};
wire [31:0] bs_th  = {16'd0, hdr_h16} * {19'd0, bs_mid};
wire [31:0] bs_limw = {16'd0, PW16} << QSHIFT;
wire [31:0] bs_limh = {16'd0, PH16} << QSHIFT;
wire        bs_ok  = (bs_tw <= bs_limw) && (bs_th <= bs_limh);

wire [12:0] k_min13 = bs_lo[12:0];
wire [31:0] w_x3    = {hdr_w16, 1'b0} + hdr_w16;
wire [15:0] w_x3_16 = w_x3[15:0];
wire [31:0] dw_c    = ({16'd0, hdr_w16} * k_min13 + FULL - 32'd1) >> QSHIFT;
wire [31:0] dh_c    = ({16'd0, hdr_h16} * k_min13 + FULL - 32'd1) >> QSHIFT;
wire [17:0] stride_c= (w_x3_16 + 16'd3) & 16'hFFFC;
wire [15:0] x0_c    = (PW16 - dw_c[15:0]) >> 1;
wire [15:0] y0_c    = (PH16 - dh_c[15:0]) >> 1;
wire        flip_c  = ~hdr_neg;
wire [31:0] h_abs    = hdr_h_raw[31] ? (~hdr_h_raw + 32'd1) : hdr_h_raw;

wire [15:0] row_lead_c = x0_c;
wire [15:0] row_tail_c = PW16 - x0_c - dw_c[15:0];
wire [17:0] row_pad_c  = stride_c - w_x3[17:0];
wire [15:0] rbase_c    = flip_c ? (PH16 - y0_c - dh_c[15:0]) : y0_c;
wire [10:0] rbase11    = rbase_c[10:0];
wire [10:0] pw11       = PW16[10:0];
wire [18:0] lead_blk_c = rbase11 * pw11;
wire [18:0] tail_blk_c = ({7'd0, PH16[11:0]} - {5'd0, rbase_c[10:0]} - {5'd0, dh_c[10:0]}) * pw11;

wire [15:0] dw_z = hdr_w16 * LOGO_ZOOM;
wire [15:0] dh_z = hdr_h16 * LOGO_ZOOM;
wire        zoom_ok = (LOGO_ZOOM > 1) && i_logo_zoom &&
                      (hdr_w16 == ZOOM_REQ_W[15:0]) &&
                      (hdr_h16 != 16'd0) && (hdr_h16 <= ZOOM_REQ_H[15:0]) &&
                      (dw_z <= PW16) && (dh_z <= PH16);
wire [15:0] dw_eff    = zoom_ok ? dw_z : dw_c[15:0];
wire [15:0] dh_eff    = zoom_ok ? dh_z : dh_c[15:0];
wire [15:0] x0_eff    = (PW16 - dw_eff) >> 1;
wire [15:0] y0_eff    = (PH16 - dh_eff) >> 1;
wire [15:0] row_lead_eff = x0_eff;
wire [15:0] row_tail_eff = PW16 - x0_eff - dw_eff;
wire [15:0] rbase_eff = flip_c ? (PH16 - y0_eff - dh_eff) : y0_eff;
wire [10:0] rbase11_eff = rbase_eff[10:0];
wire [18:0] lead_blk_eff = rbase11_eff * pw11;
wire [18:0] tail_blk_eff = ({7'd0, PH16[11:0]} - {5'd0, rbase_eff[10:0]} - {5'd0, dh_eff[10:0]}) * pw11;

assign o_pixel_cnt = wcnt[19:0];
assign o_buf_dbg   = {bst3, bst2, bst1, bst0};
assign o_img_idx   = o_img_idx_r;
assign o_img_count = img_cnt;

// ===========================================================================
// ===========================================================================
always @(posedge clk or posedge rst) begin
    if (rst)           refetch_req <= 1'b0;
    else if (st == S_DONE) refetch_req <= 1'b0;
    else if ((i_refetch_tick || post_rf) && next_ready && (st == S_IDLE) && (img_cnt > 5'd1))
        refetch_req <= 1'b1;
end

always @(posedge clk or posedge rst) begin
    if (rst) begin
        st <= S_IDLE; ret_st <= S_IDLE; rw_st <= R_DECIDE; by_st <= B_IDLE;
        img_cnt <= 5'd0; cnt_lat <= 1'b0; tgt_img <= 5'd0; init_pending <= 1'b1; job_img <= 5'd0; job_item <= 5'd0;
        job_clus <= 28'd0; job_size <= 32'd0; retry_cnt <= 4'd0; first_done <= 1'b0;
        auto_en <= 1'b0; auto_cnt <= 32'd0; disp_img_r <= 5'd0;
        bst0 <= BS_EMPTY; bst1 <= BS_EMPTY; bst2 <= BS_EMPTY; bst3 <= BS_EMPTY;
        bim0 <= 5'd0; bim1 <= 5'd0; bim2 <= 5'd0; bim3 <= 5'd0;
        bcs0 <= 32'd0; bcs1 <= 32'd0; bcs2 <= 32'd0; bcs3 <= 32'd0;
        bag0 <= 8'd0; bag1 <= 8'd1; bag2 <= 8'd2; bag3 <= 8'd3;
        disp_buf <= 2'd0; wr_buf <= 2'd0; sw_buf <= 2'd0; age_cnt <= 8'd4;
        cs_run <= 32'd0; wcnt <= 24'd0;
        hdr_magic <= 16'd0; hdr_planes <= 16'd0; hdr_bpp_raw <= 16'd0;
        hdr_flen <= 32'd0; hdr_off <= 32'd0; hdr_dib <= 32'd0;
        hdr_w_raw <= 32'd0; hdr_h_raw <= 32'd0; hdr_comp <= 32'd0; hdr_neg <= 1'b0;
        hdr_w16 <= 16'd0; hdr_h16 <= 16'd0;
        g_w <= 16'd0; g_h <= 16'd0; g_dw <= 16'd0; g_dh <= 16'd0; g_x0 <= 16'd0; g_y0 <= 16'd0;
        g_rbase <= 16'd0; g_stride <= 18'd0; g_flip <= 1'b0; g_k <= 32'd0;
        g_lead_blk <= 19'd0; g_tail_blk <= 19'd0; g_row_lead <= 16'd0;
        g_row_tail <= 16'd0; g_row_pad <= 18'd0;
        g_zoom <= 1'b0; z_row <= 8'd0; z_rep <= 4'd0; z_i <= 8'd0; z_rx <= 4'd0;
        z_st <= Z_READ;
        lb_we <= 1'b0; lb_waddr <= 8'd0; lb_wdata <= 24'd0;
        lb_raddr <= 8'd0; z_px <= 24'd0;
        bs_lo <= 14'd0; bs_hi <= 14'd0; bs_mid <= 14'd0;
        buf_rd <= 10'd0; coll_cnt <= 10'd0; cur_lba <= 32'd0; cur_clus <= 28'd0;
        sec_in_clus <= 8'd0; spc_reg <= 8'd1; spc_shift <= 8'd0; need_fat <= 1'b0; hdr_wait <= 1'b0;
        sec_to <= {SEC_TO_BIT{1'b0}}; drain_to <= {DRAIN_TO_BIT{1'b0}};
        fat_tag <= 32'hFFFFFFFF; fat_valid <= 1'b0; fat_coll <= 10'd0; fat_sh <= 32'd0;
        wrfin_tgl_sync <= 3'b000; write_fin_seen <= 1'b0;
        acc_r <= 17'd0; acc_c <= 17'd0; used_cnt <= 16'd0; src_col <= 16'd0;
        drop_left <= 18'd0; black_left <= 19'd0; byte_in_pix <= 2'd0; pix_sh <= 24'd0;
        write_req <= 1'b0; write_en <= 1'b0; write_data <= 32'd0;
        post_rf   <= 1'b0;
        write_buf_sel <= 2'd0; read_buf_sel <= 2'd0; o_wr_vflip <= 1'b0;
        ack_wait <= 5'd0;
        o_sec_read <= 1'b0; o_sec_addr <= 32'd0;
        display_valid <= 1'b0; o_img_idx_r <= 5'd0;
        o_load_busy <= 1'b0; o_next_req_pending <= 1'b0; o_bmp_ready <= 1'b1;
        o_hdr_bad_seen <= 1'b0; o_fail_code <= 4'hA; o_state_code <= 4'h0;
        o_frame_cs <= 32'd0; o_src_w <= 16'd0; o_src_h <= 16'd0; o_stride <= 18'd0;
        o_dest_w <= 16'd0; o_dest_h <= 16'd0; o_top_down <= 1'b0; o_bpp <= 8'd24;
        o_load_img <= 5'd0; o_bmp_idx <= 5'd0; o_item_idx <= 5'd0;
    end else begin
        write_en   <= 1'b0;
        lb_we      <= 1'b0;
        o_sec_read <= 1'b0;

        wrfin_tgl_sync <= {wrfin_tgl_sync[1:0], i_wr_finish_tgl};
        if (write_finish_pulse) write_fin_seen <= 1'b1;

        sec_to <= (st == S_REFILL && by_st == B_RD) ? (sec_to + 1'b1) : {SEC_TO_BIT{1'b0}};

        o_load_busy        <= (st != S_IDLE);
        o_bmp_ready        <= (st == S_IDLE);
        o_next_req_pending <= (tgt_img != disp_img_r);
        o_bmp_idx          <= job_img;
        case (st)
            S_ITEM, S_ITEM2 : o_state_code <= 4'hC;
            S_HDRREQ        : o_state_code <= 4'h2;
            S_CHK           : o_state_code <= 4'h3;
            S_CALC, S_CALC1, S_CALC2 : o_state_code <= 4'hF;
            S_ROW, S_ROWZ   : o_state_code <= 4'h4;
            S_BLK1, S_BLK2  : o_state_code <= 4'hE;
            S_DRAIN         : o_state_code <= 4'hD;
            S_FAIL          : o_state_code <= 4'h7;
            S_REFILL        : o_state_code <= (by_st == B_FATREQ || by_st == B_FATRD ||
                                               by_st == B_FATDONE) ? 4'h6 : 4'h5;
            default         : o_state_code <= 4'hC;
        endcase
        if (st == S_IDLE)
            o_state_code <= display_valid ? 4'hA : ((img_cnt == 5'd0) ? 4'h8 : 4'h9);

        if (init_pending) begin
            tgt_img <= i_init_idx;
            init_pending <= 1'b0;
        end else begin
        case (st)

        // =============================================================
        // =============================================================
        S_IDLE: begin
            if (i_scan_done && !cnt_lat) begin
                cnt_lat <= 1'b1;
                img_cnt <= (i_bmp_cnt > IMG_MAX) ? IMG_MAX : i_bmp_cnt;
                if (i_bmp_cnt == 5'd0 && o_fail_code == 4'hA) o_fail_code <= 4'h8;
                if (boot_pending && (i_bmp_cnt != 5'd0))
                    tgt_img <= (boot_req < i_bmp_cnt) ? boot_req : 5'd0;
                else if (tgt_img >= i_bmp_cnt)
                    tgt_img <= 5'd0;
            end

            if (img_cnt != 5'd0) begin
                if (boot_apply) begin
                    tgt_img <= (boot_req < img_cnt) ? boot_req : 5'd0;
                end else if (next_press) begin
                    tgt_img <= next_img;
                end else if (auto_press) begin
                    auto_en  <= ~auto_en;
                    auto_cnt <= 32'd0;
                end else if (auto_en) begin
                    if (auto_cnt >= AUTO_TICKS[31:0] - 32'd1) begin
                        auto_cnt <= 32'd0;
                        if (display_valid && (disp_img_r == tgt_img))
                            tgt_img <= next_img;
                    end else begin
                        auto_cnt <= auto_cnt + 1'b1;
                    end
                end else if (auto_cnt != 32'd0) begin
                    auto_cnt <= 32'd0;
                end

                if (!first_done || (tgt_img != disp_img_r)) begin
                    if (tgt_ready) begin
                        sw_buf <= in0 ? 2'd0 : in1 ? 2'd1 : in2 ? 2'd2 : 2'd3;
                        st     <= S_SWITCH;
                    end else begin
                        job_img <= tgt_img;
                        st      <= S_ITEM;
                    end
                end else if ((!next_ready || refetch_req) && (any_empty || any_ready) && (img_cnt > 5'd1)) begin
                    post_rf <= 1'b0;
                    job_img <= next_img;
                    st      <= S_ITEM;
                end
            end
        end

        // =============================================================
        // =============================================================
        S_SWITCH: begin
            read_buf_sel <= sw_buf;
            case (disp_buf)
                2'd0: if (bst0 == BS_DISP) bst0 <= BS_READY;
                2'd1: if (bst1 == BS_DISP) bst1 <= BS_READY;
                2'd2: if (bst2 == BS_DISP) bst2 <= BS_READY;
                default: if (bst3 == BS_DISP) bst3 <= BS_READY;
            endcase
            case (sw_buf)
                2'd0: begin bst0 <= BS_DISP; o_frame_cs <= bcs0; end
                2'd1: begin bst1 <= BS_DISP; o_frame_cs <= bcs1; end
                2'd2: begin bst2 <= BS_DISP; o_frame_cs <= bcs2; end
                default: begin bst3 <= BS_DISP; o_frame_cs <= bcs3; end
            endcase
            disp_buf      <= sw_buf;
            disp_img_r    <= tgt_img;
            o_img_idx_r   <= tgt_img;
            o_load_img    <= tgt_img;
            post_rf       <= next_ready;
            display_valid <= 1'b1;
            first_done    <= 1'b1;
            st            <= S_IDLE;
        end

        // =============================================================
        // =============================================================
        S_ITEM: begin
            o_bmp_idx <= job_img;
            st        <= S_ITEM2;
        end
        S_ITEM2: begin
            o_item_idx <= i_bmp_item;
            st         <= S_HDRREQ;
        end

        S_HDRREQ: begin
            job_item    <= i_bmp_item;
            job_clus    <= i_item_clus;
            job_size    <= i_item_size;
            o_load_img  <= job_img;
            cur_clus    <= i_item_clus;
            sec_in_clus <= 8'd0;
            spc_reg     <= i_spc;
            spc_shift   <= (i_spc == 8'd1)   ? 8'd0  :
                           (i_spc == 8'd2)   ? 8'd1  :
                           (i_spc == 8'd4)   ? 8'd2  :
                           (i_spc == 8'd8)   ? 8'd3  :
                           (i_spc == 8'd16)  ? 8'd4  :
                           (i_spc == 8'd32)  ? 8'd5  :
                           (i_spc == 8'd64)  ? 8'd6  : 8'd7;
            need_fat    <= 1'b0;
            hdr_wait    <= 1'b1;
            buf_rd      <= 10'd0;
            coll_cnt    <= 10'd0;
            ret_st      <= S_CHK;
            st          <= S_REFILL;
        end

        S_CHK: begin
            hdr_wait <= 1'b0;
            if (hdr_w_raw == 32'd0 || hdr_w_raw > 32'd65535 || hdr_w_raw[31] ||
                hdr_h_raw == 32'd0 || h_abs > 32'd65535) begin
                st <= S_FAIL; o_fail_code <= 4'h1; o_hdr_bad_seen <= 1'b1;
            end else if (hdr_magic != 16'h4D42) begin            // 'B','M'
                st <= S_FAIL; o_fail_code <= 4'h1; o_hdr_bad_seen <= 1'b1;
            end else if (hdr_dib < 32'd40 || hdr_planes != 16'd1 ||
                         hdr_bpp_raw != 16'd24 || hdr_comp != 32'd0) begin
                st <= S_FAIL; o_fail_code <= 4'h1; o_hdr_bad_seen <= 1'b1;
            end else if (hdr_off >= 32'd8192 || hdr_off >= hdr_flen) begin
                st <= S_FAIL; o_fail_code <= 4'h9; o_hdr_bad_seen <= 1'b1;
            end else begin
                hdr_neg <= hdr_h_raw[31];
                hdr_w16 <= hdr_w_raw[15:0];
                hdr_h16 <= h_abs[15:0];
                bs_lo   <= 14'd0;
                bs_hi   <= {2'd0, FULL[12:0]};
                st      <= S_CALC;
            end
        end

        S_CALC: begin
            if (bs_lo >= bs_hi) begin
                st <= S_CALC2;
            end else begin
                bs_mid <= (bs_lo + bs_hi + 14'd1) >> 1;
                st     <= S_CALC1;
            end
        end
        S_CALC1: begin
            if (bs_ok) bs_lo <= bs_mid;
            else       bs_hi <= bs_mid - 14'd1;
            st <= S_CALC;
        end

        S_CALC2: begin
            g_k        <= {{18{1'b0}}, bs_lo};
            g_w        <= hdr_w16;
            g_h        <= hdr_h16;
            g_stride   <= stride_c;
            g_flip     <= flip_c;
            g_zoom     <= zoom_ok;
            g_dw       <= dw_eff;
            g_dh       <= dh_eff;
            g_x0       <= x0_eff;
            g_y0       <= y0_eff;
            g_rbase    <= rbase_eff;
            g_lead_blk <= lead_blk_eff;
            g_tail_blk <= tail_blk_eff;
            g_row_lead <= row_lead_eff;
            g_row_tail <= row_tail_eff;
            g_row_pad  <= row_pad_c;
            o_src_w    <= hdr_w16;
            o_src_h    <= hdr_h16;
            o_stride   <= stride_c;
            o_top_down <= flip_c ? 1'b0 : 1'b1;
            o_bpp      <= 8'd24;
            if (bs_lo == 14'd0 || dw_eff == 16'd0 || dh_eff == 16'd0 ||
                dw_eff > PW16 || dh_eff > PH16) begin
                st <= S_FAIL; o_fail_code <= 4'h7;
            end else begin
                o_dest_w <= dw_eff;
                o_dest_h <= dh_eff;
                st       <= S_ALLOC;
            end
        end

        // =============================================================
        // =============================================================
        S_ALLOC: begin
            wr_buf     <= alloc_comb;
            o_item_idx <= job_item;
            case (alloc_comb)
                2'd0: bst0 <= BS_FILLING;
                2'd1: bst1 <= BS_FILLING;
                2'd2: bst2 <= BS_FILLING;
                default: bst3 <= BS_FILLING;
            endcase
            st <= S_REQ;
        end

        S_REQ: begin
            o_item_idx <= job_item;
            if (!i_sdr_init_done) begin
                if (o_fail_code == 4'hA) o_fail_code <= 4'h5;
                st <= S_FAIL;
            end else begin
                write_buf_sel <= wr_buf;
                o_wr_vflip    <= g_flip;
                write_req     <= 1'b1;
                if (write_req_ack) begin
                    write_req <= 1'b0;
                    wcnt      <= 24'd0;
                    cs_run    <= 32'd0;
                    write_fin_seen <= 1'b0;
                    drain_to  <= {DRAIN_TO_BIT{1'b0}};
                    black_left <= g_lead_blk;
                    ack_wait  <= 5'd31;
                    st        <= S_WAITACK;
                end
            end
        end

        S_WAITACK: begin
            if (!write_req_ack || (ack_wait == 5'd0))
                st <= S_SKIP;
            else
                ack_wait <= ack_wait - 5'd1;
        end

        S_SKIP: begin
            if (hdr_off < 32'd512) begin
                buf_rd    <= hdr_off[8:0];
                drop_left <= 18'd0;
                black_left <= g_lead_blk;
                st        <= S_BLK1;
            end else begin
                buf_rd    <= 10'd512;
                drop_left <= hdr_off[17:0] - 18'd512;
                st        <= S_SKIP2;
            end
        end
        S_SKIP2: begin
            if (drop_left == 18'd0) begin
                black_left <= g_lead_blk;
                st         <= S_BLK1;
            end else if (byte_exh) begin
                ret_st <= S_SKIP2; st <= S_REFILL;
            end else if (byte_ok) begin
                buf_rd    <= buf_rd + 1'b1;
                drop_left <= drop_left - 1'b1;
            end
        end

        S_BLK1: begin
            if (black_left == 19'd0) begin
                if (g_zoom) begin
                    z_row <= 8'd0;
                    z_i   <= 8'd0;
                    byte_in_pix <= 2'd0;
                    z_st  <= Z_READ;
                    st    <= S_ROWZ;
                end else begin
                    acc_r    <= 17'd0;
                    used_cnt <= 16'd0;
                    rw_st    <= R_DECIDE;
                    st       <= S_ROW;
                end
            end else if (room_ok) begin
                write_en   <= 1'b1;
                write_data <= 32'd0;
                cs_run     <= {cs_run[30:0], cs_run[31]} ^ ({8'd0, wcnt});
                wcnt       <= wcnt + 1'b1;
                black_left <= black_left - 1'b1;
            end
        end

        // =============================================================
        // =============================================================
        S_ROW: begin
            case (rw_st)
                R_DECIDE: begin
                    if (used_cnt == g_dh) begin
                        black_left <= g_tail_blk;
                        st         <= S_BLK2;
                    end else if (({1'b0, acc_r} + {1'b0, g_dh}) >= {1'b0, g_h}) begin
                        acc_r       <= acc_r + g_dh - g_h;
                        acc_c       <= 17'd0;
                        src_col     <= 16'd0;
                        byte_in_pix <= 2'd0;
                        black_left  <= {3'd0, g_row_lead};
                        rw_st       <= R_LEAD;
                    end else begin
                        acc_r     <= acc_r + g_dh;
                        drop_left <= g_stride;
                        rw_st     <= R_DROP;
                    end
                end

                R_DROP: begin
                    if (drop_left == 18'd0) begin
                        rw_st <= R_DECIDE;
                    end else if (byte_exh) begin
                        ret_st <= S_ROW; st <= S_REFILL;
                    end else if (byte_ok) begin
                        buf_rd    <= buf_rd + 1'b1;
                        drop_left <= drop_left - 1'b1;
                    end
                end

                R_LEAD: begin
                    if (black_left == 19'd0) begin
                        rw_st <= R_COL;
                    end else if (room_ok) begin
                        write_en   <= 1'b1;
                        write_data <= 32'd0;
                        cs_run     <= {cs_run[30:0], cs_run[31]} ^ ({8'd0, wcnt});
                        wcnt       <= wcnt + 1'b1;
                        black_left <= black_left - 1'b1;
                    end
                end

                R_COL: begin
                    if (src_col == g_w) begin
                        black_left <= {3'd0, g_row_tail};
                        rw_st      <= R_TAIL;
                    end else if (byte_in_pix < 2'd3) begin
                        if (byte_exh) begin
                            ret_st <= S_ROW; st <= S_REFILL;
                        end else if (byte_ok) begin
                            pix_sh      <= {buf_byte, pix_sh[23:8]};
                            buf_rd      <= buf_rd + 1'b1;
                            byte_in_pix <= byte_in_pix + 1'b1;
                        end
                    end else if (({1'b0, acc_c} + {1'b0, g_dw}) >= {1'b0, g_w}) begin
                        acc_c <= acc_c + g_dw - g_w;
                        if (room_ok) begin
                            write_en   <= 1'b1;
                            write_data <= {pix_sh, 8'h00};
                            cs_run     <= {cs_run[30:0], cs_run[31]} ^
                                          (({pix_sh, 8'h00}) + {8'd0, wcnt});
                            wcnt        <= wcnt + 1'b1;
                            src_col     <= src_col + 1'b1;
                            byte_in_pix <= 2'd0;
                        end
                    end else begin
                        acc_c       <= acc_c + g_dw;
                        src_col     <= src_col + 1'b1;
                        byte_in_pix <= 2'd0;
                    end
                end

                R_TAIL: begin
                    if (black_left == 19'd0) begin
                        drop_left <= g_row_pad;
                        rw_st     <= R_PAD;
                    end else if (room_ok) begin
                        write_en   <= 1'b1;
                        write_data <= 32'd0;
                        cs_run     <= {cs_run[30:0], cs_run[31]} ^ ({8'd0, wcnt});
                        wcnt       <= wcnt + 1'b1;
                        black_left <= black_left - 1'b1;
                    end
                end

                R_PAD: begin
                    if (drop_left == 18'd0) begin
                        used_cnt <= used_cnt + 1'b1;
                        rw_st    <= R_DECIDE;
                    end else if (byte_exh) begin
                        ret_st <= S_ROW; st <= S_REFILL;
                    end else if (byte_ok) begin
                        buf_rd    <= buf_rd + 1'b1;
                        drop_left <= drop_left - 1'b1;
                    end
                end

                default: rw_st <= R_DECIDE;
            endcase
        end

        // =============================================================
        // =============================================================
        S_ROWZ: begin
            case (z_st)
                Z_READ: begin
                    if (z_i == g_w[7:0]) begin
                        z_i    <= 8'd0;
                        z_rep  <= 4'd0;
                        z_rx   <= 4'd0;
                        z_st   <= Z_PRE;
                    end else if (byte_in_pix < 2'd3) begin
                        if (byte_exh) begin
                            ret_st <= S_ROWZ; st <= S_REFILL;
                        end else if (byte_ok) begin
                            pix_sh      <= {buf_byte, pix_sh[23:8]};
                            buf_rd      <= buf_rd + 1'b1;
                            byte_in_pix <= byte_in_pix + 1'b1;
                        end
                    end else begin
                        lb_we       <= 1'b1;
                        lb_waddr    <= z_i;
                        lb_wdata    <= pix_sh[23:0];
                        z_i         <= z_i + 8'd1;
                        byte_in_pix <= 2'd0;
                    end
                end

                Z_PRE: begin
                    lb_raddr <= 8'd0;
                    z_st     <= Z_PRE2;
                end

                Z_PRE2: begin
                    lb_raddr <= 8'd1;
                    z_st     <= Z_PRE3;
                end

                Z_PRE3: begin
                    z_px <= lb_rdata;
                    z_i  <= 8'd0;
                    z_rx <= 4'd0;
                    z_st <= Z_PIX;
                end

                Z_PIX: begin
                    if (z_i == g_w[7:0]) begin
                        if (z_rep == (LOGO_ZOOM - 1)) begin
                            z_rep     <= 4'd0;
                            drop_left <= g_row_pad;
                            z_st      <= Z_PAD;
                        end else begin
                            z_rep <= z_rep + 4'd1;
                            z_st  <= Z_PRE;
                        end
                    end else if (room_ok) begin
                        write_en   <= 1'b1;
                        write_data <= {z_px, 8'h00};
                        cs_run     <= {cs_run[30:0], cs_run[31]} ^
                                      (({z_px, 8'h00}) + {8'd0, wcnt});
                        wcnt       <= wcnt + 1'b1;
                        if (z_rx == (LOGO_ZOOM - 1)) begin
                            z_rx <= 4'd0;
                            z_i  <= z_i + 8'd1;
                            z_px <= lb_rdata;
                            if ((z_i + 8'd2) < g_w[7:0])
                                lb_raddr <= z_i + 8'd2;
                        end else begin
                            z_rx <= z_rx + 4'd1;
                        end
                    end
                end

                Z_PAD: begin
                    if (drop_left == 18'd0) begin
                        if (z_row == (g_h[7:0] - 8'd1)) begin
                            black_left <= g_tail_blk;
                            st         <= S_BLK2;
                        end else begin
                            z_row       <= z_row + 8'd1;
                            z_i         <= 8'd0;
                            byte_in_pix <= 2'd0;
                            z_st        <= Z_READ;
                        end
                    end else if (byte_exh) begin
                        ret_st <= S_ROWZ; st <= S_REFILL;
                    end else if (byte_ok) begin
                        buf_rd    <= buf_rd + 1'b1;
                        drop_left <= drop_left - 1'b1;
                    end
                end

                default: z_st <= Z_READ;
            endcase
        end

        S_BLK2: begin
            if (black_left == 19'd0) begin
                st <= S_DRAIN;
            end else if (room_ok) begin
                write_en   <= 1'b1;
                write_data <= 32'd0;
                cs_run     <= {cs_run[30:0], cs_run[31]} ^ ({8'd0, wcnt});
                wcnt       <= wcnt + 1'b1;
                black_left <= black_left - 1'b1;
            end
        end

        S_DRAIN: begin
            if (wcnt != FRAME_WORDS) begin
                if (o_fail_code == 4'hA) o_fail_code <= 4'h6;
                st <= S_FAIL;
            end else if (drain_to >= {DRAIN_TO_BIT{1'b1}}) begin
                if (o_fail_code == 4'hA) o_fail_code <= 4'h2;
                st <= S_FAIL;
            end else if (write_fin_seen) begin
                st <= S_DONE;
            end else begin
                drain_to <= drain_to + 1'b1;
            end
        end

        S_DONE: begin
            bst0 <= nxt_bst(2'd0, bst0); bst1 <= nxt_bst(2'd1, bst1);
            bst2 <= nxt_bst(2'd2, bst2); bst3 <= nxt_bst(2'd3, bst3);
            bim0 <= (wr_buf == 2'd0) ? job_img : bim0;
            bim1 <= (wr_buf == 2'd1) ? job_img : bim1;
            bim2 <= (wr_buf == 2'd2) ? job_img : bim2;
            bim3 <= (wr_buf == 2'd3) ? job_img : bim3;
            bcs0 <= (wr_buf == 2'd0) ? cs_run : bcs0;
            bcs1 <= (wr_buf == 2'd1) ? cs_run : bcs1;
            bcs2 <= (wr_buf == 2'd2) ? cs_run : bcs2;
            bcs3 <= (wr_buf == 2'd3) ? cs_run : bcs3;
            bag0 <= (wr_buf == 2'd0) ? age_cnt : bag0;
            bag1 <= (wr_buf == 2'd1) ? age_cnt : bag1;
            bag2 <= (wr_buf == 2'd2) ? age_cnt : bag2;
            bag3 <= (wr_buf == 2'd3) ? age_cnt : bag3;
            age_cnt   <= age_cnt + 1'b1;
            retry_cnt <= 4'd0;

            read_buf_sel  <= commit_now ? wr_buf : read_buf_sel;
            disp_buf      <= commit_now ? wr_buf : disp_buf;
            disp_img_r    <= commit_now ? job_img : disp_img_r;
            o_img_idx_r   <= commit_now ? job_img : o_img_idx_r;
            o_frame_cs    <= commit_now ? cs_run  : o_frame_cs;
            display_valid <= commit_now ? 1'b1    : display_valid;
            first_done    <= commit_now ? 1'b1    : first_done;
            st <= S_IDLE;
        end

        S_FAIL: begin
            write_req <= 1'b0;
            case (wr_buf)
                2'd0: if (bst0 == BS_FILLING) bst0 <= BS_EMPTY;
                2'd1: if (bst1 == BS_FILLING) bst1 <= BS_EMPTY;
                2'd2: if (bst2 == BS_FILLING) bst2 <= BS_EMPTY;
                default: if (bst3 == BS_FILLING) bst3 <= BS_EMPTY;
            endcase
            if (job_img != tgt_img) begin
                retry_cnt <= 4'd0;
                st        <= S_IDLE;
            end else if (retry_cnt < RETRY_MAX[3:0] - 4'd1) begin
                retry_cnt <= retry_cnt + 1'b1;
                st        <= S_ITEM;
            end else begin
                retry_cnt <= 4'd0;
                tgt_img   <= (job_img == img_cnt - 5'd1) ? 5'd0 : job_img + 5'd1;
                st        <= S_IDLE;
            end
        end

        // =============================================================
        // =============================================================
        S_REFILL: begin
            case (by_st)
                B_IDLE: begin
                    buf_rd   <= 10'd0;
                    coll_cnt <= 10'd0;
                    fat_coll <= 10'd0;
                    if (need_fat) begin
                        by_st <= B_FATREQ;
                    end else begin
                        cur_lba <= i_data_sec + (({4'd0, cur_clus} - 28'd2) << spc_shift) +
                                   {24'd0, sec_in_clus};
                        by_st   <= B_REQ;
                    end
                end

                B_FATREQ: begin
                    if (fat_valid && (fat_tag == (i_fat_sec0 + {25'd0, cur_clus[27:7]}))) begin
                        by_st <= B_FATDONE;
                    end else begin
                        o_sec_read <= 1'b1;
                        o_sec_addr <= i_fat_sec0 + {25'd0, cur_clus[27:7]};
                        fat_coll   <= 10'd0;
                        by_st      <= B_FATRD;
                    end
                end

                B_FATRD: begin
                    if (i_sec_data_valid) begin
                        fat_coll <= fat_coll + 1'b1;
                        case (fat_coll[1:0])
                            2'd0: fat_sh[7:0]   <= i_sec_data;
                            2'd1: fat_sh[15:8]  <= i_sec_data;
                            2'd2: fat_sh[23:16] <= i_sec_data;
                            default: begin
                                fat_sh[31:24] <= i_sec_data;
                                fat_ram[fat_coll[8:2]] <= {i_sec_data, fat_sh[23:0]};
                            end
                        endcase
                    end
                    if (i_sec_read_end) begin
                        if (fat_coll != 10'd512) begin
                            if (o_fail_code == 4'hA) o_fail_code <= 4'h3;
                            by_st <= B_IDLE;
                            st    <= S_FAIL;
                        end else begin
                            fat_tag   <= i_fat_sec0 + {25'd0, cur_clus[27:7]};
                            fat_valid <= 1'b1;
                            by_st     <= B_FATDONE;
                        end
                    end
                end

                B_FATDONE: begin
                    if ((fat_rd_r & 28'h0FFFFFFF) >= EOC_MIN ||
                        (fat_rd_r & 28'h0FFFFFFF) < 28'd2) begin
                        if (o_fail_code == 4'hA) o_fail_code <= 4'h4;
                        st <= S_FAIL;
                    end else begin
                        cur_clus    <= fat_rd_r & 28'h0FFFFFFF;
                        sec_in_clus <= 8'd0;
                        need_fat    <= 1'b0;
                        by_st       <= B_IDLE;
                    end
                end

                B_REQ: begin
                    o_sec_read <= 1'b1;
                    o_sec_addr <= cur_lba;
                    by_st      <= B_RD;
                end

                B_RD: begin
                    if (sec_to >= {SEC_TO_BIT{1'b1}}) begin
                        if (o_fail_code == 4'hA) o_fail_code <= 4'h3;
                        st <= S_FAIL;
                    end else if (i_sec_data_valid) begin
                        sec_ram[coll_cnt[8:0]] <= i_sec_data;
                        coll_cnt <= coll_cnt + 1'b1;
                        if (hdr_wait) begin
                            case (coll_cnt)
                                9'd0:  hdr_magic[7:0]    <= i_sec_data;
                                9'd1:  hdr_magic[15:8]   <= i_sec_data;
                                9'd2:  hdr_flen[7:0]     <= i_sec_data;
                                9'd3:  hdr_flen[15:8]    <= i_sec_data;
                                9'd4:  hdr_flen[23:16]   <= i_sec_data;
                                9'd5:  hdr_flen[31:24]   <= i_sec_data;
                                9'd10: hdr_off[7:0]      <= i_sec_data;
                                9'd11: hdr_off[15:8]     <= i_sec_data;
                                9'd12: hdr_off[23:16]    <= i_sec_data;
                                9'd13: hdr_off[31:24]    <= i_sec_data;
                                9'd14: hdr_dib[7:0]      <= i_sec_data;
                                9'd15: hdr_dib[15:8]     <= i_sec_data;
                                9'd16: hdr_dib[23:16]    <= i_sec_data;
                                9'd17: hdr_dib[31:24]    <= i_sec_data;
                                9'd18: hdr_w_raw[7:0]    <= i_sec_data;
                                9'd19: hdr_w_raw[15:8]   <= i_sec_data;
                                9'd20: hdr_w_raw[23:16]  <= i_sec_data;
                                9'd21: hdr_w_raw[31:24]  <= i_sec_data;
                                9'd22: hdr_h_raw[7:0]    <= i_sec_data;
                                9'd23: hdr_h_raw[15:8]   <= i_sec_data;
                                9'd24: hdr_h_raw[23:16]  <= i_sec_data;
                                9'd25: hdr_h_raw[31:24]  <= i_sec_data;
                                9'd26: hdr_planes[7:0]   <= i_sec_data;
                                9'd27: hdr_planes[15:8]  <= i_sec_data;
                                9'd28: hdr_bpp_raw[7:0]  <= i_sec_data;
                                9'd29: hdr_bpp_raw[15:8] <= i_sec_data;
                                9'd30: hdr_comp[7:0]     <= i_sec_data;
                                9'd31: hdr_comp[15:8]    <= i_sec_data;
                                default: ;
                            endcase
                        end
                    end
                    if (i_sec_read_end) begin
                        if (coll_cnt != 10'd512) begin
                            if (o_fail_code == 4'hA) o_fail_code <= 4'h3;
                            by_st <= B_IDLE;
                            st    <= S_FAIL;
                        end else begin
                            if (sec_in_clus + 8'd1 >= spc_reg) need_fat <= 1'b1;
                            else                              sec_in_clus <= sec_in_clus + 8'd1;
                            by_st <= B_DONE;
                        end
                    end
                end

                B_DONE: begin
                    by_st <= B_IDLE;
                    st    <= ret_st;
                end

                default: by_st <= B_IDLE;
            endcase
        end

        default: st <= S_IDLE;
        endcase
        end
    end
end

endmodule
