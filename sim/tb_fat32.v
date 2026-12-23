// ============================================================================
//  tb_fat32.v —— media/fat32_read.v 的模块级仿真（ModelSim SE-64 10.1c）
//
//  不接真卡：用一个"假 SD 卡"按 LBA 应答扇区数据，数据来自
//      fat32_sim.img.hex  ——由 tools/fat32_expect.py --gensim 生成的迷你 FAT32 镜像
//      fat32_sim_expect.txt ——同一脚本算出的期望值（第一行 8 个数）
//  这样"期望值"与"激发数据"来自**同一个独立于 RTL 的工具链**，
//  和上板时"数码管 vs PC 脚本"的对拍是同一个口径。
//
//  检查项：
//   1) o_err_code == 4'hA（解析全程无错）
//   2) BMP 数 / WAV 数 / 配对数 / 列表项数 / 第一张 BMP 首簇号 == 期望值
//   3) data_sec / fat_sec0 / root_clus 推导正确
//   4) 列表内容：条目名与首簇、配对下标（BMP↔同名 WAV 双向成对）
//   5) 过滤正确：非 BMP/WAV 文件、LFN 项、已删除项都不入表
//
//  ⚠ $display 一律用英文：ModelSim 在中文 Windows 上按 GBK 写控制台，
//    源码里的 UTF-8 中文会被替换成 '?'（注释不受影响）。
//
//  跑法见 sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps

