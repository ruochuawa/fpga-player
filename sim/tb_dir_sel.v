// ============================================================================
//  tb_dir_sel.v —— [M11a13] **资源文件夹选择**（RES1 / RES2 / 不存在⇒回根目录）
//
//  【为什么单独一条】
//    `fat32_read` 新增了"先在根目录里找 `RES1..RES8` 子目录、找到就从它的簇链开始扫"
//    的预扫逻辑。这条路径**不能只靠 tb_fat32**（那里走的是根目录回退），
//    必须真的有一个带子目录的镜像。
//
//  镜像由 `tools/fat32_expect.py --gensim` 生成：
//    · 根目录里有 `RES1`(簇3→扇区10) / `RES2`(簇4→扇区18) 两个目录项
//    · RES1 里：R1A.BMP / R1A.WAV / R1A.TXT
//    · RES2 里：R2A.BMP / R2A.TXT
//  期望值在 `<name>_dir_expect.hex`（3 行 × 7 个数）：
//    bmp wav pair item first_clus txt txt_pair
//    sel=0 → RES1；sel=1 → RES2；sel=2 → RES3 不存在 ⇒ 回根目录
// ============================================================================
`timescale 1ns/1ps

module tb_dir_sel;

    localparam integer CLK_HALF  = 10;
    localparam integer IMG_BYTES = 32768;

    reg clk = 0;
    reg rst = 1;
    always #CLK_HALF clk = ~clk;

    reg [7:0]  img [0:IMG_BYTES-1];
    reg [15:0] dir_exp [0:27];          // 4 × 7
    // ★ [M11a33] GIF 选择期望：[0]=位图，[1..2]=sel0 found/first，[3..4]=sel1，[5..6]=sel2
    reg [31:0] gif_exp [0:6];

    reg [8*32-1:0] img_file, exp_file, gif_file, tb_name;
    initial begin
        if ($test$plusargs("MBR")) begin
            img_file = "fat32_sim_mbr.img.hex";
            exp_file = "fat32_sim_mbr_dir_expect.hex";
            gif_file = "fat32_sim_mbr_gif_expect.hex";
            tb_name  = "tb_dir_sel_mbr";
        end else begin
            img_file = "fat32_sim.img.hex";
            exp_file = "fat32_sim_dir_expect.hex";
            gif_file = "fat32_sim_gif_expect.hex";
            tb_name  = "tb_dir_sel";
        end
        $readmemh(img_file, img);
        $readmemh(exp_file, dir_exp);
        $readmemh(gif_file, gif_exp);
    end

    reg        init_done;
    reg  [7:0] sec_data;
    reg        sec_data_valid, sec_read_end;
    wire       sec_read;
    wire [31:0] sec_addr;
    reg  [2:0] dir_sel = 3'd2;
    reg  [2:0] logo_sel = 3'd0;    // ★ [M11a33] 0 → GIF1，1 → GIF2 …
    reg        logo_mode = 1'b0;   // ★ [M11a23] 1 = 扫 GIF 文件夹

    wire        scan_busy, scan_done;
    wire        logo_found;
    wire [3:0]  err_code;
    wire [15:0] bmp_cnt, wav_cnt, pair_cnt, item_cnt;
    wire [15:0] txt_cnt, txt_pair_cnt;
    wire [27:0] first_clus;
    wire [7:0]  dir_bmp;
    wire [7:0]  gif_bmp;
    wire [3:0]  dbg_state;

    fat32_read #(.MAX_ITEMS(32), .GLOBAL_BIT(20)) dut (
        .clk(clk), .rst(rst),
        .i_start(1'b1),
        .i_dir_sel(dir_sel),
        .i_logo_sel(logo_sel),
        .i_logo_is_plain(1'b0),    // [M11a33]
        .i_logo_mode(logo_mode),  // [M11a23]
        .o_logo_found(logo_found),
        .o_dir_bmp(dir_bmp),      // ★ [M11a16] 实际存在的 RESn 位图
        .o_gif_bmp(gif_bmp),      // [M11a33] 实际存在的 GIFn 位图
        .o_sec_read(sec_read), .o_sec_addr(sec_addr),
        .i_sec_data(sec_data), .i_sec_data_valid(sec_data_valid),
        .i_sec_read_end(sec_read_end), .i_init_done(init_done), .i_timeout(1'b0),
        .o_scan_busy(scan_busy), .o_scan_done(scan_done), .o_err_code(err_code),
        .o_bmp_cnt(bmp_cnt), .o_wav_cnt(wav_cnt), .o_pair_cnt(pair_cnt),
        .o_txt_cnt(txt_cnt), .o_txt_pair_cnt(txt_pair_cnt), .o_item_cnt(item_cnt),
        .o_first_clus(first_clus),
        .i_txt_idx(5'd0), .o_txt_clus(), .o_txt_size(),
        .i_rd_idx(5'd0), .o_rd_name(), .o_rd_clus(), .o_rd_size(),
        .o_rd_iswav(), .o_rd_pair(), .o_rd_istxt(), .o_rd_pair_txt(),
        .o_data_sec(), .o_fat_sec0(), .o_root_clus(), .o_dbg_state(dbg_state)
    );

    // ---- 假 SD：按请求吐 512 字节 ----
    localparam CS_IDLE = 2'd0, CS_SEND = 2'd1, CS_END = 2'd2;
    reg [1:0]  cs;
    reg [9:0]  bcnt;
    reg [31:0] lba;
    reg        req_d;
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            cs <= CS_IDLE; bcnt <= 0; lba <= 0; req_d <= 0;
            sec_data <= 0; sec_data_valid <= 0; sec_read_end <= 0;
        end else begin
            sec_data_valid <= 0;
            sec_read_end   <= 0;
            req_d <= sec_read;
            case (cs)
            CS_IDLE: if (sec_read && !req_d) begin lba <= sec_addr; bcnt <= 0; cs <= CS_SEND; end
            CS_SEND: begin
                sec_data       <= img[(lba << 9) + bcnt];
                sec_data_valid <= 1'b1;
                if (bcnt == 10'd511) cs <= CS_END;
                else                 bcnt <= bcnt + 10'd1;
            end
            CS_END: begin sec_read_end <= 1'b1; cs <= CS_IDLE; end
            endcase
        end
    end

    integer errs = 0;
    task run_sel; input [2:0] sel; input integer row; integer wd;
        begin
            @(negedge clk);
            rst = 1'b1; dir_sel = sel; logo_mode = 1'b0; init_done = 1'b0;
            repeat (10) @(posedge clk);
            @(negedge clk); rst = 1'b0;
            repeat (100) @(posedge clk);
            init_done = 1'b1;
            wd = 0;
            while (!scan_done && wd < 200000) begin @(posedge clk); wd = wd + 1; end
            repeat (10) @(posedge clk);
            if (!scan_done) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: scan timeout (state=%0d)", sel, dbg_state); end
            if (err_code !== 4'hA) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: err_code=%h (exp A)", sel, err_code); end
            if (bmp_cnt !== dir_exp[row*7+0]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: bmp=%0d exp %0d", sel, bmp_cnt, dir_exp[row*7+0]); end
            if (wav_cnt !== dir_exp[row*7+1]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: wav=%0d exp %0d", sel, wav_cnt, dir_exp[row*7+1]); end
            if (pair_cnt !== dir_exp[row*7+2]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: pair=%0d exp %0d", sel, pair_cnt, dir_exp[row*7+2]); end
            if (item_cnt !== dir_exp[row*7+3]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: item=%0d exp %0d", sel, item_cnt, dir_exp[row*7+3]); end
            if (first_clus !== dir_exp[row*7+4]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: first=%0d exp %0d", sel, first_clus, dir_exp[row*7+4]); end
            if (txt_cnt !== dir_exp[row*7+5]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: txt=%0d exp %0d", sel, txt_cnt, dir_exp[row*7+5]); end
            if (txt_pair_cnt !== dir_exp[row*7+6]) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: txtpair=%0d exp %0d", sel, txt_pair_cnt, dir_exp[row*7+6]); end
            // ★ [M11a16] 位图：本镜像固定有 RES1/RES2
            if (dir_bmp !== 8'h07) begin errs = errs + 1;
                $display("  [ERR] sel=%0d: dir bitmap=%02x exp 07 (RES1..RES3)", sel, dir_bmp); end
        end
    endtask

    // ★★ [M11a33] GIF 模式：按 logo_sel 找 GIF1/GIF2；第三个不存在应 found=0
    task run_logo; input [2:0] sel; input integer row; integer wd;
        begin
            @(negedge clk);
            rst = 1'b1; logo_mode = 1'b1; logo_sel = sel; init_done = 1'b0;
            repeat (10) @(posedge clk);
            @(negedge clk); rst = 1'b0;
            repeat (100) @(posedge clk);
            init_done = 1'b1;
            wd = 0;
            while (!scan_done && wd < 200000) begin @(posedge clk); wd = wd + 1; end
            repeat (10) @(posedge clk);
            if (!scan_done) begin errs = errs + 1;
                $display("  [ERR] GIF%0d: scan timeout (state=%0d)", sel+1, dbg_state); end
            if (gif_bmp !== gif_exp[0][7:0]) begin errs = errs + 1;
                $display("  [ERR] GIF%0d: gif bitmap=%02x exp %02x",
                         sel+1, gif_bmp, gif_exp[0][7:0]); end
            if (gif_exp[row*2+1] == 32'd1) begin
                if (logo_found !== 1'b1) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: o_logo_found=0 (folder not found)", sel+1); end
                if (bmp_cnt !== 16'd1) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: bmp=%0d (exp 1)", sel+1, bmp_cnt); end
                if (wav_cnt !== 16'd0) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: wav=%0d (exp 0)", sel+1, wav_cnt); end
                if (txt_cnt !== 16'd1) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: txt=%0d (exp 1)", sel+1, txt_cnt); end
                if (txt_pair_cnt !== 16'd1) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: txt_pair=%0d (exp 1)", sel+1, txt_pair_cnt); end
                if (item_cnt !== 16'd2) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: item=%0d (exp 2)", sel+1, item_cnt); end
                if (first_clus !== gif_exp[row*2+2][27:0]) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: first_clus=%0d (exp %0d)",
                             sel+1, first_clus, gif_exp[row*2+2][27:0]); end
            end else begin
                if (logo_found !== 1'b0) begin errs = errs + 1;
                    $display("  [ERR] GIF%0d: expected NOT found", sel+1); end
            end
        end
    endtask

    initial begin
        #1;
        if (dir_exp[0] === 16'hxxxx) begin
            $display("[ERR] %0s not loaded (run: python tools/fat32_expect.py --gensim sim)", exp_file);
            $finish;
        end
        $display("---- %0s ----", tb_name);

        run_sel(3'd0, 0);      // RES1
        $display("  sel=0 (RES1): %0d bmp / %0d wav / %0d txt", bmp_cnt, wav_cnt, txt_cnt);
        run_sel(3'd1, 1);      // RES2
        $display("  sel=1 (RES2): %0d bmp / %0d wav / %0d txt", bmp_cnt, wav_cnt, txt_cnt);
        run_sel(3'd2, 2);      // RES3（第三个文件夹）
        $display("  sel=2 (RES3): %0d bmp / %0d wav / %0d txt", bmp_cnt, wav_cnt, txt_cnt);
        run_sel(3'd3, 3);      // RES4 不存在 ⇒ 根目录
        $display("  sel=3 (missing): fell back to ROOT: %0d bmp / %0d wav / %0d txt", bmp_cnt, wav_cnt, txt_cnt);
        // ★ [M11a33] GIF 文件夹选择：GIF1 / GIF2 / GIF3(不存在)
        run_logo(3'd0, 0);
        $display("  GIF1: found=%b, %0d bmp / %0d txt (item %0d, first %0d)",
                 logo_found, bmp_cnt, txt_cnt, item_cnt, first_clus);
        run_logo(3'd1, 1);
        $display("  GIF2: found=%b, %0d bmp / %0d txt (item %0d, first %0d)",
                 logo_found, bmp_cnt, txt_cnt, item_cnt, first_clus);
        run_logo(3'd2, 2);
        $display("  GIF3: found=%b (expected 0)", logo_found);

        $display("");
        if (errs == 0) $display("tb_dir_sel : PASS");
        else           $display("tb_dir_sel : FAIL (%0d errors)", errs);
        $finish;
    end

    initial begin #50_000_000; $display("tb_dir_sel : FAIL (timeout)"); $finish; end

endmodule
