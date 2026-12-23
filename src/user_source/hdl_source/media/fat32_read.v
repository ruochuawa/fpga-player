`include "../user_source/hdl_source/params/display_params.vh"

module fat32_read #(
    parameter MAX_ITEMS  = 32,
    parameter GLOBAL_BIT = 26
)(
    input             clk,              // sd_card_clk 50MHz
    input             rst,
    input             i_start,
    input      [2:0]  i_dir_sel,
    output reg [7:0]  o_dir_bmp,
    input      [2:0]  i_logo_sel,
    input             i_logo_is_plain,
    input             i_logo_mode,
    output reg        o_logo_found,
    output reg [7:0]  o_gif_bmp,

    output reg        o_sec_read,
    output reg [31:0] o_sec_addr,
    input      [7:0]  i_sec_data,
    input             i_sec_data_valid,
    input             i_sec_read_end,
    input             i_init_done,
    input             i_timeout,

    output reg        o_scan_busy,
    output reg        o_scan_done,
    output reg  [3:0] o_err_code,
    output reg [15:0] o_bmp_cnt,
    output reg [15:0] o_wav_cnt,
    output reg [15:0] o_pair_cnt,
    output reg [15:0] o_txt_cnt,
    output reg [15:0] o_txt_pair_cnt,
    output reg [15:0] o_item_cnt,
    output reg [27:0] o_first_clus,

    input      [4:0]  i_bmp_idx,
    output     [4:0]  o_bmp_item,
    output reg [4:0]  o_bmp_item_cnt,

    input      [4:0]  i_txt_idx,
    output reg [27:0] o_txt_clus,
    output reg [31:0] o_txt_size,

    input      [4:0]  i_rd_idx,
    output     [63:0] o_rd_name,
    output     [27:0] o_rd_clus,
    output     [31:0] o_rd_size,
    output            o_rd_iswav,
    output     [5:0]  o_rd_pair,
    output            o_rd_istxt,
    output     [5:0]  o_rd_pair_txt,

    output     [31:0] o_data_sec,
    output     [31:0] o_fat_sec0,
    output     [31:0] o_root_clus,
    output     [3:0]  o_dbg_state,
    output     [15:0] o_bps,
    output     [7:0]  o_spc,
    output     [31:0] o_vol_base
);

localparam [3:0]
    F_IDLE     = 4'd0,
    F_WAITINIT = 4'd1,
    F_SEC0_REQ = 4'd2,
    F_SEC0_RD  = 4'd3,
    F_VBR_REQ  = 4'd12,
    F_VBR_RD   = 4'd13,
    F_FAT_REQ  = 4'd4,
    F_FAT_RD   = 4'd5,
    F_DIR_REQ  = 4'd6,
    F_DIR_RD   = 4'd7,
    F_PAIR_RD  = 4'd8,
    F_PAIR_RD2 = 4'd14,
    F_PAIR_CMP = 4'd11,
    F_DONE     = 4'd9,
    F_ERR      = 4'd10;

reg [3:0]  state;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [15:0] bps;
reg [7:0]  spc;
reg [3:0]  spc_shift;           // log2(spc)
reg [15:0] rsvd;
reg [7:0]  nfats;
reg [31:0] fatsz32;
reg [31:0] root_clus_p;
reg [15:0] vbr_cnt;
reg [15:0] vbr_sig;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [31:0] data_sec;
reg [31:0] fat_sec0;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [31:0] vol_base;
reg [511:0] part_shift;
reg [7:0]  vbr_b3, vbr_b4;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [27:0] cur_clus;
reg        searching;
reg        found;
reg [27:0] found_clus;
reg [7:0]  sec_in_clus;
reg [9:0]  sec_byte;
reg [4:0]  ent_byte;
reg [255:0] ent;
reg        dir_end;
reg [31:0] fat_word;
reg [9:0]  fat_cnt;
reg [9:0]  fat_off;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
reg [63:0] name_ram [0:MAX_ITEMS-1];
reg [27:0] clus_ram [0:MAX_ITEMS-1];
reg [31:0] size_ram [0:MAX_ITEMS-1];
reg        iswav_ram[0:MAX_ITEMS-1];
reg        istxt_ram[0:MAX_ITEMS-1];
reg [5:0]  pair_ram [0:MAX_ITEMS-1];
reg [5:0]  pair_txt_ram[0:MAX_ITEMS-1];
localparam [5:0] ITEM_MAX = MAX_ITEMS[5:0];
reg [4:0]  bmp_item_ram [0:MAX_ITEMS-1];
reg [5:0]  idx;
reg        seen_bmp;

reg [5:0]  pi, pj;
reg        pair_phase;
reg [63:0] cmp_name_pi, cmp_name_pj;
reg        cmp_wav_pi, cmp_wav_pj;
reg        cmp_txt_pi, cmp_txt_pj;
reg [5:0]  cmp_pair_pi, cmp_pair_pj;

reg [GLOBAL_BIT-1:0] gto;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [255:0] ent_nxt = {ent[247:0], i_sec_data};

wire [7:0]  b0   = ent_nxt[255:248];
wire [7:0]  b11  = ent_nxt[167:160];    // attr
wire [7:0]  b20  = ent_nxt[95:88];
wire [7:0]  b21  = ent_nxt[87:80];
wire [7:0]  b26  = ent_nxt[47:40];
wire [7:0]  b27  = ent_nxt[39:32];
wire [7:0]  b28  = ent_nxt[31:24];
wire [7:0]  b29  = ent_nxt[23:16];
wire [7:0]  b30  = ent_nxt[15:8];
wire [7:0]  b31  = ent_nxt[7:0];
wire [7:0]  e0   = ent_nxt[191:184];
wire [7:0]  e1   = ent_nxt[183:176];
wire [7:0]  e2   = ent_nxt[175:168];

wire is_endmark = (b0 == 8'h00);
wire is_deleted = (b0 == 8'hE5);
wire is_lfn     = (b11 == 8'h0F);
wire        is_dir     = b11[4] && !is_lfn;
wire        is_res_dir = is_dir &&
                         ((ent_nxt[255:248] & 8'hDF) == "R") &&
                         ((ent_nxt[247:240] & 8'hDF) == "E") &&
                         ((ent_nxt[239:232] & 8'hDF) == "S") &&
                         ( ent_nxt[231:224] >= "1") &&
                         ( ent_nxt[231:224] <= "8") &&
                         ( ent_nxt[223:216] == 8'h20);
wire [2:0]  res_idx    = ent_nxt[231:224] - 8'h31;        // '1'->0 … '8'->7
wire        is_gif_dir = is_dir &&
                         ((ent_nxt[255:248] & 8'hDF) == "G") &&
                         ((ent_nxt[247:240] & 8'hDF) == "I") &&
                         ((ent_nxt[239:232] & 8'hDF) == "F") &&
                         ( ent_nxt[231:224] >= "1") &&
                         ( ent_nxt[231:224] <= "8") &&
                         ( ent_nxt[223:216] == 8'h20);
wire [2:0]  gif_idx    = ent_nxt[231:224] - 8'h31;        // '1'->0 … '8'->7
wire        is_logo_plain = is_dir &&
                         ((ent_nxt[255:248] & 8'hDF) == "L") &&
                         ((ent_nxt[247:240] & 8'hDF) == "O") &&
                         ((ent_nxt[239:232] & 8'hDF) == "G") &&
                         ((ent_nxt[231:224] & 8'hDF) == "O") &&
                         ( ent_nxt[223:216] == 8'h20);
wire        name_match = i_logo_mode
                         ? (i_logo_is_plain ? is_logo_plain
                                            : (is_gif_dir && (gif_idx == i_logo_sel)))
                         : (is_res_dir && (res_idx == i_dir_sel));
wire is_volume  = (b11[3] == 1'b1);
wire is_file    = (b11[5] == 1'b1);
wire is_bmp     = ((e0 & 8'hDF) == "B") && ((e1 & 8'hDF) == "M") && ((e2 & 8'hDF) == "P");
wire is_wav     = ((e0 & 8'hDF) == "W") && ((e1 & 8'hDF) == "A") && ((e2 & 8'hDF) == "V");
wire is_txt     = ((e0 & 8'hDF) == "T") && ((e1 & 8'hDF) == "X") && ((e2 & 8'hDF) == "T");
wire item_ok    = !is_deleted && !is_endmark && !is_lfn && !is_volume && is_file
                  && (is_bmp || is_wav || is_txt);

wire [27:0] e_clus = {b21[3:0], b20, b27, b26};
wire [31:0] e_size = {b31, b30, b29, b28};

wire [31:0] cur_dir_sec = data_sec + {4'd0, ((cur_clus - 28'd2) << spc_shift)}
                          + {22'd0, sec_in_clus};
wire [27:0] fat_next    = fat_word[27:0];
wire        fat_is_tail = (fat_next >= 28'hFFFFFF8) || (fat_next < 28'd2);

wire [9:0]  fat_in_sec  = {3'd0, cur_clus[6:0]} << 2;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire bpb_ok = (bps == 16'd512) && (spc != 8'd0) &&
              ((spc & (spc - 8'd1)) == 8'd0) &&
              (fatsz32 != 32'd0) && (root_clus_p >= 32'd2) &&
              (root_clus_p < 32'h0FFFFFF8);

wire [7:0]  pt0 = part_shift[59 * 8 +: 8];      // 446+4 → (509-450)=59
wire [7:0]  pt1 = part_shift[43 * 8 +: 8];      // 462+4 → 43
wire [7:0]  pt2 = part_shift[27 * 8 +: 8];      // 478+4 → 27
wire [7:0]  pt3 = part_shift[11 * 8 +: 8];      // 494+4 → 11
wire [31:0] ps0 = {part_shift[52*8 +: 8], part_shift[53*8 +: 8],
                   part_shift[54*8 +: 8], part_shift[55*8 +: 8]};
wire [31:0] ps1 = {part_shift[36*8 +: 8], part_shift[37*8 +: 8],
                   part_shift[38*8 +: 8], part_shift[39*8 +: 8]};
wire [31:0] ps2 = {part_shift[20*8 +: 8], part_shift[21*8 +: 8],
                   part_shift[22*8 +: 8], part_shift[23*8 +: 8]};
wire [31:0] ps3 = {part_shift[ 4*8 +: 8], part_shift[ 5*8 +: 8],
                   part_shift[ 6*8 +: 8], part_shift[ 7*8 +: 8]};

wire f0 = ((pt0 == 8'h0B) || (pt0 == 8'h0C)) && (ps0 != 32'd0);
wire f1 = ((pt1 == 8'h0B) || (pt1 == 8'h0C)) && (ps1 != 32'd0);
wire f2 = ((pt2 == 8'h0B) || (pt2 == 8'h0C)) && (ps2 != 32'd0);
wire f3 = ((pt3 == 8'h0B) || (pt3 == 8'h0C)) && (ps3 != 32'd0);
wire        mbr_found = f0 | f1 | f2 | f3;
wire [31:0] mbr_start = f0 ? ps0 : f1 ? ps1 : f2 ? ps2 : ps3;

wire rd_bpb = (state == F_SEC0_RD) || (state == F_VBR_RD);

wire is_exfat = (vbr_b3 == "E") && (vbr_b4 == "X");

wire [3:0] bpb_err = (bps != 16'd512)                ? 4'h4 :
                     (spc == 8'd0)                   ? 4'h5 :
                     ((spc & (spc - 8'd1)) != 8'd0)  ? 4'h5 :
                     (fatsz32 == 32'd0)              ? 4'h6 :
                                                                4'h8;

wire        gto_max = (gto == {GLOBAL_BIT{1'b1}});
wire        abort   = (i_timeout || gto_max) && (state != F_DONE) && (state != F_ERR);

assign o_rd_name  = name_ram [i_rd_idx];
assign o_rd_clus  = clus_ram [i_rd_idx];
assign o_rd_size  = size_ram [i_rd_idx];
assign o_rd_iswav = iswav_ram[i_rd_idx];
assign o_rd_pair  = pair_ram [i_rd_idx];
assign o_rd_istxt    = istxt_ram[i_rd_idx];
assign o_rd_pair_txt = pair_txt_ram[i_rd_idx];
assign o_bmp_item = bmp_item_ram[i_bmp_idx];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [4:0] txt_l1 = bmp_item_ram[i_txt_idx];
wire [5:0] txt_l2 = pair_txt_ram [txt_l1];

always @(posedge clk or posedge rst) begin
    if (rst) begin
        o_txt_clus <= `V2_TXT_CLUS_NONE;
        o_txt_size <= 32'd0;
    end else begin
        o_txt_clus <= (txt_l2 == 6'h3F || clus_ram[txt_l2[4:0]] < 28'd2)
                      ? `V2_TXT_CLUS_NONE : clus_ram[txt_l2[4:0]];
        o_txt_size <= (txt_l2 == 6'h3F) ? 32'd0            : size_ram[txt_l2[4:0]];
    end
end

assign o_data_sec  = data_sec;
assign o_fat_sec0  = fat_sec0;
assign o_root_clus = root_clus_p;
assign o_dbg_state = state;
assign o_bps       = bps;
assign o_spc       = spc;
assign o_vol_base  = vol_base;

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
task bpb_commit;
    begin
        fat_sec0    <= vol_base + {16'd0, rsvd};
        data_sec    <= vol_base + {16'd0, rsvd} + ({24'd0, nfats} * fatsz32);
        spc_shift   <= (spc == 8'd1)  ? 4'd0 :
                       (spc == 8'd2)  ? 4'd1 :
                       (spc == 8'd4)  ? 4'd2 :
                       (spc == 8'd8)  ? 4'd3 :
                       (spc == 8'd16) ? 4'd4 :
                       (spc == 8'd32) ? 4'd5 :
                       (spc == 8'd64) ? 4'd6 : 4'd7;
        cur_clus    <= root_clus_p[27:0];
        sec_in_clus <= 8'd0;
        dir_end     <= 1'b0;
        seen_bmp    <= 1'b0;
        idx         <= 6'd0;
        searching   <= 1'b1;
        found       <= 1'b0;
        found_clus  <= 28'd0;
        o_dir_bmp   <= 8'd0;
        o_gif_bmp   <= 8'd0;
        o_logo_found <= 1'b0;
        state       <= F_DIR_REQ;
    end
endtask

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
wire [4:0]  pair_rd_idx  = (state == F_PAIR_RD2) ? pj[4:0] : pi[4:0];
wire [63:0] pair_name_rd = name_ram  [pair_rd_idx];
wire        pair_wav_rd  = iswav_ram [pair_rd_idx];
wire        pair_txt_rd  = istxt_ram [pair_rd_idx];
wire [5:0]  pair_sel_rd  = pair_phase ? pair_txt_ram[pair_rd_idx]
                                      : pair_ram    [pair_rd_idx];

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
always @(posedge clk or posedge rst) begin
    if (rst) begin
        state        <= F_IDLE;
        o_sec_read   <= 1'b0;
        o_sec_addr   <= 32'd0;
        o_scan_busy  <= 1'b1;
        o_scan_done  <= 1'b0;
        o_err_code   <= 4'h0;
        o_bmp_cnt    <= 16'd0;
        o_wav_cnt    <= 16'd0;
        o_pair_cnt   <= 16'd0;
        o_txt_cnt      <= 16'd0;
        o_txt_pair_cnt <= 16'd0;
        o_item_cnt   <= 16'd0;
        o_bmp_item_cnt <= 5'd0;
        o_first_clus <= 28'd0;
        bps          <= 16'd0;
        spc          <= 8'd0;
        spc_shift    <= 4'd0;
        rsvd         <= 16'd0;
        nfats        <= 8'd0;
        fatsz32      <= 32'd0;
        root_clus_p  <= 32'd0;
        vbr_cnt      <= 16'd0;
        vbr_sig      <= 16'd0;
        data_sec     <= 32'd0;
        fat_sec0     <= 32'd0;
        cur_clus     <= 28'd0;
        sec_in_clus  <= 8'd0;
        sec_byte     <= 10'd0;
        ent_byte     <= 5'd0;
        ent          <= 256'd0;
        dir_end      <= 1'b0;
        fat_word     <= 32'd0;
        fat_cnt      <= 10'd0;
        fat_off      <= 10'd0;
        idx          <= 6'd0;
        seen_bmp     <= 1'b0;
        pi           <= 6'd0;
        pj           <= 6'd0;
        pair_phase   <= 1'b0;
        vol_base     <= 32'd0;
        part_shift   <= 512'd0;
        vbr_b3       <= 8'd0;
        vbr_b4       <= 8'd0;
        cmp_name_pi  <= 64'd0;
        cmp_name_pj  <= 64'd0;
        cmp_wav_pi   <= 1'b0;
        cmp_wav_pj   <= 1'b0;
        cmp_txt_pi   <= 1'b0;
        cmp_txt_pj   <= 1'b0;
        cmp_pair_pi  <= 6'h3F;
        cmp_pair_pj  <= 6'h3F;
        gto          <= {GLOBAL_BIT{1'b0}};
    end else begin
        o_sec_read <= 1'b0;

        if (abort) begin
            state       <= F_ERR;
            o_err_code  <= i_timeout ? 4'h1 : 4'h7;
            o_scan_done <= 1'b1;
            o_scan_busy <= 1'b0;
        end else begin
            if ((state != F_DONE) && (state != F_ERR))
                gto <= gto + 1'b1;

            // ------------------------------------------------------------------
            // ------------------------------------------------------------------
            if (rd_bpb && i_sec_data_valid) begin
                vbr_cnt <= vbr_cnt + 16'd1;
                if (vbr_cnt == 16'd3) vbr_b3 <= i_sec_data;
                if (vbr_cnt == 16'd4) vbr_b4 <= i_sec_data;
                if (vbr_cnt == 16'd510) vbr_sig[7:0]  <= i_sec_data;
                if (vbr_cnt == 16'd511) vbr_sig[15:8] <= i_sec_data;
                if (vbr_cnt == 16'd11) bps[7:0]       <= i_sec_data;
                if (vbr_cnt == 16'd12) bps[15:8]      <= i_sec_data;
                if (vbr_cnt == 16'd13) spc            <= i_sec_data;
                if (vbr_cnt == 16'd14) rsvd[7:0]      <= i_sec_data;
                if (vbr_cnt == 16'd15) rsvd[15:8]     <= i_sec_data;
                if (vbr_cnt == 16'd16) nfats          <= i_sec_data;
                if (vbr_cnt == 16'd36) fatsz32[7:0]   <= i_sec_data;
                if (vbr_cnt == 16'd37) fatsz32[15:8]  <= i_sec_data;
                if (vbr_cnt == 16'd38) fatsz32[23:16] <= i_sec_data;
                if (vbr_cnt == 16'd39) fatsz32[31:24] <= i_sec_data;
                if (vbr_cnt == 16'd44) root_clus_p[7:0]   <= i_sec_data;
                if (vbr_cnt == 16'd45) root_clus_p[15:8]  <= i_sec_data;
                if (vbr_cnt == 16'd46) root_clus_p[23:16] <= i_sec_data;
                if (vbr_cnt == 16'd47) root_clus_p[31:24] <= i_sec_data;
            end
            if ((state == F_SEC0_RD) && i_sec_data_valid &&
                (vbr_cnt >= 16'd446) && (vbr_cnt <= 16'd509))
                part_shift <= {part_shift[503:0], i_sec_data};

            case (state)
            // --------------------------------------------------------------
            F_IDLE: begin
                if (i_start)
                    state <= F_WAITINIT;
            end
            // --------------------------------------------------------------
            F_WAITINIT: begin
                if (i_init_done)
                    state <= F_SEC0_REQ;
            end
            // --------------------------------------------------------------
            F_SEC0_REQ: begin
                o_sec_addr <= 32'd0;
                o_sec_read <= 1'b1;
                vbr_cnt    <= 16'd0;
                vbr_sig    <= 16'd0;
                part_shift <= 512'd0;
                vol_base   <= 32'd0;
                state      <= F_SEC0_RD;
            end
            F_SEC0_RD: begin
                if (i_sec_read_end) begin
                    if (vbr_sig != 16'hAA55) begin
                        state       <= F_ERR;
                        o_err_code  <= 4'h2;
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                    end else if (bpb_ok) begin
                        bpb_commit;
                    end else if (is_exfat) begin
                        state       <= F_ERR;
                        o_err_code  <= 4'hE;
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                    end else if (mbr_found) begin
                        vol_base <= mbr_start;
                        state    <= F_VBR_REQ;
                    end else begin
                        state       <= F_ERR;
                        o_err_code  <= bpb_err;
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                    end
                end
            end
            F_VBR_REQ: begin
                o_sec_addr <= vol_base;
                o_sec_read <= 1'b1;
                vbr_cnt    <= 16'd0;
                vbr_sig    <= 16'd0;
                state      <= F_VBR_RD;
            end
            F_VBR_RD: begin
                if (i_sec_read_end) begin
                    if (vbr_sig != 16'hAA55) begin
                        state       <= F_ERR;
                        o_err_code  <= 4'h2;
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                    end else if (bpb_ok) begin
                        bpb_commit;
                    end else begin
                        state       <= F_ERR;
                        o_err_code  <= 4'hD;
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                    end
                end
            end
            // --------------------------------------------------------------
            F_FAT_REQ: begin
                o_sec_addr <= fat_sec0 + {25'd0, cur_clus[27:7]};
                fat_off    <= fat_in_sec;
                o_sec_read <= 1'b1;
                fat_cnt    <= 10'd0;
                fat_word   <= 32'd0;
                state      <= F_FAT_RD;
            end
            F_FAT_RD: begin
                if (i_sec_data_valid) begin
                    if (($unsigned(fat_cnt) >= fat_off) &&
                        ($unsigned(fat_cnt) < (fat_off + 10'd4)))
                        fat_word <= {i_sec_data, fat_word[31:8]};
                    fat_cnt <= fat_cnt + 10'd1;
                end
                if (i_sec_read_end) begin
                    if (fat_is_tail) begin
                        if (searching) begin
                            cur_clus    <= root_clus_p[27:0];
                            sec_in_clus <= 8'd0;
                            dir_end     <= 1'b0;
                            searching   <= 1'b0;
                            state       <= F_DIR_REQ;
                        end else begin
                            state <= F_PAIR_RD;
                        end
                    end else begin
                        cur_clus    <= fat_next;
                        sec_in_clus <= 8'd0;
                        state       <= F_DIR_REQ;
                    end
                end
            end
            // --------------------------------------------------------------
            F_DIR_REQ: begin
                o_sec_addr <= cur_dir_sec;
                o_sec_read <= 1'b1;
                sec_byte   <= 10'd0;
                ent_byte   <= 5'd0;
                ent        <= 256'd0;
                state      <= F_DIR_RD;
            end
            F_DIR_RD: begin
                if (i_sec_data_valid) begin
                    ent      <= ent_nxt;
                    sec_byte <= sec_byte + 10'd1;
                    if (ent_byte == 5'd31) begin
                        if (searching) begin
                            if (is_endmark) begin
                                dir_end <= 1'b1;
                            end else if (is_res_dir) begin
                                o_dir_bmp[res_idx] <= 1'b1;
                                if (name_match && !found) begin
                                    found      <= 1'b1;
                                    found_clus <= e_clus;
                                end
                            end else if (is_gif_dir || is_logo_plain) begin
                                if (is_gif_dir) o_gif_bmp[gif_idx] <= 1'b1;
                                if (i_logo_mode && !found &&
                                    ((i_logo_is_plain && is_logo_plain) ||
                                     (!i_logo_is_plain && is_gif_dir && (gif_idx == i_logo_sel)))) begin
                                    found        <= 1'b1;
                                    found_clus   <= e_clus;
                                    o_logo_found <= 1'b1;
                                end
                            end
                        end else if (is_endmark) begin
                            dir_end <= 1'b1;
                        end else if (item_ok) begin
                            if (idx < MAX_ITEMS) begin
                                name_ram [idx[4:0]] <= ent_nxt[255:192];
                                clus_ram [idx[4:0]] <= e_clus;
                                size_ram [idx[4:0]] <= e_size;
                                iswav_ram[idx[4:0]] <= is_wav;
                                istxt_ram[idx[4:0]] <= is_txt;
                                pair_ram [idx[4:0]] <= 6'h3F;
                                pair_txt_ram[idx[4:0]] <= 6'h3F;
                                idx <= idx + 6'd1;
                            end
                            if (is_bmp) begin
                                o_bmp_cnt <= o_bmp_cnt + 16'd1;
                                if ((idx < MAX_ITEMS) && (o_bmp_item_cnt < ITEM_MAX)) begin
                                    bmp_item_ram[o_bmp_item_cnt] <= idx[4:0];
                                    o_bmp_item_cnt <= o_bmp_item_cnt + 5'd1;
                                end
                                if (!seen_bmp) begin
                                    o_first_clus <= e_clus;
                                    seen_bmp     <= 1'b1;
                                end
                            end else if (is_wav) begin
                                o_wav_cnt <= o_wav_cnt + 16'd1;
                            end else begin
                                o_txt_cnt <= o_txt_cnt + 16'd1;
                            end
                        end
                        ent      <= 256'd0;
                        ent_byte <= 5'd0;
                    end else begin
                        ent_byte <= ent_byte + 5'd1;
                    end
                end
                if (i_sec_read_end) begin
                    if (dir_end) begin
                        if (searching) begin
                            cur_clus    <= found ? found_clus : root_clus_p[27:0];
                            sec_in_clus <= 8'd0;
                            dir_end     <= 1'b0;
                            searching   <= 1'b0;
                            state       <= F_DIR_REQ;
                        end else begin
                            state <= F_PAIR_RD;
                        end
                    end else if ((sec_in_clus + 8'd1) < spc) begin
                        sec_in_clus <= sec_in_clus + 8'd1;
                        state       <= F_DIR_REQ;
                    end else begin
                        state <= F_FAT_REQ;
                    end
                end
            end
            // --------------------------------------------------------------
            F_PAIR_RD: begin
                cmp_name_pi <= pair_name_rd;
                cmp_wav_pi  <= pair_wav_rd;
                cmp_txt_pi  <= pair_txt_rd;
                cmp_pair_pi <= pair_sel_rd;
                state       <= F_PAIR_RD2;
            end
            F_PAIR_RD2: begin
                cmp_name_pj <= pair_name_rd;
                cmp_wav_pj  <= pair_wav_rd;
                cmp_txt_pj  <= pair_txt_rd;
                cmp_pair_pj <= pair_sel_rd;
                state       <= F_PAIR_CMP;
            end
            F_PAIR_CMP: begin
                if (pi >= idx) begin
                    if (!pair_phase) begin
                        pi         <= 6'd0;
                        pj         <= 6'd0;
                        pair_phase <= 1'b1;
                        state      <= F_PAIR_RD;
                    end else begin
                        o_item_cnt  <= {10'd0, idx};
                        o_scan_done <= 1'b1;
                        o_scan_busy <= 1'b0;
                        o_err_code  <= 4'hA;
                        state       <= F_DONE;
                    end
                end else begin
                    state <= F_PAIR_RD;
                    if (!cmp_wav_pi && !cmp_txt_pi && (cmp_pair_pi == 6'h3F)) begin
                        if (pj < idx) begin
                            if ((pair_phase ? cmp_txt_pj : cmp_wav_pj) &&
                                (cmp_pair_pj == 6'h3F) && (cmp_name_pj == cmp_name_pi)) begin
                                if (pair_phase) begin
                                    pair_txt_ram[pi[4:0]] <= pj;
                                    pair_txt_ram[pj[4:0]] <= pi;
                                    o_txt_pair_cnt <= o_txt_pair_cnt + 16'd1;
                                end else begin
                                    pair_ram[pi[4:0]] <= pj;
                                    pair_ram[pj[4:0]] <= pi;
                                    o_pair_cnt <= o_pair_cnt + 16'd1;
                                end
                                pi <= pi + 6'd1;
                                pj <= 6'd0;
                            end else begin
                                pj <= pj + 6'd1;
                            end
                        end else begin
                            pi <= pi + 6'd1;
                            pj <= 6'd0;
                        end
                    end else begin
                        pi <= pi + 6'd1;
                        pj <= 6'd0;
                    end
                end
            end
            // --------------------------------------------------------------
            F_DONE,
            F_ERR: begin
                o_scan_busy <= 1'b0;
            end
            default: state <= F_IDLE;
            endcase
        end
    end
end

endmodule

// ---------------------------------------------------------------------------
// 4'h4 = BPB_BytsPerSec ≠ 512 ┐
// ---------------------------------------------------------------------------