module tb_fat32;

    localparam integer CLK_HALF = 10;          // 50MHz
    localparam integer IMG_BYTES = 32768;      // ★ [M11a16] 放大：MBR(8)+卷(28)=36 扇区

    reg clk = 0;
    reg rst = 1;

    always #CLK_HALF clk = ~clk;

    // ------------------------------------------------------------------
    // 镜像与期望值
    // ------------------------------------------------------------------
    reg [7:0] img [0:IMG_BYTES-1];

    // 期望值：10 个数（$readmemh 读十六进制，比 $fscanf 稳）
    //   [0]bmp [1]wav [2]pair [3]item [4]first_clus [5]data_sec [6]fat_sec0 [7]root_clus
    //   [8]txt_cnt [9]txt_pair_cnt            ← [M9b] 追加在**队尾**，
    //     这样 exp[0..7] 的老语义一个字不改，老判据照旧
    reg [31:0] exp [0:9];

    integer e_bmp, e_wav, e_pair, e_item, e_first, e_data, e_fat0, e_root;
    integer e_txt, e_txtpair;             // [M9b]

    // 两种卷布局都要测：默认超软盘镜像；加 +MBR 跑"扇区 0 是 MBR 分区表"那份
    //   （真卡实测就是 MBR 布局，见媒体模块头注释）
    reg [8*24-1:0] img_file;
    reg [8*24-1:0] exp_file;
    reg [8*16-1:0] tb_name;

    initial begin
        if ($test$plusargs("MBR")) begin
            img_file = "fat32_sim_mbr.img.hex";
            exp_file = "fat32_sim_mbr_expect.hex";
            tb_name  = "tb_fat32_mbr";
        end else begin
            img_file = "fat32_sim.img.hex";
            exp_file = "fat32_sim_expect.hex";
            tb_name  = "tb_fat32";
        end
        $readmemh(img_file, img);
        $readmemh(exp_file, exp);
    end

    // ------------------------------------------------------------------
    // DUT 信号
    // ------------------------------------------------------------------
    reg         init_done;
    reg  [7:0]  sec_data;
    reg         sec_data_valid;
    reg         sec_read_end;
    wire        sec_read;            // DUT 输出的单拍请求（输出端口只能接 wire）
    wire [31:0] sec_addr;

    wire        scan_busy, scan_done;
    wire [3:0]  err_code;
    wire [15:0] bmp_cnt, wav_cnt, pair_cnt, item_cnt;
    wire [15:0] txt_cnt, txt_pair_cnt;                    // [M9b]
    wire [27:0] first_clus;
    wire [31:0] data_sec, fat_sec0, root_clus;
    wire [3:0]  dbg_state;

    reg  [4:0]  rd_idx;
    wire [63:0] rd_name;
    wire [27:0] rd_clus;
    wire [31:0] rd_size;
    wire        rd_iswav;
    wire [5:0]  rd_pair;
    wire        rd_istxt;                                 // [M9b]
    wire [5:0]  rd_pair_txt;

    reg  [4:0]  txt_idx;                                  // [M9b] "第 k 张图"
    wire [27:0] txt_clus;
    wire [31:0] txt_size;

    fat32_read #(
        .MAX_ITEMS  (32),
        .GLOBAL_BIT (20)              // 仿真里缩短整体超时（1M 拍 ≈ 20ms），别让失败用例跑太久
    ) dut (
        .clk              (clk),
        .rst              (rst),
        .i_start          (1'b1),
        .i_dir_sel        (3'd3),
        .i_logo_sel       (3'd0),
        .i_logo_is_plain(1'b0),       // [M11a33] 本 tb 不测 GIF 文件夹
        .i_logo_mode(1'b0),   // [M11a23] 本条判据不测 LOGO      // ★ [M11a16] RES4 不存在 ⇒ **根目录回退**（本 tb 的期望值就是根目录）
        .o_dir_bmp        (),            // ★ [M11a16] 本 tb 不看位图
        .o_gif_bmp        (),            // [M11a33]
        .o_sec_read       (sec_read),
        .o_sec_addr       (sec_addr),
        .i_sec_data       (sec_data),
        .i_sec_data_valid (sec_data_valid),
        .i_sec_read_end   (sec_read_end),
        .i_init_done      (init_done),
        .i_timeout        (1'b0),
        .o_scan_busy      (scan_busy),
        .o_scan_done      (scan_done),
        .o_err_code       (err_code),
        .o_bmp_cnt        (bmp_cnt),
        .o_wav_cnt        (wav_cnt),
        .o_pair_cnt       (pair_cnt),
        .o_txt_cnt        (txt_cnt),                      // [M9b]
        .o_txt_pair_cnt   (txt_pair_cnt),
        .o_item_cnt       (item_cnt),
        .o_first_clus     (first_clus),
        .i_txt_idx        (txt_idx),                      // [M9b]
        .o_txt_clus       (txt_clus),
        .o_txt_size       (txt_size),
        .i_rd_idx         (rd_idx),
        .o_rd_name        (rd_name),
        .o_rd_clus        (rd_clus),
        .o_rd_size        (rd_size),
        .o_rd_iswav       (rd_iswav),
        .o_rd_pair        (rd_pair),
        .o_rd_istxt       (rd_istxt),                     // [M9b]
        .o_rd_pair_txt    (rd_pair_txt),
        .o_data_sec       (data_sec),
        .o_fat_sec0       (fat_sec0),
        .o_root_clus      (root_clus),
        .o_dbg_state      (dbg_state)
    );

    // ------------------------------------------------------------------
    // 假 SD 卡：收到请求脉冲 → 隔一拍开始按 LBA 吐 512 字节 → 再一拍报读完
    //   （真实 SPI 每字节 320ns，这里每拍 1 字节 = 20ns，快 16 倍；时序无关，
    //     因为 DUT 侧是纯字节流逻辑）
    // ------------------------------------------------------------------
    localparam CS_IDLE = 2'd0, CS_SEND = 2'd1, CS_END = 2'd2;
    reg [1:0]  cs;
    reg [9:0]  bcnt;
    reg [31:0] lba;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            cs             <= CS_IDLE;
            bcnt           <= 10'd0;
            lba            <= 32'd0;
            sec_data       <= 8'd0;
            sec_data_valid <= 1'b0;
            sec_read_end   <= 1'b0;
        end else begin
            sec_data_valid <= 1'b0;
            sec_read_end   <= 1'b0;
            case (cs)
                CS_IDLE: begin
                    if (sec_read) begin
                        lba  <= sec_addr;
                        bcnt <= 10'd0;
                        cs   <= CS_SEND;
                    end
                end
                CS_SEND: begin
                    if (bcnt < 10'd512) begin
                        // data 与 valid 同拍更新 ⇒ 天然对齐
                        sec_data       <= img[{lba[6:0], bcnt[8:0]}];
                        sec_data_valid <= 1'b1;
                        bcnt           <= bcnt + 10'd1;
                    end else begin
                        cs <= CS_END;
                    end
                end
                CS_END: begin
                    sec_read_end <= 1'b1;
                    cs           <= CS_IDLE;
                end
                default: cs <= CS_IDLE;
            endcase
        end
    end

    // ------------------------------------------------------------------
    // 运行
    // ------------------------------------------------------------------
    integer errs = 0;
    integer k;
    integer cyc;
    integer watchdog;
    reg [63:0] nm;

    initial begin
        // 期望值：让另一个 initial 里的 $readmemh 先执行完（initial 的执行顺序不定）
        #1;
        if (exp[0] === 32'hx) begin
            $display("[ERR] %0s not loaded (run: python tools/fat32_expect.py --gensim sim)", exp_file);
            $finish;
        end
        e_bmp   = exp[0];
        e_wav   = exp[1];
        e_pair  = exp[2];
        e_item  = exp[3];
        e_first = exp[4];
        e_data  = exp[5];
        e_fat0  = exp[6];
        e_root  = exp[7];
        e_txt     = exp[8];                   // [M9b]
        e_txtpair = exp[9];

        init_done = 1'b0;
        rd_idx    = 5'd0;
        txt_idx   = 5'd0;
        rst       = 1'b1;
        repeat (10) @(posedge clk);
        rst       = 1'b0;
        repeat (100) @(posedge clk);
        init_done = 1'b1;                      // 模拟 sd_host 初始化完成

        // 等扫描结束（或看门狗超时）
        watchdog = 0;
        while (!scan_done && (watchdog < 3_000_000)) begin
            @(posedge clk);
            watchdog = watchdog + 1;
        end

        if (!scan_done) begin
            $display("");
            $display("==== %0s: TIMEOUT (state=%0d) ====", tb_name, dbg_state);
            $display("%0s : FAIL (scan never finished)", tb_name);
            $display("");
            $finish;
        end

        // 等几拍让输出稳定
        repeat (10) @(posedge clk);

        $display("");
        $display("==== %0s: FAT32 read-only parse (sim image) ====", tb_name);
        $display("  err_code   : %h (exp A)", err_code);
        $display("  BMP count  : %0d (exp %0d)", bmp_cnt,   e_bmp);
        $display("  WAV count  : %0d (exp %0d)", wav_cnt,   e_wav);
        $display("  pair count : %0d (exp %0d)", pair_cnt,  e_pair);
        $display("  TXT count  : %0d (exp %0d)", txt_cnt,   e_txt);
        $display("  TXT pairs  : %0d (exp %0d)", txt_pair_cnt, e_txtpair);
        $display("  item count : %0d (exp %0d)", item_cnt,  e_item);
        $display("  first clus : %0d (exp %0d)", first_clus, e_first);
        $display("  data_sec   : %0d (exp %0d)", data_sec,  e_data);
        $display("  fat_sec0   : %0d (exp %0d)", fat_sec0,  e_fat0);
        $display("  root_clus  : %0d (exp %0d)", root_clus, e_root);
        $display("");
        $display("  ---- playlist ----");
        for (k = 0; k < item_cnt; k = k + 1) begin
            rd_idx = k[4:0];
            #1;
            nm = rd_name;
            $display("  [%0d] %s clus=%0d size=%0d type=%s pair=%0d pair_txt=%0d",
                     k, nm, rd_clus, rd_size,
                     rd_iswav ? "WAV" : (rd_istxt ? "TXT" : "BMP"), rd_pair, rd_pair_txt);
        end
        rd_idx = 5'd0;
        #1;

        // ⚠ 一律用 !== 而不是 != ：否则期望值若没读到（x），"x != 值" 判为假 ⇒ 静默假 PASS
        if (err_code   !== 4'hA)   begin errs = errs + 1; $display("  [ERR] err_code != A"); end
        if (bmp_cnt    !== e_bmp)  begin errs = errs + 1; $display("  [ERR] BMP count mismatch"); end
        if (wav_cnt    !== e_wav)  begin errs = errs + 1; $display("  [ERR] WAV count mismatch"); end
        if (pair_cnt   !== e_pair) begin errs = errs + 1; $display("  [ERR] pair count mismatch"); end
        if (txt_cnt    !== e_txt)  begin errs = errs + 1; $display("  [ERR] TXT count mismatch"); end
        if (txt_pair_cnt !== e_txtpair) begin errs = errs + 1; $display("  [ERR] TXT pair count mismatch"); end
        if (item_cnt   !== e_item) begin errs = errs + 1; $display("  [ERR] item count mismatch"); end
        if (first_clus !== e_first)begin errs = errs + 1; $display("  [ERR] first cluster mismatch"); end
        if (data_sec   !== e_data) begin errs = errs + 1; $display("  [ERR] data_sec mismatch"); end
        if (fat_sec0   !== e_fat0) begin errs = errs + 1; $display("  [ERR] fat_sec0 mismatch"); end
        if (root_clus  !== e_root) begin errs = errs + 1; $display("  [ERR] root_clus mismatch"); end

        // 列表内容（针对 --gensim 生成的镜像，见 tools/fat32_expect.py GENSIM_FILES）：
        //   [0] IMG01.BMP [1] IMG02.BMP [2] IMG01.WAV [3] IMG03.BMP [4] IMG03.WAV
        //   [5] IMG04.BMP [6] IMG05.WAV [7] IMG01.TXT [8] IMG04.TXT [9] NOTE.TXT   ← [7]~[9] 是 M9b 加的
        //   音配对（pair）    ：0<->2，3<->4；[1]/[5]/[6] 无
        //   文本配对（pair_txt）：0<->7（IMG01）、5<->8（IMG04）；[9] NOTE.TXT 没有同名 BMP ⇒ 不配对（负例）
        //   ⚠ [6] 在根目录的**第 2 个扇区**（镜像每簇 8 扇区）—— 专门盯"目录跨扇区"。
        //     2026-10-06 真卡上就栽在这：PC 脚本的循环变量被同名赋值覆盖，第 2 个扇区永远没读到。
        if (item_cnt == 11) begin
            rd_idx = 5'd0; #1;
            if (rd_name != "IMG01   ") begin errs = errs + 1; $display("  [ERR] item0 name != IMG01"); end
            if (rd_clus != 4)          begin errs = errs + 1; $display("  [ERR] item0 clus != 4"); end
            if (rd_iswav)              begin errs = errs + 1; $display("  [ERR] item0 should be BMP"); end
            if (rd_istxt)              begin errs = errs + 1; $display("  [ERR] item0 should not be TXT"); end
            if (rd_pair != 6'd2)       begin errs = errs + 1; $display("  [ERR] item0 pair != 2"); end
            // ★ [M9b] 关键判据：**同一张图既配了 WAV(2) 又配了 TXT(7)**
            //   （phase0 写 pair_ram、phase1 写 pair_txt_ram，两张表各管一套 ⇒ 必须互不干扰）
            if (rd_pair_txt != 6'd7)   begin errs = errs + 1; $display("  [ERR] item0 pair_txt != 7"); end

            rd_idx = 5'd1; #1;
            if (rd_pair != 6'h3F)      begin errs = errs + 1; $display("  [ERR] item1 (IMG02.BMP) should have no pair"); end
            if (rd_pair_txt != 6'd10)  begin errs = errs + 1; $display("  [ERR] item1 (IMG02.BMP) pair_txt != 10"); end

            rd_idx = 5'd2; #1;
            if (!rd_iswav)             begin errs = errs + 1; $display("  [ERR] item2 should be WAV"); end
            if (rd_pair != 6'd0)       begin errs = errs + 1; $display("  [ERR] item2 pair != 0"); end
            // ★ [M9b] WAV 项**不能**被当成 TXT 配对的左端（否则会自己跟自己配）
            if (rd_pair_txt != 6'h3F)  begin errs = errs + 1; $display("  [ERR] item2 (WAV) should never get a TXT pair"); end

            rd_idx = 5'd3; #1;
            if (rd_pair != 6'd4)       begin errs = errs + 1; $display("  [ERR] item3 pair != 4"); end
            if (rd_pair_txt != 6'h3F)  begin errs = errs + 1; $display("  [ERR] item3 (IMG03.BMP) should have no TXT pair"); end

            rd_idx = 5'd4; #1;
            if (rd_pair != 6'd3)       begin errs = errs + 1; $display("  [ERR] item4 pair != 3"); end

            // [5] IMG04.BMP：**没有 WAV，但有 TXT** ⇒ 证明"图不一定非得先有音配对"
            rd_idx = 5'd5; #1;
            if (rd_iswav)              begin errs = errs + 1; $display("  [ERR] item5 should be BMP"); end
            if (rd_pair != 6'h3F)      begin errs = errs + 1; $display("  [ERR] item5 should have no pair"); end
            if (rd_pair_txt != 6'd8)   begin errs = errs + 1; $display("  [ERR] item5 pair_txt != 8"); end

            // [6] IMG05.WAV 在第 2 个扇区、无配对（跨扇区用例）
            rd_idx = 5'd6; #1;
            if (!rd_iswav)             begin errs = errs + 1; $display("  [ERR] item6 should be WAV (2nd dir sector)"); end
            if (rd_clus != 28)         begin errs = errs + 1; $display("  [ERR] item6 clus != 28"); end
            if (rd_pair != 6'h3F)      begin errs = errs + 1; $display("  [ERR] item6 should have no pair"); end

            // [7] IMG01.TXT —— 反向配对必须指回 [0]
            rd_idx = 5'd7; #1;
            if (!rd_istxt)             begin errs = errs + 1; $display("  [ERR] item7 should be TXT"); end
            if (rd_iswav)              begin errs = errs + 1; $display("  [ERR] item7 should not be WAV"); end
            if (rd_clus != 32)         begin errs = errs + 1; $display("  [ERR] item7 clus != 32"); end
            if (rd_pair_txt != 6'd0)   begin errs = errs + 1; $display("  [ERR] item7 pair_txt != 0"); end
            if (rd_pair != 6'h3F)      begin errs = errs + 1; $display("  [ERR] item7 (TXT) should have no WAV pair"); end

            // [8] IMG04.TXT —— 指回 [5]
            rd_idx = 5'd8; #1;
            if (!rd_istxt)             begin errs = errs + 1; $display("  [ERR] item8 should be TXT"); end
            if (rd_clus != 36)         begin errs = errs + 1; $display("  [ERR] item8 clus != 36"); end
            if (rd_pair_txt != 6'd5)   begin errs = errs + 1; $display("  [ERR] item8 pair_txt != 5"); end

            // [10] IMG02.TXT —— **0 字节空文件**（首簇 = 0）⇒ 名字上配上了 [1]，但簇号是保留值
            rd_idx = 5'd10; #1;
            if (!rd_istxt)             begin errs = errs + 1; $display("  [ERR] item10 should be TXT"); end
            if (rd_clus != 0)          begin errs = errs + 1; $display("  [ERR] item10 clus != 0 (空文件)"); end
            if (rd_pair_txt != 6'd1)   begin errs = errs + 1; $display("  [ERR] item10 pair_txt != 1"); end

            // [9] NOTE.TXT —— 没有同名 BMP ⇒ **必须不配对**
            rd_idx = 5'd9; #1;
            if (!rd_istxt)             begin errs = errs + 1; $display("  [ERR] item9 should be TXT"); end
            if (rd_pair_txt != 6'h3F)  begin errs = errs + 1; $display("  [ERR] item9 (NOTE.TXT) must have NO pair"); end
        end
        rd_idx = 5'd0; #1;

        // ★ [M9b] "第 k 张图 → 它配对的 TXT 首簇/大小"（两级查表 + 打一拍）
        //   bmp_item_ram = [0]=0 [1]=1 [2]=3 [3]=5  ⇒  第 0/1/2/3 张图分别是 item0/1/3/5
        //   只有 IMG01(k=0) 和 IMG04(k=3) 有 TXT；另两个必须是 NONE（**不是 0**）
        txt_idx = 5'd0; @(posedge clk); #1;
        if (txt_clus !== 28'd32) begin errs = errs + 1; $display("  [ERR] img0 TXT clus != 32 (got %0d)", txt_clus); end
        if (txt_size !== 32'd16384) begin errs = errs + 1; $display("  [ERR] img0 TXT size != 16384"); end

        txt_idx = 5'd1; @(posedge clk); #1;
        if (txt_clus !== `V2_TXT_CLUS_NONE) begin errs = errs + 1; $display("  [ERR] img1 (IMG02) must have NO TXT"); end

        txt_idx = 5'd2; @(posedge clk); #1;
        if (txt_clus !== `V2_TXT_CLUS_NONE) begin errs = errs + 1; $display("  [ERR] img2 (IMG03) must have NO TXT"); end

        txt_idx = 5'd3; @(posedge clk); #1;
        if (txt_clus !== 28'd36) begin errs = errs + 1; $display("  [ERR] img3 TXT clus != 36 (got %0d)", txt_clus); end
        txt_idx = 5'd0;

        $display("");
        // ==================================================================
        // [11] —— **已删除（2026-10-15）**
        //   原来这里测的是 [M12]"给 fat32_read 一拍复位 ⇒ 计数与配对表不许累加"。
        //   那个机制**板级翻车、已从 top 撤回**（拔卡再插 ⇒ 整机死，见 top_sp2.v 里
        //   [M12 已撤回] 那段）。这条判据**只在"i_timeout = 0"的 tb 里成立**，
        //   恰好盖不到真正的坑（粘滞的 `i_timeout` + 从 F_DONE 终态被拽出来 ⇒ 立刻 F_ERR、
        //   列表被清空）⇒ 它给的"绿"是**假的**，所以删掉而不是留着。
        //   ★ 教训：判据要盖**被测对象与外界的交互**，不能只测"我改的那几个寄存器"。
        // ==================================================================

        if (errs == 0) $display("%0s : PASS", tb_name);
        else           $display("%0s : FAIL (%0d errors)", tb_name, errs);
        $display("");
        $finish;
    end

endmodule
