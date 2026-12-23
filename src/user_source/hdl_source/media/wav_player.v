`include "../user_source/hdl_source/params/display_params.vh"

module wav_player #(
    parameter SD_CLK_HZ = 50_000_000,
    parameter AUDIO_FS  = `V2_AUDIO_FS,
    parameter MAX_WAV   = 16
)(
    input  wire        sd_clk,
    input  wire        rst_sd,

    input  wire        i_scan_done,
    input  wire [5:0]  i_rd_cnt,
    output wire [4:0]  o_rd_idx,
    input  wire [27:0] i_rd_clus,
    input  wire [31:0] i_rd_size,
    input  wire        i_rd_iswav,
    input  wire [5:0]  i_rd_pair,

    input  wire        i_av_link,
    input  wire        i_sel_valid,
    input  wire [5:0]  i_sel_item,
    output reg         o_list_busy,
    output reg  [4:0]  o_wav_cnt,

    input  wire [31:0] i_data_sec,
    input  wire [31:0] i_fat_sec0,
    input  wire [7:0]  i_spc,

    output reg         o_sec_read,
    output reg  [31:0] o_sec_addr,
    input  wire        i_sec_data_valid,
    input  wire [7:0]  i_sec_data,
    input  wire        i_sec_end,

    input  wire        clk,             // video_clk
    input  wire        rst,             // = rst_all
    input  wire        i_tick,
    input  wire        i_play,

    output reg         o_valid,
    output reg  [23:0] o_left,
    output reg  [23:0] o_right,

    output reg         o_underrun,
    output wire [8:0]  o_fill,
    output reg  [3:0]  o_state_code,
    output reg  [3:0]  o_hdr_state,
    output reg         o_sec_fail,
    output wire        o_hdr_bad,
    output wire [3:0]  o_cur_idx,
    output wire [3:0]  o_rate_code
);

// ===========================================================================
// ===========================================================================
wire        fifo_full, fifo_empty;
wire [8:0]  fifo_wrusedw;
wire [31:0] fifo_dout;
reg         fifo_we, fifo_re, fifo_aclr;
reg  [31:0] fifo_di;

assign o_fill = fifo_wrusedw;

wfifo_32_32_512 u_afifo (
    .clkw       (sd_clk),
    .clkr       (clk),
    .rst        (fifo_aclr),
    .we         (fifo_we),
    .di         (fifo_di),
    .re         (fifo_re),
    .dout       (fifo_dout),
    .empty_flag (fifo_empty),
    .full_flag  (fifo_full),
    .wrusedw    (fifo_wrusedw)
);

// ===========================================================================
// ===========================================================================
reg [27:0] wav_clus [0:MAX_WAV-1];
reg [31:0] wav_size [0:MAX_WAV-1];
reg [4:0]  wav_item [0:MAX_WAV-1];
reg [5:0]  wav_pair [0:MAX_WAV-1];

