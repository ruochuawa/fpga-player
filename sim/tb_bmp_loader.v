// ============================================================================
//  tb_bmp_loader.v —— media/bmp_loader.v 的模块级仿真（ModelSim SE-64 10.1c）
//
//  不接真卡：用一个"假 SD 卡"按 LBA 应答扇区，数据来自
//      bmp_sim.img.hex        ——由 tools/bmp_expect.py --gensim 生成的迷你 FAT32 镜像
//      bmp_sim_meta.hex       ——每张图的期望值（宽高/stride/方向/缩放后尺寸/像素数/校验和/项号）
//      bmp_sim_frame.hex      ——每张图的**期望显示序整帧**（16x12 = 192 个词，按图序拼起来）
//  期望值与激发数据都出自那一个独立于 RTL 的 Python 工具链，和上板时"数码管 vs PC 脚本"同一口径。
//
//  本 tb 把整条**播放链路**串起来（不是只测 loader）：
//      fat32_read（M2 的解析器）→ 播放列表 → bmp_loader → 假 frame_store（含垂直翻转）
//  SD 请求口按 top_sp2.v 的做法分时复用（scan_busy ? fat32 : loader）。
//
//  检查项（每帧都查）：
//    1) 假 frame_store 还原出的**显示序整帧**与期望逐像素相等 ← 覆盖方向/缩放/黑边/对齐
//    2) 送进写 FIFO 的流校验和 == 期望校验和 ← 覆盖 RTL 的校验和算式与流顺序
//    3) 写 FIFO **从不溢出**（tb 故意把 FIFO 做浅、排空做慢，逼出背压路径）
//    4) 推送词数 == 面板像素数；失败码恒为 A；头字段诊断与期望一致
//    5) 图号按顺序前进（KEY1 驱动），预取路径也被走到
//
//  ⚠ $display 一律用英文：ModelSim 在中文 Windows 上按 GBK 写控制台，
//    源码里的 UTF-8 中文会被替换成 '?'（注释不受影响）。
//
//  跑法见 sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps

