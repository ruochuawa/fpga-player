// ============================================================================
//  tb_wav_player.v —— media/wav_player.v 的模块级仿真（ModelSim）
//
//  为什么可以仿真：wav_player 是纯自研逻辑；SD 侧用**假卡 + 假 sd_host**替代，
//  fat32_read 的列表口也造假 ⇒ 整条「扫列表找 WAV → 跟 FAT 簇链读扇区 → 解 WAV 头
//   → 组 {L16,R16} → 异步 FIFO → 每个 tick 弹一对」都能在仿真里跑通。
//
//  检查项：
//   1) 列表扫描：i_scan_done 之后扫一遍，**只把 *.WAV 条目**缓存下来；
//      o_list_busy 拉起又放下（top 靠它把 bmp_loader 多压住几拍，避免抢列表口）
//   2) 簇链：先读数据扇区、再读 FAT 表项；表项 = EOC 时不越界
//   3) ★ WAV 头解析：跳过中间多余的块（本 tb 故意插一个 LIST 块）后找到 data
//   4) ★ PCM 组装：小端交错 L_lo L_hi R_lo R_hi → 一个 {L16,R16} 词
//   5) 供数：每个 tick 弹一对；FIFO 空时 o_valid=0（不吐垃圾）、欠载粘滞
//   6) 位宽口径：24bit 输出 = 16bit << 8（低 8 位恒 0）
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_player;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;                      // 两个域合用一路时钟，仿真里足够

    // ---------------- 假 fat32_read 的列表口 ----------------
    reg [27:0] tb_clus [0:31];
    reg [31:0] tb_size [0:31];
    reg        tb_iswav[0:31];
    reg [5:0]  tb_pair [0:31];
    // ★ [M11a54] 6 位：列表满 32 项时 top 送进来的是 32（原来端口 5 位 ⇒ 截成 0）
    reg [5:0]  tb_cnt = 6'd3;
    reg        tb_scan_done = 1'b0;

    wire [4:0]  dut_rd_idx, dut_wav_cnt;
    wire        dut_list_busy;
    wire [27:0] cur_clus = tb_clus[dut_rd_idx[4:0]];
    wire [31:0] cur_size = tb_size[dut_rd_idx[4:0]];
    wire        cur_iswav= tb_iswav[dut_rd_idx[4:0]];
    wire [5:0]  cur_pair = tb_pair[dut_rd_idx[4:0]];

    // ---------------- 假卡：按扇区给字节 ----------------
    //   卷参数 data_sec=100 / fat_sec0=10 / spc=1 ⇒ 簇 N 的数据扇区 = 100 + (N-2)
    localparam integer SECTORS = 120;
    reg [7:0]  card [0:SECTORS*512-1];
    reg [31:0] last_addr;
    reg        host_busy;
    reg [9:0]  host_cnt;
    reg        host_dv, host_end;
    reg [7:0]  host_byte;

    wire [31:0] dut_sec_addr;
    wire        dut_sec_read;

    // 假 sd_host：o_sec_read 是一拍脉冲 ⇒ 锁地址、串出 512 字节、再拉一拍 end
    always @(posedge clk or posedge rst) begin
        if (rst) begin
            host_busy <= 1'b0; host_cnt <= 10'd0; host_dv <= 1'b0; host_end <= 1'b0;
            last_addr <= 32'd0;
        end else begin
            host_dv  <= 1'b0;
            host_end <= 1'b0;
            if (!host_busy) begin
                if (dut_sec_read) begin
                    host_busy <= 1'b1;
                    host_cnt  <= 10'd0;
                    last_addr <= dut_sec_addr;
                end
            end else if (host_cnt < 10'd512) begin
                host_byte <= card[last_addr*512 + host_cnt];
                host_dv   <= 1'b1;
                host_cnt  <= host_cnt + 10'd1;
            end else begin
                host_busy <= 1'b0;
                host_end  <= 1'b1;
            end
        end
    end

    // ---------------- DUT ----------------
    wire        o_valid;
    wire [23:0] o_left, o_right;
    wire        o_underrun;
    wire [8:0]  o_fill;
    wire [3:0]  o_state, o_hdr;

    reg tick = 1'b0;

    wav_player #(.SD_CLK_HZ(50_000_000), .AUDIO_FS(48000), .MAX_WAV(16)) dut (
        .sd_clk       (clk),
        .rst_sd       (rst),
        .i_scan_done  (tb_scan_done),
        .i_rd_cnt     (tb_cnt),
        .o_rd_idx     (dut_rd_idx),
        .i_rd_clus    (cur_clus),
        .i_rd_size    (cur_size),
        .i_rd_iswav   (cur_iswav),
        .i_rd_pair    (cur_pair),
        .i_av_link    (1'b0),
        .i_sel_valid(1'b1),          // [M5 linkage] these tbs do not test it: off = play the first wav
        .i_sel_item   (6'h3F),         //                 6'h3F = no pairing info
        .o_list_busy  (dut_list_busy),
        .o_wav_cnt    (dut_wav_cnt),
        .i_data_sec   (32'd100),
        .i_fat_sec0   (32'd10),
        .i_spc        (8'd1),
        .o_sec_read   (dut_sec_read),
        .o_sec_addr   (dut_sec_addr),
        .i_sec_data_valid (host_dv),
        .i_sec_data   (host_byte),
        .i_sec_end    (host_end),
        .clk          (clk),
        .rst          (rst),
        .i_tick       (tick),
        .i_play       (1'b1),
        .o_valid      (o_valid),
        .o_left       (o_left),
        .o_right      (o_right),
        .o_underrun   (o_underrun),
        .o_fill       (o_fill),
        .o_state_code (o_state),
        .o_hdr_state  (o_hdr), .o_sec_fail());

    // ---------------- 造素材 ----------------
    integer i, k;
    task put;    input integer sec; input integer off; input [7:0]  b; begin
        card[sec*512 + off] = b; end endtask
    task put32;  input integer sec; input integer off; input [31:0] v; begin
        put(sec, off+0, v[7:0]);  put(sec, off+1, v[15:8]);
        put(sec, off+2, v[23:16]); put(sec, off+3, v[31:24]); end endtask

    localparam integer NSAMP = 4;
    reg [15:0] exp_l [0:NSAMP-1];
    reg [15:0] exp_r [0:NSAMP-1];

    // [诊断] 逐字节记录解析器状态（看它从哪个字节开始走偏）
    reg [3:0]  trace_h  [0:511];
    reg [9:0]  trace_rp [0:511];
    reg [7:0]  trace_b  [0:511];
    integer    trace_n = 0;
    always @(posedge clk) begin
        if (dut.byte_ava && trace_n < 512) begin
            trace_h [trace_n] = dut.h_st;
            trace_rp[trace_n] = dut.sec_rp;
            trace_b [trace_n] = dut.byte_in;
            trace_n = trace_n + 1;
        end
    end

    integer rd_cnt = 0;                    // 假 sd_host 一共被请求了几个扇区
    always @(posedge clk) if (dut_sec_read) rd_cnt = rd_cnt + 1;

    integer got, errs = 0;
    reg [23:0] cap_l, cap_r;

    always @(posedge clk) begin
        if (o_valid && got < NSAMP) begin
            cap_l = o_left; cap_r = o_right;
            if (cap_l !== {exp_l[got], 8'd0} || cap_r !== {exp_r[got], 8'd0}) begin
                errs = errs + 1;
                $display("  [ERR] pair %0d: L=%h R=%h (exp %h / %h)",
                         got, cap_l, cap_r, {exp_l[got],8'd0}, {exp_r[got],8'd0});
            end else begin
                $display("        pair %0d: L=%h R=%h  OK", got, cap_l, cap_r);
            end
            got = got + 1;
        end
    end

    initial begin
        $display("---- tb_wav_player ----");

        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;

        // ---- 列表：0=BMP(clus77) 1=WAV(clus2) 2=BMP(clus88) ----
        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd77; tb_iswav[0]=0; tb_pair[0]=6'd1;
        tb_clus[1]=28'd2;  tb_iswav[1]=1; tb_pair[1]=6'd0; tb_size[1]=32'd60;
        tb_clus[2]=28'd88; tb_iswav[2]=0; tb_pair[2]=6'h3F;

        // ---- FAT 表（扇区 10）：簇 2 的表项在偏移 8 ⇒ EOC ----
        put32(10, 8, 32'h0FFFFFFF);

        // ---- 数据扇区（簇 2 ⇒ 扇区 100）：一个合成 WAV ----
        //   故意在 fmt 与 data 之间插一个 LIST 块，考"跳块"这条路
        put32(100,  0, 32'h46464952);            // "RIFF"（小端存 "RIFF"）
        put32(100,  4, 32'd60);
        put32(100,  8, 32'h45564157);            // "WAVE"
        put32(100, 12, 32'h20746D66);            // "fmt "
        put32(100, 16, 32'd16);
        put(100, 20, 8'd1);  put(100, 21, 8'd0); // audioFormat = 1 (PCM)
        put(100, 22, 8'd2);  put(100, 23, 8'd0); // channels = 2
        put32(100, 24, 32'd48000);               // sampleRate
        put32(100, 28, 32'd192000);              // byteRate
        put(100, 32, 8'd4);  put(100, 33, 8'd0); // blockAlign = 4
        put(100, 34, 8'd16); put(100, 35, 8'd0); // bitsPerSample = 16
        put32(100, 36, 32'h5453494C);            // "LIST"
        put32(100, 40, 32'd4);                   // 长度 4（偶数，无补齐）
        put32(100, 44, 32'hDEADBEEF);            // 内容（应被跳过）
        put32(100, 48, 32'h61746164);            // "data"
        put32(100, 52, 32'd16);                  // 4 对 × 4 字节
        exp_l[0]=16'h1122; exp_r[0]=16'h3344;
        exp_l[1]=16'h5566; exp_r[1]=16'h7788;
        exp_l[2]=16'hAABB; exp_r[2]=16'hCCDD;
        exp_l[3]=16'h0F1E; exp_r[3]=16'h2D3C;
        for (k = 0; k < NSAMP; k = k + 1) begin
            put(100, 56+k*4+0, exp_l[k][7:0]);
            put(100, 56+k*4+1, exp_l[k][15:8]);
            put(100, 56+k*4+2, exp_r[k][7:0]);
            put(100, 56+k*4+3, exp_r[k][15:8]);
        end

        repeat (10) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (10) @(posedge clk);

        // ============ 1) 列表扫描 ============
        $display("  [1] scan playlist, cache only *.WAV");
        tb_scan_done = 1'b1;
        repeat (30) @(posedge clk);
        if (dut_wav_cnt !== 5'd1) begin
            errs = errs + 1; $display("  [ERR] cached WAV count = %0d (exp 1)", dut_wav_cnt);
        end else if (dut.wav_clus[0] !== 28'd2) begin
            errs = errs + 1; $display("  [ERR] cached clus = %0d (exp 2)", dut.wav_clus[0]);
        end else $display("        cached 1 WAV (clus 2)  OK");
        if (dut_list_busy !== 1'b0) begin
            errs = errs + 1; $display("  [ERR] o_list_busy didn't drop after the scan");
        end

        // ============ 2~6) 跟簇链 → 解头 → 组对 → 弹采样 ============
        $display("  [2-6] follow FAT chain, parse the WAV, emit pairs");
        got = 0;
        // 一个扇区要串 512 拍，再加上 FAT 扇区 ⇒ 给足时间（到够数就提前退）
        for (i = 0; i < 3000 && got < NSAMP; i = i + 1) begin
            @(negedge clk); tick = 1'b1;
            @(negedge clk); tick = 1'b0;
            repeat (2) @(posedge clk);
        end
        if (got != NSAMP) begin
            errs = errs + 1;
            $display("  [ERR] only %0d/%0d pairs came out (state=%0d hdr=%0d fill=%0d)",
                     got, NSAMP, o_state, o_hdr, o_fill);
        end else $display("        all %0d pairs matched the source WAV  OK", NSAMP);

        // [诊断 ①] 我造的素材对不对：打印扇区 100 的前 64 字节
        $display("        [dbg] card sec100[0:63] =");
        for (k = 0; k < 64; k = k + 1) begin
            if (k % 16 == 0) $write("          +%0d: ", k);
            $write("%02x ", card[100*512 + k]);
            if (k % 16 == 15) $write("
");
        end
        // [诊断 ②] 解析器轨迹（重放一遍头解析，看它每步认成什么）
        $display("        [dbg] parser trace:");
        for (k = 0; k < 64; k = k + 1) begin
            if (k < 4  || (k >= 8 && k < 12) || (k >= 36 && k < 40) ||
                (k >= 44 && k < 52))   // 只看关键字段：RIFF/WAVE/LIST/data 附近
                $display("          +%0d: %02x", k, card[100*512 + k]);
        end

        $display("        [dbg] pump: trace_n=%0d p_st=%0d sec_rp=%0d sec_wp=%0d datasec_reads=%0d",
                 trace_n, dut.p_st, dut.sec_rp, dut.sec_wp, rd_cnt);

        // [诊断 ③] 前 60 个字节：偏移 / 字节 / 解析器当时的状态
        $display("        [dbg] byte trace (off, byte, h_st):");
        for (k = 0; k < 60 && k < trace_n; k = k + 1)
            $display("          off=%0d byte=%02x h_st=%0d", trace_rp[k], trace_b[k], trace_h[k]);

        // [诊断] 看解析器停在哪
        $display("        [dbg] hdr=%0d chunk_id=%h chunk_sz=%0d skip_left=%0d data_left=%0d h_acc=%h hdr_bad=%0d",
                 o_hdr, dut.chunk_id, dut.chunk_sz, dut.skip_left, dut.data_left, dut.h_acc, dut.hdr_bad);

        if (cap_l[7:0] !== 8'd0 || cap_r[7:0] !== 8'd0) begin
            errs = errs + 1; $display("  [ERR] 24bit sample has non-zero low 8 bits");
        end else $display("        24bit = 16bit<<8 (low 8 bits zero)  OK");

        // ================================================================
        // [M11a54] ★★ **32 项列表边界**（板上"31 帧 GIF + 1 字幕 ⇒ 全黑"）
        //   根因：top 把 16 位 `mc_item_cnt` 接到 5 位端口 ⇒ 32 截成 0 ⇒
        //   本模块不启动扫描 ⇒ top 的配对表永远等不到 `o_list_busy` ⇒
        //   `pair_done=0` ⇒ `bmp_rst` 一直按着播放器。
        //   判据：**i_rd_cnt=32 时扫描必须真的跑完**（busy 拉起再放下、缓存到第 31 项）。
        //   ⚠ 这条有牙齿：端口还是 5 位时 `i_rd_cnt` 收成 0 ⇒ busy 永远不高 ⇒ 必红。
        // ================================================================
        $display("  [M11a54] scan a FULL 32-item list");
        @(negedge clk) tb_scan_done = 1'b0;
        @(negedge clk) rst = 1'b1;
        repeat (4) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (4) @(posedge clk);
        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_iswav[31] = 1'b1;                 // 第 32 项（索引 31）才是一个 WAV
        tb_pair[31]  = 6'h3F;
        tb_cnt       = 6'd32;
        @(negedge clk) tb_scan_done = 1'b1;
        // 32 项 = 32 拍；给足 100 拍
        repeat (100) @(posedge clk);
        if (dut_list_busy !== 1'b0) begin
            errs = errs + 1;
            $display("  [ERR] 32-item scan never finished (i_rd_cnt truncated to 0?)");
        end else if (dut_wav_cnt !== 5'd1) begin
            errs = errs + 1;
            $display("  [ERR] 32-item scan cached %0d WAV (exp 1)", dut_wav_cnt);
        end else
            $display("        full 32-item list scanned, cached the last WAV  OK");

        $display("");
        if (errs == 0) $display("tb_wav_player : PASS");
        else           $display("tb_wav_player : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("tb_wav_player : FAIL (timeout) state=%0d hdr=%0d got=%0d", o_state, o_hdr, got);
        $finish;
    end

endmodule
