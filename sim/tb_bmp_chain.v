// ============================================================================
//  tb_bmp_chain.v —— [M7g] ★ 真 bmp_loader + 真 frame_store + 显示读侧 的整链判据 ★
//
//  【为什么必须有这个 tb】
//    现在的两条 tb 都只覆盖了一半，**真装载器 + 真帧存储从来没一起跑过**：
//      · tb_bmp_loader —— bmp_loader 是真的，frame_store 是**假**的
//        （三行握手 + 一个浅 FIFO + 一个数组 dram[]，写完成在"最后一个词落数组那一拍"翻）
//      · tb_frame_store —— frame_store 是真的，装载方是"随便推一串词"
//    ⇒ 「装载器提交一帧 ↔ 帧存储把它显示出来」这条**交接**从来没被验过。
//
//  【板上现象（2026-10-11，待定位）】
//    每次上电后**最多一次**、**95% 出现在第一次切图**、**下一张图上有零星散点**；
//    源图**正好贴满面板（640×480）时不出现**，638×480 这类（会走黑边那两条状态）概率最高。
//
//  【本 tb 做什么】
//    把 tb_bmp_loader 的假 frame_store **换成真的 mem/frame_store.v**，
//    再按顶层 top_sp2.v 的接法把"写完成"接起来（mem 域 toggle → 3 级同步 → 装载器），
//    并补上**显示读侧**（照 vid_disp 的做法：帧首发 read_req、逐词 read_en 取数），
//    然后**每一帧被显示出来的时候，逐像素对黄金模型**。
//
//  【判据】
//    A 每一张装载完的图，写进 SDRAM 的整帧逐像素 == 黄金模型（沿用 tb_bmp_loader 口径）
//    B ★ **每一帧"被显示出来"的内容，逐像素 == 该图号的黄金模型** ★
//      —— 这一条才覆盖"提交了但还没落盘就被读走" / "换了缓冲号但读侧没跟上"这类问题。
//      修前如果真有问题，B 会报第几帧、差了多少个像素；修后必须一帧都不差。
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_bmp_chain;

    localparam integer CLK_HALF   = 10;          // 50MHz（sd_card_clk / write_clk）
    localparam integer MEM_HALF   = 4;           // 125MHz（ext_mem_clk）
    localparam integer RD_HALF    = 20;          // 25MHz（video_clk）
    localparam integer PW         = 16;          // 仿真面板（与 tools/bmp_expect.py 的 SIM_PANEL 一致）
    localparam integer PH         = 12;
    localparam integer FRAME_W    = PW * PH;     // 192
    localparam integer N_IMG      = 5;
    //   ↑ [M7g] 第 5 张 = IMG06(14x12) = 638x480 的等效迷你版
    localparam integer IMG_BYTES  = 192 * 512;   // 迷你卷 = 192 个扇区
    localparam integer SD_LATENCY = 200;
    localparam integer SDR_LAT    = 8;           // 行为级 SDRAM 读延迟（同 tb_frame_store）

    reg clk = 0;                                 // 50MHz
    reg mem_clk = 0;                             // 125MHz
    reg rd_clk = 0;                              // 25MHz
    reg rst = 1;
    always #CLK_HALF clk     = ~clk;
    always #MEM_HALF mem_clk = ~mem_clk;
    always #RD_HALF  rd_clk  = ~rd_clk;

    integer errors = 0;

    // ---- 全部声明集中在最前面（ModelSim 要求"先声明后使用"）----
    reg [7:0]  img [0:IMG_BYTES-1];
    reg [31:0] exp_frame [0:N_IMG*FRAME_W-1];
    reg [31:0] meta [0:N_IMG*14-1];
    wire [27:0] fr_rd_clus;
    wire [31:0] fr_rd_size;
    reg        sd_busy = 0;
    reg [31:0] sd_lba = 0;
    reg [9:0]  sd_cnt = 0;
    reg        sd_dv = 0;
    reg        sd_end = 0;
    reg [7:0]  sd_data = 0;
    reg [15:0] sd_wait = 0;
    reg [1:0]  cs = 2'd0;
    reg        video_read_req = 1'b0;
    reg        video_read_en  = 1'b0;

    // ---- 全部声明集中在最前面（ModelSim 要求"先声明后使用"）----




    // ---------------- fat32_read 的口 ----------------
    wire        fr_scan_done;
    wire [3:0]  fr_err;
    wire [15:0] fr_bmp_cnt, fr_wav_cnt, fr_pair_cnt, fr_item_cnt;
    wire [27:0] fr_first_clus;
    wire [31:0] fr_data_sec, fr_fat_sec0, fr_root_clus, fr_vol_base;
    wire [15:0] fr_bps;
    wire [7:0]  fr_spc;
    wire [4:0]  fr_bmp_item, fr_bmp_item_cnt;
    wire        fr_sec_read;
    wire [31:0] fr_sec_addr;
    wire        ld_sec_read;
    wire [31:0] ld_sec_addr;
    wire        scan_busy;
    wire        bus_read = scan_busy ? fr_sec_read : ld_sec_read;
    wire [31:0] bus_addr = scan_busy ? fr_sec_addr : ld_sec_addr;

    wire [4:0]  ld_bmp_idx, ld_item_idx, ld_img_idx, ld_img_count, ld_load_img;
    wire        ld_wr_req, ld_wr_en, ld_disp_valid, ld_load_busy, ld_hdr_bad;
    wire [31:0] ld_wr_data, ld_frame_cs;
    wire [1:0]  ld_wr_buf, ld_rd_buf;
    wire        ld_vflip;
    wire        ld_next_pend, ld_bmp_ready;
    wire [19:0] ld_pixcnt;
    wire [3:0]  ld_fail, ld_state;
    wire [15:0] ld_src_w, ld_src_h, ld_dest_w, ld_dest_h;
    wire [17:0] ld_stride;
    wire        ld_top_down;
    wire [7:0]  ld_bpp, ld_buf_dbg;

    reg         key_next = 1, key_auto = 1;      // 按下 = 0
    wire        bmp_rst = rst | scan_busy;

    // ---------------- 真 frame_store 的口 ----------------
    wire                   fs_write_req_ack, fs_write_finish;
    wire [8:0]             fs_wr_used;
    wire [20:0]            fs_write_cnt;
    wire                   fs_read_req_ack, fs_read_finish;
    wire [31:0]            fs_read_data;
    wire [1:0]             fs_disp_sel;
    wire                   App_rd_en, App_wr_en;
    wire [20:0]            App_rd_addr, App_wr_addr;
    wire [31:0]            App_wr_din;
    wire [3:0]             App_wr_dm;
    wire                   Sdr_rd_en;
    wire [31:0]            Sdr_rd_dout;
    reg                    Sdr_init_done = 0;
    wire                   trans_busy;
    wire [9:0]             trans_boundary;
    wire                   trans_done_pulse;

    // （Sdr_rd_en / Sdr_rd_dout 的驱动在下面的"行为级 SDRAM"里，紧挨着它们依赖的阵列）

    // ==================================================================
    //  写完成：完全照 top_sp2.v 的接法（mem 域把 write_finish 转 toggle，
    //          装载器在 50MHz 域同步回来）—— 这条线上就是可疑处之一
    // ==================================================================
    reg frame_write_toggle_mem;
    always @(posedge mem_clk or posedge rst) begin
        if (rst)                              frame_write_toggle_mem <= 1'b0;
        else if (fs_write_finish)             frame_write_toggle_mem <= ~frame_write_toggle_mem;
    end

    // ==================================================================
    //  bmp_loader（与 tb_bmp_loader 一致）
    // ==================================================================
    bmp_loader #(
        .PANEL_W    (PW),
        .PANEL_H    (PH),
        .FIFO_DEPTH (220),
        .RESERVE    (200),
        .DEBOUNCE_MS(0),
        .AUTO_TICKS (2000)
    ) dut (
        .clk               (clk),
        .rst               (bmp_rst),
        .i_scan_done       (fr_scan_done),
        .i_scan_err        (fr_err),
        .i_bmp_cnt         (fr_bmp_item_cnt),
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
        .i_sdr_init_done   (Sdr_init_done),
        .write_req         (ld_wr_req),
        .write_req_ack     (fs_write_req_ack),
        .write_en          (ld_wr_en),
        .write_data        (ld_wr_data),
        .i_wr_finish_tgl   (frame_write_toggle_mem),   // ★ 经 mem 域 toggle（真接法）
        .i_wr_used         (fs_wr_used),
        .write_buf_sel     (ld_wr_buf),
        .read_buf_sel      (ld_rd_buf),
        .o_wr_vflip        (ld_vflip),
        .key_next          (key_next),
        // [M11a8] 新增端口：本 tb 不测"回到上次那张图"，给固定值
        .i_start_idx       (5'd0),
        .i_start_en        (1'b0),
        .i_init_idx        (5'd0),
        // ★ [M10f] 切图方向（正序/反序）—— **本 tb 只测正序**，反序另有专门判据
        .i_rev             (1'b0),
        .i_logo_zoom       (1'b0),     // [M11a32]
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

    // ==================================================================
    //  真 frame_store
    // ==================================================================
    // ---- ★ [M7o] 转场接线：逐字照 top_sp2.v:878-879 ★ ----
    //   这一层就是 tb_bmp_chain 一直缺的：以前这里硬接 1'b0，等于**从来没跑过板上
    //   SW3 拨上** 的真实配置。板上 SW3 = cfg_disp_mode。
    localparam CFG_DISP_MODE = 1'b1;                 // ★ 1 = 复现"SW3 拨上"
    wire       trans_en_w      = CFG_DISP_MODE && (ld_rd_buf != fs_disp_sel);
    wire [1:0] trans_old_sel_w = fs_disp_sel;

    frame_store #(
        .FRAME_WIDTH  (PW),
        .FRAME_HEIGHT (PH),
        // ⚠ 真机的 BURST_SIZE=256、帧是 307200 词，所以"FIFO 里超过一个突发"立刻能起突发。
        //   本 tb 的迷你帧只有 192 词 < 256 ⇒ into_burst_now 永远不成立 ⇒ 写侧死等，
        //   而装载器又被 ROOM_MAX 挡着 ⇒ 双方互锁（搭这个 tb 时真踩到过）。
        .BURST_SIZE   (16),
        // [M7o] 转场几何按迷你帧等比缩：真机 W=640 / STEP=27（24 帧），
        //   这里 W=16(面板宽) / STEP=4 ⇒ 转场跨 5 帧（b = 0,4,8,12,16）。
        //   不这么缩的话 b 一步(27)就跨过整帧，转场在迷你帧里根本跑不出多帧行为。
        .TRANS_W      (PW),
        .TRANS_STEP   (4)
    ) fs (
        .rst               (rst),
        .mem_clk           (mem_clk),
        .Sdr_init_done     (Sdr_init_done),
        .Sdr_init_ref_vld  (1'b0),
        .Sdr_busy          (1'b0),
        .Sdr_rd_en         (Sdr_rd_en),
        .Sdr_rd_dout       (Sdr_rd_dout),
        .App_rd_en         (App_rd_en),
        .App_rd_addr       (App_rd_addr),
        .App_wr_en         (App_wr_en),
        .App_wr_addr       (App_wr_addr),
        .App_wr_din        (App_wr_din),
        .App_wr_dm         (App_wr_dm),

        .write_clk         (clk),
        .write_req         (ld_wr_req),
        .write_req_ack     (fs_write_req_ack),
        .write_finish      (fs_write_finish),
        .write_en          (ld_wr_en),
        .write_data        (ld_wr_data),
        .write_buf_sel     (ld_wr_buf),
        .i_wr_vflip        (ld_vflip),
        .write_len         (FRAME_W[20:0]),
        .o_wr_used         (fs_wr_used),
        .o_write_cnt       (fs_write_cnt),

        .read_clk          (rd_clk),
        .read_req          (video_read_req),
        .read_req_ack      (fs_read_req_ack),
        .read_finish       (fs_read_finish),
        .read_en           (video_read_en),
        .read_data         (fs_read_data),
        .read_buf_sel      (ld_rd_buf),
        .read_len          (FRAME_W[20:0]),
        .o_rdusedw         (),
        .o_app_rd_busy     (),
        .o_wr_busy         (),
        .o_disp_sel        (fs_disp_sel),

        .i_trans_en        (trans_en_w),        // ★ 照 top_sp2.v:878（电平，不是脉冲）
        .i_trans_old_sel   (trans_old_sel_w),   // ★ 照 top_sp2.v:879（组合直连 o_disp_sel）
        .o_trans_busy      (trans_busy),
        .o_trans_boundary  (trans_boundary),
        .o_trans_done_pulse(trans_done_pulse)
    );

    // ==================================================================
    //  行为级 SDRAM（用户口时序与 sdram.v 的 sdr_as_ram 一致 —— 同 tb_frame_store）
    // ==================================================================
    reg [31:0] mem [0:(1<<21)-1];
    reg        rd_v [0:SDR_LAT-1];
    reg [20:0] rd_a [0:SDR_LAT-1];
    integer    sd_i;

    assign Sdr_rd_en   = rd_v[SDR_LAT-1];
    assign Sdr_rd_dout = mem[rd_a[SDR_LAT-1]];

    // ★ 写延迟：真 SDRAM 核不会在 App_wr_en 当拍就把数据放进阵列。
    //   tb_frame_store / tb_bmp_loader 两个老 tb 都假设"当拍落盘"，**这一步从没被验过**。
    localparam integer WR_LAT = 8;
    localparam integer WR_LAT_DLY = (WR_LAT + 8) * (2*MEM_HALF);
    reg        wrq_en   [0:WR_LAT-1];
    reg [20:0] wrq_addr [0:WR_LAT-1];
    reg [31:0] wrq_din  [0:WR_LAT-1];
    integer    wi;
    always @(posedge mem_clk) begin
        wrq_en[0]   <= App_wr_en;
        wrq_addr[0] <= App_wr_addr;
        wrq_din[0]  <= App_wr_din;
        for (wi = 1; wi < WR_LAT; wi = wi + 1) begin
            wrq_en[wi]   <= wrq_en[wi-1];
            wrq_addr[wi] <= wrq_addr[wi-1];
            wrq_din[wi]  <= wrq_din[wi-1];
        end
        if (wrq_en[WR_LAT-1]) mem[wrq_addr[WR_LAT-1]] <= wrq_din[WR_LAT-1];
    end

    always @(posedge mem_clk) begin
        rd_v[0] <= App_rd_en;
        rd_a[0] <= App_rd_addr;
        for (sd_i = 1; sd_i < SDR_LAT; sd_i = sd_i + 1) begin
            rd_v[sd_i] <= rd_v[sd_i-1];
            rd_a[sd_i] <= rd_a[sd_i-1];
        end
    end

    // ---- 诊断计数器（定位"卡在哪"用）----
    integer c_wr_en = 0, c_rd_en = 0, c_wr_burst = 0, c_rd_grant = 0;
    integer c_ldreq = 0, c_sddv = 0;
    reg [1:0] arb_d = 2'd0;
    always @(posedge mem_clk) begin
        if (App_wr_en)            c_wr_en    = c_wr_en + 1;
    end
    always @(posedge clk) begin
        if (ld_sec_read) c_ldreq = c_ldreq + 1;
        if (sd_dv)       c_sddv  = c_sddv + 1;
        if (App_rd_en)            c_rd_en    = c_rd_en + 1;
        if (fs.o_wr_busy)         c_wr_burst = c_wr_burst + 1;
        if (fs.o_app_rd_busy)     c_rd_grant = c_rd_grant + 1;
    end

    // ==================================================================
    //  显示读侧（照 vid_disp：帧首发 read_req，应答后逐词 read_en）
    // ==================================================================
    reg [1:0]  rd_st = 2'd0;
    integer    rd_i = 0;
    // ★ [M7s] 读管道填充拍数**必须跟着 SDRAM 读延迟走**，不能写死 7。
    //   写死的话，扫 SDR_LAT 时高延迟会让 tb 自己读出错位的帧 ⇒ **假阳性**。
    //   （SDR_LAT=8 时 = 7，与原来一致。）
    localparam integer RD_SKIP = SDR_LAT - 1;
    reg [1:0] disp_sel_d = 2'd0;
    always @(posedge rd_clk) disp_sel_d <= fs_disp_sel;
    reg [1:0]  disp_buf_at_start;       // 帧首锁存的显示缓冲（= frame_store 的 o_disp_sel）
    reg [4:0]  disp_img_at_start;       // 帧首锁存的显示图号（= 装载器的 o_img_idx）
    reg        disp_valid_at_start;
    reg        trans_busy_at_start;     // [M7o] 帧首：本帧是不是转场帧
    // [M7o] 缓冲→图号 映射：转场判据要知道"旧图那块缓冲里装的是哪张图"
    //   ⚠ 声明必须在判据 B（用它）之前 —— ModelSim 要求"先声明后使用"。
    reg [4:0]  buf_img_map [0:3];

    reg [31:0] disp_frame [0:FRAME_W+63];   // [M7y] 多收 64 个词，判据里按内容对齐
    integer    disp_frames = 0;
    integer    chk_errs = 0;

    // "帧节拍"：每 FRAME_W + 64 拍开始一帧（不追求真实行场时序，只要读出整帧）
    integer frame_gap = 0;
    // 显示节拍：真实是 640x480@60Hz（16ms 一帧）。这里放慢到 ~120us(=3000 拍 @25MHz)，
    // 否则读侧会把 SDRAM 口占死、写突发永远拿不到（真机不会这样）。
    wire    frame_tick = (rd_st == 2'd0) && (frame_gap >= 3000);

    always @(posedge rd_clk or posedge rst) begin
        if (rst) begin
            rd_st <= 2'd0; rd_i <= 0; frame_gap <= 0;
            video_read_req <= 1'b0; video_read_en <= 1'b0;
        end else begin
            frame_gap <= frame_gap + 1;
            // ★ 最坏时序：显示缓冲号一变，**下一拍就开新帧去读**（模拟"刚提交就被读"）。
            //   真机上一帧 16ms、肯定比这宽松；这里故意把余量压到最小。
            if (fs_disp_sel != disp_sel_d) frame_gap <= 32'd3000;
            case (rd_st)
            2'd0: begin
                video_read_en <= 1'b0;
                if (frame_tick) begin
                    video_read_req <= 1'b1;
                    rd_st <= 2'd1;
                end
            end
            2'd1: begin
                if (fs_read_req_ack) begin
                    video_read_req <= 1'b0;
                    rd_i <= 0;

                    // ★ 帧首锁存"这一帧要显示谁" —— 与 frame_store 锁存 read_buf_sel 同拍
                    disp_buf_at_start   <= ld_rd_buf;
                    disp_img_at_start   <= ld_img_idx;
                    disp_valid_at_start <= ld_disp_valid;
                    trans_busy_at_start <= trans_busy;
                    frame_gap <= 0;
                    rd_st <= 2'd2;
                end
            end
            2'd2: begin
                video_read_en <= 1'b1;
                // ⚠ 帧首有 7 拍的"读管道填充"（FIFO show-ahead + 突发延迟），丢掉再收，
                //   否则整帧会晚 7 个词（搭这个 tb 时实测：got[7]==exp[0]）。
                if (rd_i < FRAME_W + 64) disp_frame[rd_i] <= fs_read_data;
                if (rd_i == FRAME_W + 64 + RD_SKIP - 1) begin
                    video_read_en <= 1'b0;
                    rd_st <= 2'd3;
                end else rd_i <= rd_i + 1;
            end
            default: begin
                video_read_en <= 1'b0;
                rd_st <= 2'd0;
            end
            endcase
        end
    end

    // ---------------- 判据 B：这一帧显示出来的东西对不对 ----------------
    //   ★ [M7o] 转场帧的正确判据（拿单图黄金去比转场帧必然全错，那是假阳性）：
    //     · 左半区（x <  b）：**必须**等于新图的 (x,y)
    //     · 右半区（x >= b）：**必须**等于**旧图那块缓冲**的 (x,y)
    //       旧图是哪张 = `buf_img_map[fs.sel_old_lat]`（缓冲→图号映射在 write_finish 时维护）
    //     ⇒ 这样"读错缓冲 / 读错地址 / 内容是旧的半写状态"全都能抓住。
    //   ⚠ 上一版只要求右半区"是某张图的像素"——**太松**：读错缓冲照样能过。
    //     记录在此，别再退回去。
    //   ⚠ 另一个踩过的坑：自己用 `o_trans_busy` 采样 + 记"上一张图号"会得到**假阳性**
    //     （"b=0 的纯旧图帧"被误判成脏点，实测 4 个）。b / trans 一律读
    //     `fs.trans_lat` / `fs.b_lat` 的内部锁存值。
    //   ⚠ 是不是转场帧 / b 是多少，用**层次引用直接读 frame_store 的内部锁存值**
    //     （`fs.trans_lat` / `fs.b_lat`）—— 本帧恒定，比在 rd_clk 域采 mem 域信号可靠。
    //     踩过：一开始用 `o_trans_busy` 采样 + 自己记"上一张图号"，结果把
    //     "b=0 的纯旧图帧"误判成脏点（4 个假阳性）—— 记录在此，别退回去。
    reg     chk_last_bad = 1'b0;
    integer dq, show_n, garbage_n, jj, col;
    integer ao, found_off, bad_at;
    reg     is_some_img;
    reg [31:0] exp_v;
    always @(negedge rd_clk) begin
        if (!rst && (rd_st == 2'd3)) begin
            if (disp_valid_at_start) begin
                chk_errs  = 0;
                garbage_n = 0;
                // ★★ [M7y] **按内容对齐**，不再靠固定拍数的 `RD_SKIP` ★★
                //   踩过（2026-10-13）：tb 原来用固定拍数丢帧首，隐含假设"读一发起数据马上到"；
                //   而**维护读会推迟显示读的开始** ⇒ 整帧晚一格 ⇒ 看起来像 RTL 坏了，
                //   其实是 tb 的读模型太脆（实测 got[5]==exp[4] 整帧位移）。
                //   ⇒ 判据改成"**在 0~64 里存在某个偏移使整帧逐词全对**"。
                //     仍然严格（内容错、读错缓冲、半写帧都抓得住），只是不再依赖管道延迟。
                found_off = -1;
                for (ao = 0; ao <= 64 && found_off < 0; ao = ao + 1) begin
                    bad_at = 0;
                    for (dq = 0; dq < FRAME_W && bad_at == 0; dq = dq + 1) begin
                        col = dq % PW;
                        exp_v = (fs.trans_lat && (col >= fs.b_lat))
                              ? exp_frame[buf_img_map[fs.sel_old_lat]*FRAME_W + dq]
                              : exp_frame[disp_img_at_start*FRAME_W + dq];
                        if (disp_frame[ao + dq] !== exp_v) bad_at = 1;
                    end
                    if (bad_at == 0) found_off = ao;
                end
                if (found_off < 0) begin
                    // 没有任何偏移能对上 ⇒ 真错。按最优偏移（失配最少）报错，便于看是位移还是内容错。
                    found_off = 0;
                    bad_at    = FRAME_W + 1;
                    for (ao = 0; ao <= 64; ao = ao + 1) begin
                        chk_errs = 0;
                        for (dq = 0; dq < FRAME_W; dq = dq + 1) begin
                            col = dq % PW;
                            exp_v = (fs.trans_lat && (col >= fs.b_lat))
                                  ? exp_frame[buf_img_map[fs.sel_old_lat]*FRAME_W + dq]
                                  : exp_frame[disp_img_at_start*FRAME_W + dq];
                            if (disp_frame[ao + dq] !== exp_v) chk_errs = chk_errs + 1;
                        end
                        if (chk_errs < bad_at) begin bad_at = chk_errs; found_off = ao; end
                    end
                    chk_errs  = 0;
                    garbage_n = 0;
                    for (dq = 0; dq < FRAME_W; dq = dq + 1) begin
                        col = dq % PW;
                        exp_v = (fs.trans_lat && (col >= fs.b_lat))
                              ? exp_frame[buf_img_map[fs.sel_old_lat]*FRAME_W + dq]
                              : exp_frame[disp_img_at_start*FRAME_W + dq];
                        if (disp_frame[found_off + dq] !== exp_v) begin
                            chk_errs = chk_errs + 1;
                            is_some_img = 1'b0;
                            for (jj = 0; jj < N_IMG; jj = jj + 1)
                                if (disp_frame[found_off + dq] === exp_frame[jj*FRAME_W + dq]) is_some_img = 1'b1;
                            if (!is_some_img) garbage_n = garbage_n + 1;
                        end
                    end
                end
                if (garbage_n != 0) chk_errs = chk_errs + garbage_n;
                disp_frames = disp_frames + 1;
                if (chk_errs != 0) begin
                    errors = errors + 1;
                    $display("  [ERR] t=%0t DISPLAYED frame %0d (img %0d, buf %0d, trans=%b b=%0d, best_off=%0d): %0d/%0d pixels WRONG%s",
                             $time, disp_frames, disp_img_at_start, disp_buf_at_start,
                             fs.trans_lat, fs.b_lat, found_off, chk_errs, FRAME_W,
                             (garbage_n != 0) ? " ★★ GARBAGE: 该像素不属于任何一张图 ★★" : "");
                    show_n = 0;
                    for (dq = 0; dq < FRAME_W && show_n < 8; dq = dq + 1) begin
                        col = dq % PW;
                        exp_v = (fs.trans_lat && (col >= fs.b_lat))
                              ? exp_frame[buf_img_map[fs.sel_old_lat]*FRAME_W + dq]
                              : exp_frame[disp_img_at_start*FRAME_W + dq];
                        if (disp_frame[found_off + dq] !== exp_v) begin
                            is_some_img = 1'b0;
                            for (jj = 0; jj < N_IMG; jj = jj + 1)
                                if (disp_frame[found_off + dq] === exp_frame[jj*FRAME_W + dq]) is_some_img = 1'b1;
                            $display("          word[%0d] col=%0d got=%08x exp=%08x (rhs=%b oldbuf=%0d oldimg=%0d is_some_img=%b)",
                                     dq, col, disp_frame[found_off + dq], exp_v,
                                     (fs.trans_lat && (col >= fs.b_lat)),
                                     fs.sel_old_lat, buf_img_map[fs.sel_old_lat], is_some_img);
                            show_n = show_n + 1;
                        end
                    end
                end else if (disp_frames <= 2 || chk_last_bad) begin
                    $display("        displayed frame %0d (img %0d, buf %0d, trans=%b b=%0d) matches golden  OK",
                             disp_frames, disp_img_at_start, disp_buf_at_start, fs.trans_lat, fs.b_lat);
                end
                chk_last_bad = (chk_errs != 0);
            end
        end
    end

    // ==================================================================
    //  假的 fat32 结果口 / 假 SD（与 tb_bmp_loader 一致）
    // ==================================================================


    localparam CS_IDLE = 2'd0, CS_WAIT = 2'd1, CS_SEND = 2'd2, CS_END = 2'd3;

    // ==========================================================================
    //  ★ [M7p] 短扇区注入 —— 复现板上的「拔卡 ⇒ 下一张图上半张乱码下半张正常」
    //    真卡在读失败时是**「只给 end、不给数据」**（M7-1/M7-2b 定的口径）；
    //    拔卡正好落在装载中途时，则是**给了前半截再断**。这里就注入后者。
    //    SD_SHORT_AT = 0 表示关闭注入（跑原来那套零回归）。
    // ==========================================================================
    integer  SD_SHORT_AT = 12;                    // ★ 第几笔扇区请求注入短扇区（0 = 关）
                                                  //   可用 vsim +short_at=0 覆盖（零回归那一路）
    localparam [9:0]    SD_SHORT_LEN = 10'd100;   //   只给 100 字节就 end（应给 512）
    integer  bus_req_cnt  = 0;
    reg      short_this   = 0;
    integer  short_served = 0;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            cs <= CS_IDLE; sd_dv <= 1'b0; sd_end <= 1'b0;
            sd_lba <= 32'd0; sd_cnt <= 10'd0; sd_wait <= 16'd0;
            bus_req_cnt = 0; short_this <= 1'b0; short_served = 0;
        end else begin
            sd_dv <= 1'b0; sd_end <= 1'b0;
            case (cs)
                CS_IDLE: if (bus_read) begin
                    sd_lba <= bus_addr; sd_cnt <= 10'd0; sd_wait <= SD_LATENCY[15:0];
                    bus_req_cnt = bus_req_cnt + 1;
                    short_this  <= (SD_SHORT_AT > 0) && (bus_req_cnt == SD_SHORT_AT);
                    if ((SD_SHORT_AT > 0) && (bus_req_cnt == SD_SHORT_AT))
                        $display("  [INJECT] t=%0t 第 %0d 笔扇区请求 (lba=%0d) 只给 %0d 字节就 end",
                                 $time, bus_req_cnt, bus_addr, SD_SHORT_LEN);
                    cs <= CS_WAIT;
                end
                CS_WAIT: if (sd_wait == 16'd0) cs <= CS_SEND;
                         else sd_wait <= sd_wait - 16'd1;
                CS_SEND: begin
                    sd_dv <= 1'b1; sd_data <= img[(sd_lba * 512) + sd_cnt];
                    if (sd_cnt == ((short_this && (SD_SHORT_AT > 0)) ? SD_SHORT_LEN : 10'd511)) begin
                        if (short_this && (SD_SHORT_AT > 0)) short_served = short_served + 1;
                        cs <= CS_END;
                    end else sd_cnt <= sd_cnt + 10'd1;
                end
                CS_END: begin sd_end <= 1'b1; cs <= CS_IDLE; end
                default: cs <= CS_IDLE;
            endcase
        end
    end

    fat32_read fat32_read_m0 (
        .clk               (clk), .rst (rst), .i_start (1'b1),
        .i_logo_sel(3'd0),
        .i_logo_is_plain(1'b0),    // [M11a33]
        .i_logo_mode(1'b0),   // [M11a23] 本条判据不测 LOGO
        .o_gif_bmp(),         // [M11a33]
        .o_sec_read        (fr_sec_read), .o_sec_addr (fr_sec_addr),
        .i_sec_data        (sd_data), .i_sec_data_valid (sd_dv), .i_sec_read_end (sd_end),
        .i_init_done       (1'b1), .i_timeout (1'b0),
        .o_scan_busy       (scan_busy), .o_scan_done (fr_scan_done), .o_err_code (fr_err),
        .o_bmp_cnt         (fr_bmp_cnt), .o_wav_cnt (fr_wav_cnt),
        .o_pair_cnt        (fr_pair_cnt), .o_item_cnt (fr_item_cnt),
        .o_first_clus      (fr_first_clus), .i_bmp_idx (ld_bmp_idx),
        .o_bmp_item        (fr_bmp_item), .o_bmp_item_cnt (fr_bmp_item_cnt),
        .i_rd_idx          (ld_item_idx), .o_rd_name (), .o_rd_clus (fr_rd_clus),
        .o_rd_size         (fr_rd_size), .o_rd_iswav (), .o_rd_pair (),
        .o_data_sec        (fr_data_sec), .o_fat_sec0 (fr_fat_sec0),
        .o_root_clus       (fr_root_clus), .o_dbg_state (), .o_bps (fr_bps),
        .o_spc             (fr_spc), .o_vol_base (fr_vol_base)
    );

    // ==================================================================
    //  素材 / 期望值
    // ==================================================================
    integer fh, j, rc;
    integer dummy_pa;
    integer frames_seen = 0;
    integer image_done = 0;
    wire [1:0] BUF0 = 2'd0, BUF1 = 2'd1, BUF2 = 2'd2, BUF3 = 2'd3;

    initial begin
        $readmemh("bmp_sim.img.hex", img);
        $readmemh("bmp_sim_frame.hex", exp_frame);
        // [M7p] 短扇区注入点可由命令行覆盖（找不到 +short_at= 就保持上面的默认值）
        dummy_pa = $value$plusargs("short_at=%d", SD_SHORT_AT);
        $display("  [M7p] 短扇区注入点 SD_SHORT_AT = %0d （0 = 关闭）", SD_SHORT_AT);
        fh = $fopen("bmp_sim_meta.hex", "r");
        if (fh == 0) begin
            $display("==== tb_bmp_chain : FAIL (no bmp_sim_meta.hex; run tools/bmp_expect.py --gensim) ====");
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
    end

    // ==================================================================
    //  判据 A：每张图"写进 SDRAM"的整帧 == 黄金模型
    //    （装载器报写完成 ⇒ 它选的那个缓冲里应当已经是完整的黄金帧）
    // ==================================================================
    reg        wf_d = 0;
    integer    wf_total = 0, wf_bad_total = 0;
    integer    wq;
    reg [4:0]  job_img_l = 5'd0;
    reg [1:0]  job_buf_l = 2'd0;
    reg        ack_d = 0;

    wire [20:0] buf0_base = 21'd0;
    wire [20:0] buf1_base = 21'd307200;
    wire [20:0] buf2_base = 21'd614400;
    wire [20:0] buf3_base = 21'd921600;
    function [20:0] buf_base; input [1:0] s;
        begin case (s) 2'd0: buf_base = buf0_base; 2'd1: buf_base = buf1_base;
                     2'd2: buf_base = buf2_base; default: buf_base = buf3_base; endcase end
    endfunction

    always @(posedge clk) begin
        ack_d <= fs_write_req_ack & ld_wr_req;
        if (fs_write_req_ack && !ack_d) begin
            job_img_l <= ld_load_img;
            job_buf_l <= ld_wr_buf;
        end
    end

    always @(negedge mem_clk) begin
        if (!rst && fs_write_finish && !wf_d) begin
            #(WR_LAT_DLY);   // 等真 SDRAM 核的写延迟过去再看阵列
            // ⚠ write_finish 只是"写命令都发出去了"，真 SDRAM 核还有写延迟（本 tb 建了 WR_LAT 拍）。
            //   所以**等 WR_LAT + 8 拍再验**，否则会稳定地误报最后 7 个词（实测过）。
            //   这一条本身是有用的记录：**提交时刻 ≠ 数据落盘时刻**。
            wf_total = wf_total + 1;
            wf_bad_total = 0;
            for (wq = 0; wq < FRAME_W; wq = wq + 1)
                if (mem[buf_base(job_buf_l) + wq] !== exp_frame[job_img_l*FRAME_W + wq])
                    wf_bad_total = wf_bad_total + 1;
            if (wf_bad_total != 0) begin
                errors = errors + 1;
                $display("  [ERR] t=%0t WRITTEN buf %0d (img %0d): %0d/%0d words not the golden frame",
                         $time, job_buf_l, job_img_l, wf_bad_total, FRAME_W);
            end else begin
                image_done = image_done + 1;
                buf_img_map[job_buf_l] = job_img_l;      // [M7o] 转场判据要用
                $display("        written buf %0d (img %0d) == golden frame  OK", job_buf_l, job_img_l);
            end
        end
        wf_d <= fs_write_finish;
    end

    // ==================================================================
    //  KEY1 驱动（同 tb_bmp_loader：空闲了就前进一张）
    // ==================================================================
    integer key_wait = 0;
    always @(posedge clk) begin
        if (rst) begin key_next <= 1'b1; key_wait <= 0; end
        else begin
            if (key_next == 1'b0 && key_wait > 40) begin
                key_next <= 1'b1; key_wait <= 0;
            end else if (key_next == 1'b1) begin
                key_wait <= key_wait + 1;
                if (key_wait > 2000 && ld_state == 4'hA && image_done < N_IMG)
                    key_next <= 1'b0;
            end
        end
    end

    // ==================================================================
    //  SDRAM 初始化 + 收尾
    // ==================================================================
    initial begin
        repeat (200) @(posedge mem_clk);
        Sdr_init_done = 1'b1;
    end

    integer cyc;
    localparam integer MAX_CYC = 900_000;
    initial begin
        $display("---- tb_bmp_chain ----");
        $display("  real bmp_loader + real frame_store + behavioural SDRAM + display read side");
        rst = 1;
        repeat (20) @(posedge clk);
        rst = 0;

        for (cyc = 0; cyc < MAX_CYC; cyc = cyc + 1) begin
            @(posedge clk);
            if (cyc % 100000 == 0)
                $display("  ... t=%0t scan=%b ld_state=%h fail=%h wrt=%0d disp=%0d rd_st=%0d req=%b ack=%b wrused=%0d wr_en=%0d rd_en=%0d wrburst=%0d rdgrt=%0d",
                         $time, scan_busy, ld_state, ld_fail, image_done, disp_frames,
                         rd_st, video_read_req, fs_read_req_ack, fs_wr_used,
                         c_wr_en, c_rd_en, c_wr_burst, c_rd_grant);
            if (cyc % 100000 == 0)
                $display("        ldreq=%0d sddv=%0d cs=%0d rw_st=%0d by_st=%0d wcnt=%0d lead=%0d",
                         c_ldreq, c_sddv, cs, dut.rw_st, dut.by_st, dut.wcnt, dut.black_left);
            if (image_done >= N_IMG && disp_frames > N_IMG) cyc = MAX_CYC;
        end
        repeat (500) @(posedge clk);

        $display("  [M7p] 假 SD 扇区请求总数 = %0d ；短扇区实际注入 = %0d 次",
                 bus_req_cnt, short_served);
        $display("  write-finish events = %0d ; images verified = %0d ; display frames = %0d",
                 wf_total, image_done, disp_frames);
        $display("  frames=%0d  fail_code=%h  img_count=%0d",
                 frames_seen, ld_fail, ld_img_count);

        if (image_done < N_IMG) begin
            errors = errors + 1;
            $display("  [ERR] only %0d images got written/verified", image_done);
        end
        if (disp_frames < N_IMG) begin
            errors = errors + 1;
            $display("  [ERR] only %0d display frames captured", disp_frames);
        end
        // [M7p] 失败码的期望值取决于有没有注入短扇区：
        //   注入 ⇒ **必须**报 3（扇区读异常）；不注入 ⇒ 必须一直是 A。
        //   ⚠ 这条本身也是个判据：注入之后如果还读到 A，说明装载器**根本没发现扇区不全**。
        if (SD_SHORT_AT == 0) begin
            if (ld_fail !== 4'hA) begin
                errors = errors + 1;
                $display("  [ERR] fail_code=%h (expect A，未注入)", ld_fail);
            end
        end else begin
            if (ld_fail !== 4'h3) begin
                errors = errors + 1;
                $display("  [ERR] fail_code=%h (expect 3 = 扇区读异常；注入了短扇区却没报错)",
                         ld_fail);
            end else begin
                $display("        fail_code=3 (扇区读异常) —— 注入短扇区后正是该报这个码  OK");
            end
        end

        $display("");
        if (errors == 0) $display("tb_bmp_chain : PASS");
        else             $display("tb_bmp_chain : FAIL (%0d errors)", errors);
        $display("");
        $finish;
    end

    initial begin
        #30_000_000;
        $display("tb_bmp_chain : FAIL (global timeout)");
        $finish;
    end

endmodule