module tb_bmp_loader;

    localparam integer CLK_HALF   = 10;          // 50MHz
    localparam integer PW         = 16;          // 仿真面板（与 tools/bmp_expect.py 的 SIM_PANEL 一致）
    localparam integer PH         = 12;
    localparam integer FRAME_W    = PW * PH;     // 192
    localparam integer N_IMG      = 5;   // [M7g] 加了 IMG06(14x12)=638x480 等效
    localparam integer IMG_BYTES  = 192 * 512;   // 迷你卷 = 192 个扇区
    localparam integer BYTE_DIV   = 4;           // 假 SD：每 4 拍出一个字节
    localparam integer SD_LATENCY = 200;         // 请求到第一个字节的延迟（真卡是几十~几百拍）
    localparam integer FIFO_DEPTH = 220;         // 故意做浅
    localparam integer RESERVE    = 200;         // 只留 20 词的余量 ⇒ 逼出背压
    localparam integer DRAIN_DIV  = 7;           // 排空：每 7 拍写 1 个词

    reg clk = 0;
    reg rst = 1;
    always #CLK_HALF clk = ~clk;

    integer errors = 0;

    wire        fr_scan_done;
    wire [3:0]  fr_err;
    wire [15:0] fr_bmp_cnt, fr_wav_cnt, fr_pair_cnt, fr_item_cnt;
    wire [27:0] fr_first_clus;
    wire [31:0] fr_data_sec, fr_fat_sec0, fr_root_clus, fr_vol_base;
    wire [15:0] fr_bps;
    wire [7:0]  fr_spc;
    wire [4:0]  fr_bmp_item, fr_bmp_item_cnt;
    // 两个主机的请求口（按 top 的做法分时复用）
    wire        fr_sec_read;
    wire [31:0] fr_sec_addr;
    wire        ld_sec_read;
    wire [31:0] ld_sec_addr;
    wire        scan_busy;
    wire        bus_read = scan_busy ? fr_sec_read : ld_sec_read;
    wire [31:0] bus_addr = scan_busy ? fr_sec_addr : ld_sec_addr;

    wire [4:0]  ld_bmp_idx, ld_item_idx, ld_img_idx, ld_img_count, ld_load_img;
    // [M11a6] 上电"回到上次那张图"的激励 + 第一张的观测
    // ⚠ 真实 top 里 bmp_loader 在扫描期间被 `bmp_rst` 压着复位 ⇒ 请求必须**挂住**，
    //   等复位放开那一拍才给 `i_start_en`（这里照抄 top 的做法）
    reg         start_hold = 1'b1;
    reg  [4:0]  start_idx = 5'd1;
    wire        start_en = start_hold & ~rst;
    reg  [4:0]  first_img = 5'h1F;
    reg         first_seen = 1'b0;
    wire        ld_wr_req, ld_wr_en, ld_disp_valid, ld_load_busy, ld_hdr_bad;
    // [M11a6] 第一个**显示出来**的图号（验证"上电回到上次那张图"）
    always @(posedge clk) if (!rst && ld_disp_valid && !first_seen) begin
        first_seen <= 1'b1; first_img <= ld_img_idx;
    end
    wire [31:0] ld_wr_data, ld_frame_cs;
    wire [1:0]  ld_wr_buf, ld_rd_buf;
    wire        ld_vflip;
    wire        ld_next_pend, ld_bmp_ready;
    wire [19:0] ld_pixcnt;
    // ★ [M11a20] 让装载器**只认 4 张图**（池子正好装下全部）⇒ 复现「下一张已在池子里」的板级场景
    reg         force_cnt = 1'b1;
    wire [4:0]  bmp_cnt_eff = force_cnt ? 5'd4 : fr_bmp_item_cnt;
    wire [3:0]  ld_fail, ld_state;
    wire [15:0] ld_src_w, ld_src_h, ld_dest_w, ld_dest_h;
    wire [17:0] ld_stride;
    wire        ld_top_down;
    wire [7:0]  ld_bpp, ld_buf_dbg;

    // ★ [M11a32] 第二段：LOGO 放大判据（mini 面板 16x12，IMG04 8x4 → 16x8）
    reg         logo_zoom = 1'b0;
    reg         zoom_mode = 1'b0;
    reg         zoom_checked = 1'b0;
    reg [31:0]  exp_zoom [0:FRAME_W-1];

    // ★★ [M11a20] **牙齿**：每次切到第 k 张之后，"下一张"(k+1) 必须**再装一遍**。
    //   小图时 k+1 早就在池子里 ⇒ 没有 `post_rf` 这条一个装载都不会发
    //   （板级症状：切过去之后 7 段管一直空闲，随后再切的图有噪点）。
    reg  [4:0]  idx_d = 5'd0;
    integer     rf_wait = -1;
    integer     rf_expect = 0;
    integer     rf_ok = 0, rf_bad = 0;
    always @(posedge clk) begin
        if (rst) begin
            idx_d <= 5'd0; rf_wait = -1;
        end else begin
            idx_d <= ld_img_idx;
            if (ld_img_idx != idx_d) begin
                // 切图发生（k=ld_img_idx）：期待下一次装载就是 k+1（正序回绕）
                rf_expect = (ld_img_idx == (bmp_cnt_eff - 5'd1)) ? 0 : (ld_img_idx + 1);
                rf_wait   = 0;
            end else if (rf_wait >= 0) begin
                rf_wait = rf_wait + 1;
                if (ld_load_busy && (ld_load_img == rf_expect)) begin
                    rf_ok = rf_ok + 1; rf_wait = -1;
                end else if (rf_wait > 300) begin
                    rf_bad = rf_bad + 1; rf_wait = -1;
                    $display("  [ERR] after switching to img %0d: no reload of img %0d (post-switch refresh missing)",
                             idx_d, rf_expect);
                end
            end
        end
    end

    reg         key_next = 1, key_auto = 1;      // 按下 = 0
    wire        bmp_rst = rst | scan_busy;
    // 复位一放开就"消费"这次上电请求
    always @(posedge clk) if (!rst && !bmp_rst) start_hold <= 1'b0;

    reg  [31:0] fifo [0:FIFO_DEPTH-1];
    reg  [8:0]  wr_used;
    reg  [8:0]  wr_wp, wr_rp;
    reg  [23:0] frame_cnt;               // 已写进"SDRAM"的词数
    reg  [31:0] dram [0:FRAME_W-1];      // 还原出的显示序帧
    reg  [31:0] stream_cs;
    reg  [23:0] stream_cnt;
    reg  [7:0]  drain_div;
    reg         fs_fin_tgl;
    reg         vflip_l;
    reg         ack_r;
    reg  [2:0]  req_sr;
    reg         overflow_seen;

    wire fs_ack = req_sr[2];

    // ------------------------------------------------------------------
    // 镜像与期望值
    // ------------------------------------------------------------------
    reg [7:0]  img [0:IMG_BYTES-1];
    reg [31:0] exp_frame [0:N_IMG*FRAME_W-1];
    reg [31:0] meta [0:N_IMG*14-1];               // 每张 14 个字段（含 32bit 校验和）

    integer e_w, e_h, e_td, e_stride, e_off, e_dw, e_dh, e_x0, e_y0;
    integer e_pixcnt, e_cs, e_item, e_flip, e_k;

    // ------------------------------------------------------------------
    // 假 SD 卡（按 LBA 应答）
    // ------------------------------------------------------------------
    reg        sd_busy = 0;
    reg [31:0] sd_lba = 0;
    reg [9:0]  sd_cnt = 0;
    reg        sd_dv = 0;
    reg        sd_end = 0;
    reg [7:0]  sd_data = 0;
    reg [15:0] sd_wait = 0;


    // 状态机：等请求 →（延迟）→ 吐 512 字节 → 隔一拍报读完
    //   ⚠ 读完必须比最后一个字节**晚至少一拍**：DUT 是在最后一个字节那一拍才把字节锁存进
    //     签名/字段寄存器的，同拍判 read_end 会读到"还没更新"的旧值（写这个 tb 时真踩过：
    //     vbr_sig 只收到低字节 0x55，被误判成"不是 FAT 卷"）。
    //     真实 sd_card_sec_read_write 读完也是隔若干拍才给 read_end，所以这么建是忠实的。
    localparam CS_IDLE = 2'd0, CS_WAIT = 2'd1, CS_SEND = 2'd2, CS_END = 2'd3;
    reg [1:0]  cs = CS_IDLE;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            cs     <= CS_IDLE;
            sd_dv  <= 1'b0;
            sd_end <= 1'b0;
            sd_lba <= 32'd0;
            sd_cnt <= 10'd0;
            sd_wait<= 16'd0;
        end else begin
            sd_dv  <= 1'b0;
            sd_end <= 1'b0;
            case (cs)
                CS_IDLE: if (bus_read) begin
                    sd_lba  <= bus_addr;
                    sd_cnt  <= 10'd0;
                    sd_wait <= SD_LATENCY[15:0];
                    cs      <= CS_WAIT;
                end
                CS_WAIT: if (sd_wait == 16'd0) cs <= CS_SEND;
                         else sd_wait <= sd_wait - 16'd1;
                CS_SEND: begin
                    sd_dv   <= 1'b1;
                    sd_data <= img[(sd_lba * 512) + sd_cnt];
                    if (sd_cnt == 10'd511) cs <= CS_END;
                    else                   sd_cnt <= sd_cnt + 10'd1;
                end
                CS_END: begin
                    sd_end <= 1'b1;
                    cs     <= CS_IDLE;
                end
                default: cs <= CS_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // fat32_read（M2 的解析器，建播放列表）
    // ------------------------------------------------------------------
    wire [27:0] fr_rd_clus;
    wire [31:0] fr_rd_size;

    fat32_read fat32_read_m0 (
        .clk               (clk),
        .rst               (rst),
        .i_start           (1'b1),
        .i_logo_sel(3'd0),
        .i_logo_is_plain(1'b0),    // [M11a33]
        .i_logo_mode(1'b0),   // [M11a23] 本条判据不测 LOGO
        .o_gif_bmp(),         // [M11a33]
        .o_sec_read        (fr_sec_read),
        .o_sec_addr        (fr_sec_addr),
        .i_sec_data        (sd_data),
        .i_sec_data_valid  (sd_dv),
        .i_sec_read_end    (sd_end),
        .i_init_done       (1'b1),          // 假 SD 不需要初始化序列
        .i_timeout         (1'b0),
        .o_scan_busy       (scan_busy),
        .o_scan_done       (fr_scan_done),
        .o_err_code        (fr_err),
        .o_bmp_cnt         (fr_bmp_cnt),
        .o_wav_cnt         (fr_wav_cnt),
        .o_pair_cnt        (fr_pair_cnt),
        .o_item_cnt        (fr_item_cnt),
        .o_first_clus      (fr_first_clus),
        .i_bmp_idx         (ld_bmp_idx),
        .o_bmp_item        (fr_bmp_item),
        .o_bmp_item_cnt    (fr_bmp_item_cnt),
        .i_rd_idx          (ld_item_idx),
        .o_rd_name         (),
        .o_rd_clus         (fr_rd_clus),
        .o_rd_size         (fr_rd_size),
        .o_rd_iswav        (),
        .o_rd_pair         (),
        .o_data_sec        (fr_data_sec),
        .o_fat_sec0        (fr_fat_sec0),
        .o_root_clus       (fr_root_clus),
        .o_dbg_state       (),
        .o_bps             (fr_bps),
        .o_spc             (fr_spc),
        .o_vol_base        (fr_vol_base)
    );
    // ------------------------------------------------------------------
    // bmp_loader
    // ------------------------------------------------------------------

    bmp_loader #(
        .PANEL_W    (PW),
        .PANEL_H    (PH),
        .FIFO_DEPTH (FIFO_DEPTH),
        .RESERVE    (RESERVE),
        .DEBOUNCE_MS(0),
        .AUTO_TICKS (2000),
        .LOGO_ZOOM  (2),                // [M11a32] mini 面板 16x12：8x4 图放大 2 倍 = 16x8
        .ZOOM_REQ_W (8),
        .ZOOM_REQ_H (4)
    ) dut (
        .clk               (clk),
        .rst               (bmp_rst),
        .i_scan_done       (fr_scan_done),
        .i_scan_err        (fr_err),
        .i_bmp_cnt         (bmp_cnt_eff),          // 入表的 BMP 张数（[M11a20] 本判据压成 4）
        .o_bmp_idx         (ld_bmp_idx),
        .i_bmp_item        (fr_bmp_item),
        .o_item_idx        (ld_item_idx),
        .i_item_clus       (fr_rd_clus),
        .i_item_size       (fr_rd_size),
        .i_data_sec        (fr_data_sec),
        .i_fat_sec0        (fr_fat_sec0),
        .i_spc             (fr_spc),
        .o_sec_read        (ld_sec_read),
        .o_sec_addr        (ld_sec_addr),
        .i_sec_data        (sd_data),
        .i_sec_data_valid  (sd_dv),
        .i_sec_read_end    (sd_end),
        .i_sdr_init_done   (1'b1),
        .write_req         (ld_wr_req),
        .write_req_ack     (fs_ack),
        .write_en          (ld_wr_en),
        .write_data        (ld_wr_data),
        .i_wr_finish_tgl   (fs_fin_tgl),
        .i_wr_used         (wr_used),      // [tb] 假 frame_store 的占用（它才是这里的主）
        .write_buf_sel     (ld_wr_buf),
        .read_buf_sel      (ld_rd_buf),
        .o_wr_vflip        (ld_vflip),
        .key_next          (key_next),
        .i_start_idx       (start_idx),
        .i_init_idx        (start_idx),   // 复位初值路径也要测
        .i_start_en        (start_en),
        // ★ [M10f] 切图方向（正序/反序）—— **本 tb 只测正序**，反序另有专门判据
        .i_rev             (1'b0),
        .i_logo_zoom       (logo_zoom), // [M11a32] 第二段用放大测 8x4 → 16x8
        .key_auto          (key_auto),
        .display_valid     (ld_disp_valid),
        .o_img_idx         (ld_img_idx),
        .o_img_count       (ld_img_count),
        .o_load_busy       (ld_load_busy),
        .o_next_req_pending(ld_next_pend),
        .o_bmp_ready       (ld_bmp_ready),
        .o_hdr_bad_seen    (ld_hdr_bad),
        .o_pixel_cnt       (ld_pixcnt),
        .o_fail_code       (ld_fail),
        .o_state_code      (ld_state),
        .o_frame_cs        (ld_frame_cs),
        .o_src_w           (ld_src_w),
        .o_src_h           (ld_src_h),
        .o_stride          (ld_stride),
        .o_dest_w          (ld_dest_w),
        .o_dest_h          (ld_dest_h),
        .o_top_down        (ld_top_down),
        .o_bpp             (ld_bpp),
        .o_load_img        (ld_load_img),
        .o_buf_dbg         (ld_buf_dbg)
    );

    // ------------------------------------------------------------------
    // 假 frame_store：握手 + FIFO（浅、慢排空，逼背压）+ 垂直翻转 + 写完成
    // ------------------------------------------------------------------

    // ⚠ 这里所有计数必须**每拍只写一次**：同一 always 块里对同一寄存器写两次是"后者胜"，
    //   推送与排空撞在同一拍就会静默丢字（写这个 tb 时真踩过：192 个词只排空到 175，
    //   而 wr_used 却是 0 ⇒ 装载器永远等不到写完成）。真实 frame_store 用的是异步 FIFO IP，
    //   推/弹是两个端口，不存在这个问题。
    wire do_push  = ld_wr_en;
    wire do_drain = (drain_div == DRAIN_DIV - 1) && (wr_used != 9'd0);

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            wr_used <= 9'd0; wr_wp <= 9'd0; wr_rp <= 9'd0;
            frame_cnt <= 24'd0; stream_cs <= 32'd0; stream_cnt <= 24'd0;
            drain_div <= 8'd0; fs_fin_tgl <= 1'b0; vflip_l <= 1'b0; ack_r <= 1'b0;
            req_sr <= 3'b000; overflow_seen <= 1'b0;
        end else begin
            req_sr <= {req_sr[1:0], ld_wr_req};
            ack_r  <= req_sr[2];
            drain_div <= (drain_div == DRAIN_DIV - 1) ? 8'd0 : (drain_div + 8'd1);

            if (req_sr[2] & ~ack_r) begin
                // 应答沿：清 FIFO（与真实 frame_store 的 W_ACK 行为一致）
                wr_used    <= 9'd0;
                wr_wp      <= 9'd0;
                wr_rp      <= 9'd0;
                frame_cnt  <= 24'd0;
                stream_cs  <= 32'd0;
                stream_cnt <= 24'd0;
                vflip_l    <= ld_vflip;
            end else begin
                if (do_push) begin
                    if (wr_used >= FIFO_DEPTH) begin
                        overflow_seen <= 1'b1;
                        $display("[ERR] write FIFO overflow: depth=%0d", FIFO_DEPTH);
                    end else begin
                        fifo[wr_wp] <= ld_wr_data;
                        wr_wp       <= wr_wp + 9'd1;
                    end
                    stream_cs  <= {stream_cs[30:0], stream_cs[31]} ^
                                  (ld_wr_data + {8'd0, stream_cnt[23:0]});
                    stream_cnt <= stream_cnt + 24'd1;
                end
                if (do_drain) begin
                    // 翻转地址重映射：流第 r 行写到显示第 (PH-1-r) 行
                    dram[vflip_l ? ((PH - 1 - (frame_cnt / PW)) * PW + (frame_cnt % PW))
                                 : frame_cnt] <= fifo[wr_rp];
                    wr_rp     <= wr_rp + 9'd1;
                    frame_cnt <= frame_cnt + 24'd1;
                    if (frame_cnt + 24'd1 == FRAME_W)
                        fs_fin_tgl <= ~fs_fin_tgl;
                end
                wr_used <= wr_used + (do_push ? 9'd1 : 9'd0) - (do_drain ? 9'd1 : 9'd0);
            end
        end
    end

    // ------------------------------------------------------------------
    // 期望值装载
    // ------------------------------------------------------------------
    integer fh, j, rc;
    integer loaded_img;                  // 当前已校验到第几张
    integer frames_seen;
    integer src_px, m, n, sy, sx;        // [M11a32] 放大期望帧用
    reg [15:0] fw_meta;

    initial begin
        $readmemh("bmp_sim.img.hex", img);
        $readmemh("bmp_sim_frame.hex", exp_frame);
        // ★ [M11a32] 由"IMG04 的正常期望帧"反推放大后的期望帧：
        //   IMG04 是 8x4，正常帧里在 x0=4,y0=4（meta 表）；放大 2 倍 ⇒ 16x8，居中 y0=2。
        //   源像素 = exp_frame[2][(4+sy)*16 + (4+sx)]；目标 2x2 块复制。
        for (j = 0; j < FRAME_W; j = j + 1) exp_zoom[j] = 32'd0;
        for (sy = 0; sy < 4; sy = sy + 1) begin
            for (sx = 0; sx < 8; sx = sx + 1) begin
                src_px = exp_frame[2*FRAME_W + (4+sy)*PW + (4+sx)];
                for (m = 0; m < 2; m = m + 1)        // dy
                    for (n = 0; n < 2; n = n + 1)    // dx
                        exp_zoom[(2 + 2*sy + m)*PW + (2*sx + n)] = src_px;
            end
        end
        fh = $fopen("bmp_sim_meta.hex", "r");
        if (fh == 0) begin
            $display("==== tb_bmp_loader : FAIL (no bmp_sim_meta.hex) ====");
            $finish;
        end
        for (j = 0; j < N_IMG; j = j + 1) begin
            rc = $fscanf(fh, "%h %h %h %h %h %h %h %h %h %h %h %h %h %h\n",
                         meta[j*14+0], meta[j*14+1], meta[j*14+2], meta[j*14+3],
                         meta[j*14+4], meta[j*14+5], meta[j*14+6], meta[j*14+7],
                         meta[j*14+8], meta[j*14+9], meta[j*14+10], meta[j*14+11],
                         meta[j*14+12], meta[j*14+13]);
            if (rc != 14) $display("[ERR] meta line %0d fscanf rc=%0d", j, rc);
        end
        $fclose(fh);
        frames_seen = 0;
    end

    // ------------------------------------------------------------------
    // 每帧收完就对拍
    // ------------------------------------------------------------------
    integer k, bad;
    integer wl_cnt = 0;
    reg     fs_fin_d;
    // ⚠ 本帧的身份与诊断必须在 **write_req 应答那一拍** 锁存：
    //   装载器提交完立刻会开始预取下一张，o_load_img / 几何口马上就被覆盖了。
    reg [4:0]  job_img_l;
    reg [15:0] job_w_l, job_h_l, job_dw_l, job_dh_l;
    reg [17:0] job_stride_l;
    reg        job_flip_l, job_td_l;
    reg        job_pending;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            job_img_l <= 5'd0; job_pending <= 1'b0;
        end else begin
            if (fs_ack && !ack_r) begin
                job_img_l    <= ld_load_img;
                job_w_l      <= ld_src_w;
                job_h_l      <= ld_src_h;
                job_stride_l <= ld_stride;
                job_dw_l     <= ld_dest_w;
                job_dh_l     <= ld_dest_h;
                job_flip_l   <= ld_vflip;
                job_td_l     <= ld_top_down;
                job_pending  <= 1'b1;
            end
        end
    end

    always @(posedge clk) begin
        fs_fin_d <= fs_fin_tgl;
        if (fs_fin_tgl ^ fs_fin_d) begin
            k = job_img_l;
            job_pending = 1'b0;
            if (k >= N_IMG) begin
                $display("[ERR] load_img out of range: %0d", k);
                errors = errors + 1;
            end else if (zoom_mode) begin
                // ★ [M11a32] 第二段只看 IMG04(k=2) 的放大结果
                if (k == 2) begin
                    bad = 0;
                    for (j = 0; j < FRAME_W; j = j + 1)
                        if (dram[j] !== exp_zoom[j]) bad = bad + 1;
                    if (bad != 0) begin
                        $display("[ERR] ZOOM IMG04: %0d/%0d pixels differ", bad, FRAME_W);
                        for (j = 0; j < FRAME_W; j = j + 1)
                            if (dram[j] !== exp_zoom[j])
                                $display("    [DBG] pos %0d (x=%0d y=%0d) got %h exp %h",
                                         j, j % PW, j / PW, dram[j], exp_zoom[j]);
                        errors = errors + 1;
                    end
                    if (job_w_l !== 16'd8 || job_h_l !== 16'd4 ||
                        job_dw_l !== 16'd16 || job_dh_l !== 16'd8)
                        begin
                            $display("[ERR] ZOOM diag W=%0d H=%0d dest=%0dx%0d (exp 8x4 -> 16x8)",
                                     job_w_l, job_h_l, job_dw_l, job_dh_l);
                            errors = errors + 1;
                        end
                    if (wl_cnt !== FRAME_W)
                        begin
                            $display("[ERR] ZOOM words=%0d expected %0d", wl_cnt, FRAME_W);
                            errors = errors + 1;
                        end
                    if (bad == 0)
                        $display("  ZOOM image 2 (8x4 -> 16x8) OK  words=%0d", wl_cnt);
                    zoom_checked = 1'b1;
                end
            end else begin
                // 1) 显示序整帧逐像素
                bad = 0;
                for (j = 0; j < FRAME_W; j = j + 1)
                    if (dram[j] !== exp_frame[k*FRAME_W + j]) bad = bad + 1;
                if (bad != 0)
                    $display("[ERR] image %0d: %0d/%0d pixels differ", k, bad, FRAME_W);

                // 2) 流校验和
                e_cs = meta[k*14+10];
                if (stream_cs !== e_cs)
                    $display("[ERR] image %0d: stream cs=%08x expected %08x",
                             k, stream_cs, e_cs);

                // 3) 词数 / 头字段诊断
                if (wl_cnt !== FRAME_W)
                    $display("[ERR] image %0d: words=%0d expected %0d", k, wl_cnt, FRAME_W);
                if (job_w_l !== meta[k*14+0] || job_h_l !== meta[k*14+1] ||
                    job_stride_l !== meta[k*14+3] || job_dw_l !== meta[k*14+5] ||
                    job_dh_l !== meta[k*14+6] || job_flip_l !== meta[k*14+12] ||
                    job_td_l !== meta[k*14+2])
                    $display("[ERR] image %0d: hdr diag W=%0d H=%0d stride=%0d dest=%0dx%0d flip=%b td=%b",
                             k, job_w_l, job_h_l, job_stride_l, job_dw_l, job_dh_l,
                             job_flip_l, job_td_l);

                if (bad == 0)
                    $display("  image %0d (%0dx%0d) OK  cs=%08x  words=%0d  flip=%b",
                             k, meta[k*14+0], meta[k*14+1], stream_cs, wl_cnt, job_flip_l);
                else
                    errors = errors + 1;
            end
            frames_seen = frames_seen + 1;
            wl_cnt = 0;
        end
        // 统计本帧推送词数
        if (ld_wr_en && !req_sr[2]) wl_cnt = wl_cnt + 1;
        wl_cnt = (fs_fin_tgl ^ fs_fin_d) ? 0 : wl_cnt;
    end

    // ------------------------------------------------------------------
    // KEY1 驱动：空闲了就前进一张（让预取路径也走到）
    // ------------------------------------------------------------------
    integer key_wait = 0;
    initial key_next = 1;
    always @(posedge clk) begin
        if (rst) begin
            key_next <= 1'b1;
            key_wait <= 0;
        end else begin
            if (key_next == 1'b0 && key_wait > 40) begin
                key_next <= 1'b1;
                key_wait <= 0;
            end else if (key_next == 1'b1) begin
                key_wait <= key_wait + 1;
                if (key_wait > 600 && ld_state == 4'hA && frames_seen < N_IMG)
                    key_next <= 1'b0;
            end
        end
    end

    // ------------------------------------------------------------------
    // 收尾
    // ------------------------------------------------------------------
    integer cyc;
    localparam integer MAX_CYC = 400000;      // 4 张图 + 预取，实测 20 万拍内跑完

    initial begin
        rst = 1;
        repeat (20) @(posedge clk);
        rst = 0;
        // ★ [M11a6] 上电请求在第 2 张(索引 1)；它在 bmp_loader 复位期间发生，必须挂住
        for (cyc = 0; cyc < MAX_CYC; cyc = cyc + 1) begin
            @(posedge clk);
            if (frames_seen >= N_IMG) cyc = MAX_CYC;
        end
        repeat (200) @(posedge clk);
        $display("  frames=%0d  fail_code=%h  overflow=%b  images: %0d",
                 frames_seen, ld_fail, overflow_seen, ld_img_count);
        if (frames_seen < N_IMG) begin
            $display("[ERR] only %0d frames loaded in time", frames_seen);
            errors = errors + 1;
        end
        if (ld_fail !== 4'hA) begin
            $display("[ERR] fail_code=%h (expect A)", ld_fail);
            errors = errors + 1;
        end
        if (overflow_seen) errors = errors + 1;
        if (first_img !== 5'd1) begin
            $display("[ERR] boot start index ignored: first displayed image = %0d (expect 1)", first_img);
            errors = errors + 1;
        end else $display("  first displayed image = 1 (boot start index honored)");

        // ★★ [M11a32] 第二段：**LOGO 放大**。
        //   复位后从 IMG04(index=2) 开始（8x4），LOGO_ZOOM=2 ⇒ 目标 16x8，居中 y0=2；
        //   期望帧由 IMG04 的正常期望帧反推（每个源像素 2x2 复制）。
        zoom_mode  = 1'b1;
        logo_zoom  = 1'b1;
        start_idx  = 5'd2;
        rst = 1;
        repeat (20) @(posedge clk);
        rst = 0;
        for (cyc = 0; cyc < MAX_CYC; cyc = cyc + 1) begin
            @(posedge clk);
            if (zoom_checked) cyc = MAX_CYC;
        end
        if (!zoom_checked) begin
            $display("[ERR] ZOOM: no IMG04 frame was checked");
            errors = errors + 1;
        end
        if (ld_fail !== 4'hA) begin
            $display("[ERR] ZOOM: fail_code=%h (expect A)", ld_fail);
            errors = errors + 1;
        end

        // ★ [M11a20] 补刷判据：必须真的验到几次，且一次都不许漏
        $display("  post-switch reloads verified: %0d (bad %0d)", rf_ok, rf_bad);
        if (rf_ok < 3) begin
            $display("[ERR] post-switch refresh barely exercised (%0d checks)", rf_ok);
            errors = errors + 1;
        end
        if (rf_bad) errors = errors + rf_bad;
        if (errors == 0) $display("==== tb_bmp_loader : PASS ====");
        else             $display("==== tb_bmp_loader : FAIL (%0d) ====", errors);
        $finish;
    end

endmodule