// ===========================================================================
// ===========================================================================
reg [4:0]  cur_idx;
reg [4:0]  tgt_idx;
integer    ti;
always @* begin
    tgt_idx = cur_idx;
    if (i_av_link && (i_sel_item != 6'h3F))
        for (ti = 0; ti < MAX_WAV; ti = ti + 1)
            if ((ti < o_wav_cnt) && (wav_item[ti] == i_sel_item)) tgt_idx = ti[4:0];
end

localparam [1:0] SC_WAIT = 2'd0, SC_SCAN = 2'd1, SC_DONE = 2'd2;
reg [1:0] sc_st;
reg [5:0] sc_i;

assign o_rd_idx = (sc_st == SC_SCAN) ? sc_i[4:0] : 5'd0;

always @(posedge sd_clk or posedge rst_sd) begin
    if (rst_sd) begin
        sc_st <= SC_WAIT; sc_i <= 6'd0; o_list_busy <= 1'b0; o_wav_cnt <= 5'd0;
    end else begin
        case (sc_st)
        SC_WAIT: begin
            if (i_scan_done && (i_rd_cnt != 6'd0)) begin
                sc_i <= 6'd0; o_wav_cnt <= 5'd0;
                o_list_busy <= 1'b1;
                sc_st <= SC_SCAN;
            end
        end
        SC_SCAN: begin
            if (i_rd_iswav && (o_wav_cnt < MAX_WAV)) begin
                wav_clus[o_wav_cnt] <= i_rd_clus;
                wav_size[o_wav_cnt] <= i_rd_size;
                wav_item[o_wav_cnt] <= sc_i[4:0];
                wav_pair[o_wav_cnt] <= i_rd_pair;
                o_wav_cnt <= o_wav_cnt + 5'd1;
            end
            if ((sc_i + 6'd1) >= i_rd_cnt) begin
                o_list_busy <= 1'b0;
                sc_st       <= SC_DONE;
            end else begin
                sc_i <= sc_i + 6'd1;
            end
        end
        SC_DONE: ;
        default: sc_st <= SC_WAIT;
        endcase
    end
end

// ===========================================================================
// ===========================================================================
localparam [3:0]
    P_IDLE = 4'd0,
    P_SEC  = 4'd1,
    P_SECW = 4'd2,
    P_PUMP = 4'd3,
    P_CLUS = 4'd4,
    P_FAT  = 4'd5,
    P_FATW = 4'd6,
    P_ERR  = 4'd7;

reg [3:0]  p_st;
reg        hdr_rst;
reg [2:0]  spc_lg2;
always @* begin
    case (i_spc)
        8'd1:    spc_lg2 = 3'd0;
        8'd2:    spc_lg2 = 3'd1;
        8'd4:    spc_lg2 = 3'd2;
        8'd8:    spc_lg2 = 3'd3;
        8'd16:   spc_lg2 = 3'd4;
        8'd32:   spc_lg2 = 3'd5;
        8'd64:   spc_lg2 = 3'd6;
        default: spc_lg2 = 3'd7;      // 128
    endcase
end

reg [27:0] cur_clus;
wire [31:0] clus_sec_off = (cur_clus - 28'd2) << spc_lg2;
reg [7:0]  sec_in_clus;
reg [31:0] fat_sec;
reg [15:0] fat_off;

reg [7:0]  sec_buf [0:511];
reg [9:0]  sec_wp, sec_rp;

wire [8:0] fa = fat_off[8:0];
wire [8:0] fb = fa + 9'd1;
wire [8:0] fc = fa + 9'd2;
wire [8:0] fd = fa + 9'd3;
reg  [7:0] fat_b0, fat_b1, fat_b2, fat_b3;
always @(posedge sd_clk or posedge rst_sd) begin
    if (rst_sd) begin
        fat_b0 <= 8'd0; fat_b1 <= 8'd0; fat_b2 <= 8'd0; fat_b3 <= 8'd0;
    end else if ((p_st == P_FATW) && i_sec_data_valid) begin
        if (sec_wp[8:0] == fa) fat_b0 <= i_sec_data;
        if (sec_wp[8:0] == fb) fat_b1 <= i_sec_data;
        if (sec_wp[8:0] == fc) fat_b2 <= i_sec_data;
        if (sec_wp[8:0] == fd) fat_b3 <= i_sec_data;
    end
end
wire [27:0] next_clus = {fat_b3[3:0], fat_b2, fat_b1, fat_b0};

localparam [3:0]
    H_RIFF = 4'd0, H_RSZ = 4'd1, H_WAVE = 4'd2,
    H_CID  = 4'd3, H_CSZ = 4'd4, H_FMT = 4'd5,
    H_DATA = 4'd6, H_SKIP = 4'd7;
reg [3:0]  h_st;
reg [2:0]  h_cnt;
reg [31:0] h_acc;
reg [31:0] chunk_id, chunk_sz, data_left, skip_left;
reg [3:0]  fmt_cnt;
reg        hdr_bad;
reg [7:0]  fmt_a0, fmt_a1;          // audioFormat [0:1]
reg [7:0]  fmt_c0, fmt_c1;          // numChannels [2:3]
reg [7:0]  fmt_r0, fmt_r1, fmt_r2, fmt_r3;   // sampleRate [4:7]
reg [7:0]  fmt_b0;
reg [3:0]  rate_code;
reg        hdr_bad_seen;
reg [1:0]  pcm_byte;
reg [15:0] pcm_l, pcm_r;

reg  [7:0] byte_r;
always @(posedge sd_clk or posedge rst_sd)
    if (rst_sd) byte_r <= 8'd0;
    else        byte_r <= sec_buf[sec_rp[8:0]];

wire [7:0] byte_in  = byte_r;
wire       byte_ava = (p_st == P_PUMP) && (sec_rp != 10'd0);

always @(posedge sd_clk or posedge rst_sd) begin
    if (rst_sd)                 hdr_bad_seen <= 1'b0;
    else if (hdr_bad && !hdr_bad_seen) hdr_bad_seen <= 1'b1;
end
assign o_hdr_bad = hdr_bad_seen;
assign o_cur_idx = cur_idx[3:0];
assign o_rate_code = rate_code;

always @(posedge sd_clk or posedge rst_sd) begin
    if (rst_sd) begin
        p_st <= P_IDLE; cur_clus <= 28'd0; sec_in_clus <= 8'd0;
        fat_sec <= 32'd0; fat_off <= 16'd0;
        o_sec_read <= 1'b0; o_sec_addr <= 32'd0;
        sec_wp <= 10'd0; sec_rp <= 10'd0;
        fifo_aclr <= 1'b0;
        o_state_code <= 4'h0;
        cur_idx <= 5'd0; hdr_rst <= 1'b0;
        o_sec_fail <= 1'b0;
    end else begin
        o_state_code <= p_st;
        hdr_rst <= 1'b0;

        case (p_st)
        P_IDLE: begin
            fifo_aclr <= 1'b1;
            if ((sc_st == SC_DONE) && i_sel_valid) begin
                fifo_aclr <= 1'b0;
                if ((o_wav_cnt == 5'd0) || (wav_clus[tgt_idx] < 28'd2)) p_st <= P_ERR;
                else begin
                    cur_idx     <= tgt_idx;
                    cur_clus    <= wav_clus[tgt_idx];
                    sec_in_clus <= 8'd0;
                    sec_rp      <= 10'd0;
                    p_st        <= P_SEC;
                end
            end
        end

        P_SEC: begin
            o_sec_read <= 1'b0;
            if (i_av_link && (tgt_idx != cur_idx)) begin
                cur_idx     <= tgt_idx;
                cur_clus    <= wav_clus[tgt_idx];
                sec_in_clus <= 8'd0;
                sec_rp      <= 10'd0;
                hdr_rst     <= 1'b1;
                p_st        <= P_SEC;
            end
            else if (hdr_bad) p_st <= P_ERR;
            else if (sec_in_clus >= i_spc) begin
                p_st <= P_CLUS;
            end
            else if (fifo_wrusedw <= 10'd320) begin
                o_sec_addr <= i_data_sec + clus_sec_off + {22'd0, sec_in_clus};
                o_sec_read <= 1'b1;
                sec_wp     <= 10'd0;
                p_st       <= P_SECW;
            end
        end

        P_SECW: begin
            o_sec_read <= 1'b0;
            if (i_sec_data_valid) begin
                sec_buf[sec_wp[8:0]] <= i_sec_data;
                sec_wp <= sec_wp + 10'd1;
            end
            if (i_sec_end) begin
                if (sec_wp == 10'd0) begin
                    o_sec_fail <= 1'b1;
                    p_st       <= P_SEC;
                end else begin
                    sec_rp      <= 10'd0;
                    sec_in_clus <= sec_in_clus + 8'd1;
                    p_st        <= P_PUMP;
                end
            end
        end

        P_PUMP: begin
            if (sec_rp >= 10'd512) p_st  <= P_SEC;
            else                   sec_rp <= sec_rp + 10'd1;
        end

        P_CLUS: begin
            fat_sec <= i_fat_sec0 + ((cur_clus << 2) >> 9);
            fat_off <= (cur_clus[26:0] << 2) & 27'h1FF;
            p_st    <= P_FAT;
        end

        P_FAT: begin
            o_sec_addr <= i_fat_sec0 + ((cur_clus << 2) >> 9);
            o_sec_read <= 1'b1;
            sec_wp     <= 10'd0;
            p_st       <= P_FATW;
        end

        P_FATW: begin
            o_sec_read <= 1'b0;
            if (i_sec_data_valid) begin
                sec_buf[sec_wp[8:0]] <= i_sec_data;
                sec_wp <= sec_wp + 10'd1;
            end
            if (i_sec_end) begin
                if (sec_wp == 10'd0) begin
                    o_sec_fail <= 1'b1;
                    p_st       <= P_CLUS;
                end
                else if (next_clus < 28'd2 || next_clus > 28'h0FFFFFF6)
                    p_st <= P_IDLE;
                else begin
                    cur_clus    <= next_clus;
                    sec_in_clus <= 8'd0;
                    p_st        <= P_SEC;
                end
            end
        end

        P_ERR: begin
            fifo_aclr <= 1'b1;
            if (i_av_link && (tgt_idx != cur_idx)) begin
                cur_idx <= tgt_idx;
                p_st    <= P_IDLE;
            end
        end
        default: p_st <= P_IDLE;
        endcase
    end
end

always @(posedge sd_clk or posedge rst_sd) begin
    if (rst_sd) begin
        h_st <= H_RIFF; h_cnt <= 3'd0; h_acc <= 32'd0;
        chunk_id <= 32'd0; chunk_sz <= 32'd0; data_left <= 32'd0;
        skip_left <= 32'd0; fmt_cnt <= 4'd0; hdr_bad <= 1'b0;
        pcm_byte <= 2'd0; pcm_l <= 16'd0; pcm_r <= 16'd0;
        o_hdr_state <= 4'd0;
        fifo_we <= 1'b0; fifo_di <= 32'd0;
    end else begin
        fifo_we <= 1'b0;
        o_hdr_state <= h_st;

        if (((p_st == P_IDLE) && (sc_st == SC_DONE)) || hdr_rst) begin
            h_st <= H_RIFF; h_cnt <= 3'd0; h_acc <= 32'd0;
            chunk_id <= 32'd0; chunk_sz <= 32'd0; data_left <= 32'd0;
            skip_left <= 32'd0; fmt_cnt <= 4'd0; hdr_bad <= 1'b0; pcm_byte <= 2'd0;
            fmt_a0 <= 8'd0; fmt_a1 <= 8'd0; fmt_c0 <= 8'd0; fmt_c1 <= 8'd0;
            fmt_r0 <= 8'd0; fmt_r1 <= 8'd0; fmt_r2 <= 8'd0; fmt_r3 <= 8'd0;
            fmt_b0 <= 8'd0;
        end

        if (byte_ava) begin
            case (h_st)
            // ---- RIFF / size / WAVE ----
            H_RIFF, H_WAVE: begin
                h_acc <= {h_acc[23:0], byte_in};
                h_cnt <= h_cnt + 3'd1;
                if (h_cnt == 3'd3) begin
                    if (h_st == H_RIFF) begin
                        if ({h_acc[23:0], byte_in} != 32'h52494646) hdr_bad <= 1'b1;  // "RIFF"
                        h_st <= H_RSZ;
                    end else begin
                        if ({h_acc[23:0], byte_in} != 32'h57415645) hdr_bad <= 1'b1;  // "WAVE"
                        h_st <= H_CID;
                    end
                    h_cnt <= 3'd0;
                end
            end
            H_RSZ: begin
                h_cnt <= h_cnt + 3'd1;
                if (h_cnt == 3'd3) begin h_cnt <= 3'd0; h_st <= H_WAVE; end
            end

            // ---- chunk id / size ----
            H_CID: begin
                h_acc <= (h_cnt == 3'd0) ? {24'd0, byte_in} : {h_acc[23:0], byte_in};
                h_cnt <= h_cnt + 3'd1;
                if (h_cnt == 3'd3) begin
                    chunk_id <= {h_acc[23:0], byte_in};
                    h_cnt    <= 3'd0;
                    h_st     <= H_CSZ;
                end
            end
            H_CSZ: begin
                h_acc <= (h_cnt == 3'd0) ? {24'd0, byte_in} : {h_acc[23:0], byte_in};
                h_cnt <= h_cnt + 3'd1;
                if (h_cnt == 3'd3) begin
                    h_cnt     <= 3'd0;
                    chunk_sz  <= {byte_in, h_acc[7:0], h_acc[15:8], h_acc[23:16]};
                    skip_left <= 32'd0;
                    fmt_cnt   <= 4'd0;
                    if (chunk_id == 32'h64617461) begin
                        h_st      <= H_DATA;
                        data_left <= {byte_in, h_acc[7:0], h_acc[15:8], h_acc[23:16]};
                    end else if (chunk_id == 32'h666D7420) h_st <= H_FMT;
                    else begin
                        if ({byte_in, h_acc[7:0], h_acc[15:8], h_acc[23:16]} == 32'd0)
                            h_st <= H_CID;
                        else begin
                            h_st      <= H_SKIP;
                            skip_left <= {byte_in, h_acc[7:0], h_acc[15:8], h_acc[23:16]}
                                         + {31'd0, byte_in[0]};
                        end
                    end
                end
            end

            // [0:1]=audioFormat [2:3]=numChannels [4:7]=rate [8:11]=byteRate
            H_FMT: begin
                fmt_cnt <= fmt_cnt + 4'd1;
                case (fmt_cnt)
                    4'd0 : fmt_a0 <= byte_in;
                    4'd1 : fmt_a1 <= byte_in;
                    4'd2 : fmt_c0 <= byte_in;
                    4'd3 : fmt_c1 <= byte_in;
                    4'd4 : fmt_r0 <= byte_in;
                    4'd5 : fmt_r1 <= byte_in;
                    4'd6 : fmt_r2 <= byte_in;
                    4'd7 : fmt_r3 <= byte_in;
                    4'd14: fmt_b0 <= byte_in;
                    default: ;
                endcase
                if (fmt_cnt == 4'd15) begin
                    fmt_cnt <= 4'd0;
                    if ({fmt_a1, fmt_a0}  != 16'd1  ||
                        {fmt_c1, fmt_c0}  != 16'd2  ||
                        {byte_in, fmt_b0} != 16'd16 ||
                        !(({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd48000) ||
                          ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd44100)))
                        hdr_bad <= 1'b1;
                    rate_code <= ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd48000) ? 4'd0 :
                                 ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd44100) ? 4'd1 :
                                 ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd32000) ? 4'd2 :
                                 ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd24000) ? 4'd3 :
                                 ({fmt_r3, fmt_r2, fmt_r1, fmt_r0} == 32'd22050) ? 4'd4 : 4'hF;
                    if (chunk_sz > 32'd16) begin
                        skip_left <= (chunk_sz - 32'd16) + {31'd0, chunk_sz[0]};
                        h_st      <= H_SKIP;
                    end else begin
                        h_st      <= H_CID;
                    end
                end
            end

            H_SKIP: begin
                if (skip_left == 32'd0) h_st <= H_CID;
                else begin
                    skip_left <= skip_left - 32'd1;
                    if (skip_left == 32'd1) h_st <= H_CID;
                end
            end

            H_DATA: begin
                case (pcm_byte)
                    2'd0: pcm_l[7:0]  <= byte_in;
                    2'd1: pcm_l[15:8] <= byte_in;
                    2'd2: pcm_r[7:0]  <= byte_in;
                    default: begin
                        fifo_di <= {pcm_l[15:0], byte_in, pcm_r[7:0]};
                        fifo_we <= ~fifo_full & ~hdr_bad;
                        data_left <= (data_left <= 32'd4) ? 32'd0 : (data_left - 32'd4);
                        if (data_left <= 32'd4) h_st <= H_CID;
                    end
                endcase
                pcm_byte <= pcm_byte + 2'd1;
            end
            default: h_st <= H_RIFF;
            endcase
        end
    end
end

// ===========================================================================
// ===========================================================================
reg [19:0] cnt_r;

always @(posedge clk or posedge rst) begin
    if (rst) begin
        o_valid <= 1'b0; o_left <= 24'd0; o_right <= 24'd0;
        o_underrun <= 1'b0; cnt_r <= 20'd0; fifo_re <= 1'b0;
    end else begin
        o_valid <= 1'b0;
        fifo_re <= 1'b0;
        if (i_tick && i_play) begin
            if (!fifo_empty) begin
                o_valid <= 1'b1;
                fifo_re <= 1'b1;
                o_left  <= {fifo_dout[31:16], 8'd0};
                o_right <= {fifo_dout[15:0],  8'd0};
                cnt_r   <= cnt_r + 20'd1;
            end else begin
                o_underrun <= 1'b1;
            end
        end
    end
end

endmodule
