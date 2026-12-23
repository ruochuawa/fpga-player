`include "../user_source/hdl_source/params/display_params.vh"

module flash_state #(
    parameter CLK_FREQ_HZ = 50_000_000,
    parameter SETTLE_MS   = 1000,
    parameter A_BASE      = 24'h000000,
    parameter B_BASE      = 24'h001000,
    parameter ARC_BASE    = 24'h010000,
    parameter BOOT_DELAY_MS = 26,
    parameter PAY_BYTES     = 67
)(
    input  wire        clk,
    input  wire        rst,

    input  wire        i_change,
    input  wire        i_force,

    input  wire        i_save_all,
    output reg         o_save_all,

    input  wire        i_switch_req,
    input  wire [2:0]  i_switch_to,
    output reg         o_switch_done,

    output reg         o_loaded,
    output reg         o_boot_done,
    output reg  [2:0]  o_set,
    output wire [1:0]  o_wr_mode,
    output wire [2:0]  o_wr_set,
    output reg         o_busy,
    output reg  [3:0]  o_dbg,
    output wire [27:0] o_diag,

    output reg  [7:0]  o_pay_idx,
    input  wire [7:0]  i_pay_byte,

    output wire [7:0]  o_rx_idx,
    output wire        o_rx_vld,
    output wire [7:0]  o_rx_byte,

    output reg         o_rec_ok,
    output reg         o_rec_bad,
    output reg         o_wr_done,

    output reg         o_req,
    output reg  [1:0]  o_cmd,
    output reg  [23:0] o_addr,
    output reg  [15:0] o_len,
    input  wire        i_fl_busy,
    input  wire        i_fl_done,
    input  wire        i_fl_err,
    input  wire [3:0]  i_fl_st,
    input  wire        i_vld,
    input  wire [7:0]  i_data,
    output reg         o_wvld,
    output reg  [7:0]  o_wdata,
    input  wire        i_wrdy
);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [15:0] HDR_BYTES = 16'd4;                       // magic / ~magic / seq / set
localparam [15:0] RECLEN    = 16'd5 + PAY_BYTES;
localparam [15:0] LAST_IDX  = RECLEN - 16'd1;

localparam integer SETTLE_CYC = (CLK_FREQ_HZ / 1000) * SETTLE_MS;
localparam integer BOOT_CYC   = (CLK_FREQ_HZ / 1000) * BOOT_DELAY_MS;

function integer clog2;
    input integer v;
    integer i;
    begin clog2 = 0; for (i = v - 1; i > 0; i = i >> 1) clog2 = clog2 + 1; end
endfunction
localparam integer SETTLE_BITS = (SETTLE_CYC < 2) ? 1 : clog2(SETTLE_CYC + 1);
localparam integer BOOT_BITS   = (BOOT_CYC   < 2) ? 1 : clog2(BOOT_CYC   + 1);

localparam [7:0] MAGIC  = 8'h5A;
localparam [7:0] NMAGIC = 8'hA5;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
localparam [3:0] S_BOOT  = 4'd0,
                 S_HDA   = 4'd1,
                 S_HDB   = 4'd2,
                 S_PICK  = 4'd3,
                 S_FULL  = 4'd4,
                 S_WAIT  = 4'd5,
                 S_ERASE = 4'd6,
                 S_WRITE = 4'd7;

reg  [3:0]  st;
reg  [BOOT_BITS-1:0]  boot_cnt;
reg  [SETTLE_BITS-1:0] settle_cnt;
reg         boot_done;
reg         pending;
reg         rd_seen, wr_seen;
reg  [7:0]  trace;

reg  [7:0]  seq;
reg         use_b;
reg  [2:0]  act_set;
reg  [2:0]  a_set, b_set, chosen_set, hdr_set;
reg         a_sa, b_sa, chosen_sa, hdr_sa;

reg         a_ok, b_ok;
reg  [7:0]  a_seq, b_seq;
reg         chosen_b, tried_other;
reg  [7:0]  chosen_seq;
reg         hdr_ok;

reg  [7:0]  rd_cnt, rd_sum;
reg         sum_ok;
reg  [7:0]  widx, wr_sum;

reg         sw_pending;
reg         sw_active;
reg  [2:0]  sw_to;
reg  [1:0]  rd_mode;
reg  [1:0]  wr_mode;
reg  [2:0]  wr_set;
assign o_wr_mode = wr_mode;
assign o_wr_set  = wr_set;

wire [7:0] seq_diff = b_seq - a_seq;
wire       b_newer  = (seq_diff != 8'd0) && (seq_diff[7] == 1'b0);
wire [7:0] seq_next = seq + 8'd1;

wire [23:0] arc_addr   = ARC_BASE + {9'd0, act_set, 12'b0};
wire [23:0] arc_t_addr = ARC_BASE + {9'd0, sw_to,   12'b0};
wire [23:0] wr_base    = (wr_mode == 2'd1) ? arc_addr : (use_b ? A_BASE : B_BASE);
wire [23:0] rd_base    = (rd_mode == 2'd1) ? arc_t_addr : (chosen_b ? B_BASE : A_BASE);

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire in_pay_rx = (st == S_FULL) && (rd_cnt >= HDR_BYTES[7:0])
                 && (rd_cnt < (HDR_BYTES[7:0] + PAY_BYTES[7:0]));
assign o_rx_vld  = i_vld && in_pay_rx;
assign o_rx_idx  = rd_cnt - HDR_BYTES[7:0];
assign o_rx_byte = i_data;

// ---------------------------------------------------------------------------
// [0]=5A [1]=A5 [2]=seq+1
// ---------------------------------------------------------------------------
wire [7:0] rec_byte =
    (widx == 8'd0) ? MAGIC :
    (widx == 8'd1) ? NMAGIC :
    (widx == 8'd2) ? seq_next :
    (widx == 8'd3) ? {wr_set, i_save_all, 1'b0, 1'b1, 2'b00} :
    (widx < (HDR_BYTES[7:0] + PAY_BYTES[7:0])) ? i_pay_byte :
                     wr_sum;

always @(*) begin
    if (widx >= HDR_BYTES[7:0]) o_pay_idx = widx - HDR_BYTES[7:0];
    else                        o_pay_idx = 8'd0;
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst) begin
        st         <= S_BOOT;
        boot_cnt   <= {BOOT_BITS{1'b0}};
        settle_cnt <= {SETTLE_BITS{1'b0}};
        boot_done  <= 1'b0;
        pending    <= 1'b0;
        rd_seen    <= 1'b0;
        wr_seen    <= 1'b0;
        trace      <= 8'd0;
        seq        <= 8'd0;
        use_b      <= 1'b0;
        act_set    <= 3'd0;
        a_set      <= 3'd0; b_set <= 3'd0; chosen_set <= 3'd0; hdr_set <= 3'd0;
        a_sa <= 1'b1; b_sa <= 1'b1; chosen_sa <= 1'b1; hdr_sa <= 1'b1;
        o_save_all <= 1'b1;
        a_ok       <= 1'b0; b_ok <= 1'b0; a_seq <= 8'hFF; b_seq <= 8'hFF;
        chosen_b   <= 1'b0; tried_other <= 1'b0; chosen_seq <= 8'd0;
        hdr_ok     <= 1'b0;
        rd_cnt     <= 8'd0; rd_sum <= 8'd0; sum_ok <= 1'b0;
        widx       <= 8'd0; wr_sum <= 8'd0;
        sw_pending <= 1'b0; sw_active <= 1'b0; sw_to <= 3'd0;
        wr_mode <= 2'd0; rd_mode <= 2'd0; wr_set <= 3'd0;
        o_req      <= 1'b0; o_cmd <= 2'd0; o_addr <= 24'd0; o_len <= 16'd0;
        o_wvld     <= 1'b0; o_wdata <= 8'h00;
        o_loaded   <= 1'b0; o_boot_done <= 1'b0; o_busy <= 1'b0; o_dbg <= 4'd0;
        o_rec_ok   <= 1'b0; o_rec_bad <= 1'b0; o_wr_done <= 1'b0;
        o_switch_done <= 1'b0; o_set <= 3'd0;
    end else begin
        trace[st] <= 1'b1;
        o_rec_ok  <= 1'b0;
        o_rec_bad <= 1'b0;
        o_switch_done <= 1'b0;

        case (st)
        S_BOOT: begin
            o_busy <= 1'b0;
            if (boot_cnt >= BOOT_CYC[BOOT_BITS-1:0]) begin
                boot_cnt <= {BOOT_BITS{1'b0}};
                rd_cnt   <= 8'd0;
                hdr_ok   <= 1'b1;
                st       <= S_HDA;
            end else begin
                boot_cnt <= boot_cnt + 1'b1;
            end
        end

        S_HDA: begin
            o_busy <= 1'b1;
            if (!o_req) begin
                o_req  <= 1'b1; o_cmd <= 2'd1; o_addr <= A_BASE;
                o_len  <= HDR_BYTES - 16'd1;
                rd_cnt <= 8'd0; rd_sum <= 8'd0; hdr_set <= 3'd0; hdr_sa <= 1'b1; hdr_ok <= 1'b1;
            end else if (i_fl_done) begin
                o_req <= 1'b0;
                a_ok  <= hdr_ok && !i_fl_err;
                a_seq <= rd_sum;
                a_set <= hdr_set;
                a_sa  <= hdr_sa;
                rd_cnt <= 8'd0; hdr_ok <= 1'b1;
                st    <= S_HDB;
            end
        end

        S_HDB: begin
            if (!o_req) begin
                o_req  <= 1'b1; o_cmd <= 2'd1; o_addr <= B_BASE;
                o_len  <= HDR_BYTES - 16'd1;
                rd_cnt <= 8'd0; rd_sum <= 8'd0; hdr_set <= 3'd0; hdr_sa <= 1'b1; hdr_ok <= 1'b1;
            end else if (i_fl_done) begin
                o_req <= 1'b0;
                b_ok  <= hdr_ok && !i_fl_err;
                b_seq <= rd_sum;
                b_set <= hdr_set;
                b_sa  <= hdr_sa;
                rd_cnt <= 8'd0;
                st    <= S_PICK;
            end
        end

        S_PICK: begin
            if (a_ok && b_ok) begin
                chosen_b   <= b_newer;
                chosen_seq <= b_newer ? b_seq : a_seq;
                chosen_set <= b_newer ? b_set : a_set;
                chosen_sa  <= b_newer ? b_sa  : a_sa;
                tried_other <= 1'b0;
                rd_mode    <= 2'd0;
                rd_cnt     <= 8'd0; rd_sum <= 8'd0;
                o_busy     <= 1'b1;
                st         <= S_FULL;
            end else if (a_ok) begin
                chosen_b <= 1'b0; chosen_seq <= a_seq; chosen_set <= a_set; chosen_sa <= a_sa;
                tried_other <= 1'b0; rd_mode <= 2'd0;
                rd_cnt <= 8'd0; rd_sum <= 8'd0; o_busy <= 1'b1;
                st <= S_FULL;
            end else if (b_ok) begin
                chosen_b <= 1'b1; chosen_seq <= b_seq; chosen_set <= b_set; chosen_sa <= b_sa;
                tried_other <= 1'b0; rd_mode <= 2'd0;
                rd_cnt <= 8'd0; rd_sum <= 8'd0; o_busy <= 1'b1;
                st <= S_FULL;
            end else begin
                act_set <= 3'd0;
                o_set   <= 3'd0;
                o_save_all  <= 1'b1;
                boot_done   <= 1'b1;
                o_boot_done <= 1'b1;
                o_loaded    <= 1'b0;
                o_busy      <= 1'b0;
                st          <= S_WAIT;
            end
        end

        S_FULL: begin
            if (i_vld) begin
                rd_seen <= 1'b1;
                if (rd_cnt < (HDR_BYTES[7:0] + PAY_BYTES[7:0]))
                    rd_sum <= rd_sum + i_data;
                rd_cnt <= rd_cnt + 8'd1;
            end
            if (!o_req) begin
                o_req  <= 1'b1; o_cmd <= 2'd1;
                o_addr <= rd_base;
                o_len  <= RECLEN - 16'd1;
                rd_cnt <= 8'd0; rd_sum <= 8'd0;
            end else if (i_fl_done) begin
                o_req <= 1'b0;
                if (rd_mode == 2'd1) begin
                    if (sum_ok && !i_fl_err) o_rec_ok  <= 1'b1;
                    else                     o_rec_bad <= 1'b1;
                    act_set <= sw_to;
                    o_set   <= sw_to;
                    wr_mode <= 2'd2;
                    wr_set  <= sw_to;
                    st      <= S_ERASE;
                end
                else if (sum_ok && !i_fl_err) begin
                    o_rec_ok    <= 1'b1;
                    o_loaded    <= 1'b1;
                    seq         <= chosen_seq;
                    use_b       <= chosen_b;
                    act_set     <= chosen_set;
                    o_set       <= chosen_set;
                    o_save_all  <= chosen_sa;
                    boot_done   <= 1'b1;
                    o_boot_done <= 1'b1;
                    o_busy      <= 1'b0;
                    st          <= S_WAIT;
                end else if (!tried_other && ((chosen_b && a_ok) || (!chosen_b && b_ok))) begin
                    tried_other <= 1'b1;
                    chosen_b    <= ~chosen_b;
                    chosen_seq  <= chosen_b ? a_seq : b_seq;
                    chosen_set  <= chosen_b ? a_set : b_set;
                    chosen_sa   <= chosen_b ? a_sa  : b_sa;
                    rd_cnt      <= 8'd0; rd_sum <= 8'd0;
                    st          <= S_FULL;
                end else begin
                    o_rec_bad   <= 1'b1;
                    o_loaded    <= 1'b0;
                    act_set     <= 3'd0;
                    o_set       <= 3'd0;
                    o_save_all  <= 1'b1;
                    boot_done   <= 1'b1;
                    o_boot_done <= 1'b1;
                    o_busy      <= 1'b0;
                    st          <= S_WAIT;
                end
            end
        end

        S_WAIT: begin
            o_busy <= 1'b0;
            o_wr_done <= 1'b0;
            if (!boot_done) begin
                settle_cnt <= {SETTLE_BITS{1'b0}};
            end else if (sw_pending) begin
                sw_pending <= 1'b0;
                if (sw_to == act_set) begin
                    o_switch_done <= 1'b1;
                end else begin
                    sw_active <= 1'b1;
                    o_set   <= sw_to;
                    wr_mode <= 2'd1;
                    wr_set  <= act_set;
                    o_busy  <= 1'b1;
                    st      <= S_ERASE;
                end
            end else if (i_change || i_force) begin
                pending    <= 1'b1;
                settle_cnt <= i_force ? SETTLE_CYC[SETTLE_BITS-1:0]
                                      : {SETTLE_BITS{1'b0}};
            end else if (pending) begin
                if (settle_cnt >= SETTLE_CYC[SETTLE_BITS-1:0]) begin
                    settle_cnt <= {SETTLE_BITS{1'b0}};
                    pending    <= 1'b0;
                    wr_mode    <= 2'd0;
                    wr_set     <= act_set;
                    o_busy     <= 1'b1;
                    st         <= S_ERASE;
                end else begin
                    settle_cnt <= settle_cnt + 1'b1;
                end
            end
        end

        S_ERASE: begin
            o_busy <= 1'b1;
            if (i_change || i_force) pending <= 1'b1;
            if (!o_req) begin
                o_req  <= 1'b1; o_cmd <= 2'd3;
                o_addr <= wr_base;
            end else if (i_fl_done) begin
                o_req <= 1'b0;
                if (i_fl_err) begin
                    case (wr_mode)
                    2'd1: begin rd_mode <= 2'd1; rd_cnt <= 8'd0; rd_sum <= 8'd0; st <= S_FULL; end
                    2'd2: begin sw_active <= 1'b0; o_switch_done <= 1'b1; o_busy <= 1'b0; st <= S_WAIT; end
                    default: begin o_busy <= 1'b0; st <= S_WAIT; end
                    endcase
                end else begin
                    widx   <= 8'd0;
                    wr_sum <= 8'd0;
                    st     <= S_WRITE;
                end
            end
        end

        S_WRITE: begin
            if (i_change || i_force) pending <= 1'b1;
            if (!o_req) begin
                o_req  <= 1'b1; o_cmd <= 2'd2;
                o_addr <= wr_base;
                o_len  <= RECLEN - 16'd1;
                widx   <= 8'd0;
            end else if (i_fl_done) begin
                o_req <= 1'b0; o_busy <= 1'b0; o_wvld <= 1'b0;
                o_wr_done <= 1'b1;
                if (!i_fl_err) begin
                    seq <= seq_next;
                    if (wr_mode != 2'd1) use_b <= ~use_b;
                    o_dbg <= {1'b0, i_fl_err, seq[1:0]};
                end
                case (wr_mode)
                2'd1: begin
                    rd_mode <= 2'd1; rd_cnt <= 8'd0; rd_sum <= 8'd0;
                    st      <= S_FULL;
                end
                2'd2: begin
                    sw_active     <= 1'b0;
                    o_switch_done <= 1'b1;
                    st            <= S_WAIT;
                end
                default: st <= S_WAIT;
                endcase
            end else if (o_wvld && i_wrdy) begin
                o_wvld <= 1'b0;
                if (widx < LAST_IDX) wr_sum <= wr_sum + o_wdata;
                widx   <= widx + 8'd1;
                wr_seen <= 1'b1;
            end else if (!o_wvld && (widx < RECLEN[7:0])) begin
                o_wvld  <= 1'b1;
                o_wdata <= rec_byte;
            end
        end

        default: st <= S_WAIT;
        endcase

        if (i_switch_req && !sw_active && !sw_pending) begin
            sw_pending <= 1'b1;
            sw_to      <= i_switch_to;
        end

        if ((st == S_HDA || st == S_HDB) && i_vld) begin
            if (rd_cnt == 8'd0)      hdr_ok <= (i_data == MAGIC);
            else if (rd_cnt == 8'd1) hdr_ok <= hdr_ok && (i_data == NMAGIC);
            else if (rd_cnt == 8'd2) rd_sum <= i_data;            // seq
            else if (rd_cnt == 8'd3) begin
                hdr_set <= i_data[7:5];
                hdr_sa  <= i_data[4];
                hdr_ok  <= hdr_ok && i_data[2];
            end
            rd_cnt  <= rd_cnt + 8'd1;
            rd_seen <= 1'b1;
        end

        if (st == S_FULL && !o_req) sum_ok <= 1'b0;
        if (st == S_FULL && i_vld && (rd_cnt == (HDR_BYTES[7:0] + PAY_BYTES[7:0])))
            sum_ok <= (i_data == rd_sum);
    end
end

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
assign o_diag = { st,
                  a_ok, b_ok, wr_seen, rd_seen,
                  i_fl_st,
                  widx[3:0],
                  trace[7:4],
                  trace[3:0],
                  3'b000, o_loaded };

endmodule
