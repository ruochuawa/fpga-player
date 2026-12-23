// ============================================================================
//  tb_wav_link.v —— media/wav_player.v 的**音视频联动（切曲）**判据（M5 加）
//
//  【它验什么】
//    卡上放两首可分辨的 WAV（A 全 0x0A0A、B 全 0x0B0B），给播放器一个"该播哪一首"的
//    列表项号（i_sel_item，口径同 fat32_read 的 o_rd_pair），然后**中途改这个号**，
//    看输出有没有真的换到那一首、换得多快、换完之后是不是一直是新的那一首。
//
//  【判据】
//    1) sel 指向 A ⇒ 输出每一对都是 0x0A0A；指向 B ⇒ 每一对都是 0x0B0B
//    2) 切过去的延迟要有界（真 48kHz 节拍下，期望 ~10ms 量级：旧曲 FIFO 余量放完）
//    3) 换完之后不得再出现旧曲的值（不能"半首旧半首新"持续下去）
//    4) ★ i_sel_item = 6'h3F（没配对信息）⇒ **保持当前这首，不许跳** ★
//       [M7k] 原来这条判的是「退回列表第一首（= A）」，跟着代码一起错了。
//         板级实测（2026-10-11）：删掉某张图的音频后切到它，音乐会**猛地跳回第一首**
//         （而且"第一首"是按 **FAT 目录顺序**算的，不是按文件名 ⇒ 听起来像"别的图的音频"）。
//         《烧录与验证说明》里三处写的是"没有配对 WAV 的图 ⇒ 保持当前这首" ⇒ 以那份为准。
//       ⚠ 把 `tgt_idx = cur_idx` 改回 `5'd0`，本条会 FAIL。
//    5) 全程不因 FIFO 满丢样本
//    6) ★ [M7n] i_sel_valid = 0 时**不许起播**（静音）★
//       —— 上电时 top 那张"图→配对 WAV"表还是空的，本模块要是照常起播就会
//          "先放错一首、过一会再跳回正确的"（板级实测 2026-10-12）。
//       ⚠ 把 P_IDLE 里 `&& i_sel_valid` 拿掉，本条会 FAIL。
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_link;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    // ---------------- 假 fat32_read 的列表口 ----------------
    reg [27:0] tb_clus [0:31];
    reg [31:0] tb_size [0:31];
    reg        tb_iswav[0:31];
    reg [5:0]  tb_pair [0:31];
    reg [5:0]  tb_cnt = 6'd3;
    reg        tb_scan_done = 1'b0;
    reg [5:0]  tb_sel = 6'd1;                  // 联动：该播哪一首（A 的列表项号）
    reg        tb_sel_valid = 1'b0;           // [M7n] "该播哪一首"有意义了吗

    wire [4:0]  dut_rd_idx, dut_wav_cnt;
    wire        dut_list_busy;
    wire [27:0] cur_clus  = tb_clus [dut_rd_idx[4:0]];
    wire [31:0] cur_size  = tb_size [dut_rd_idx[4:0]];
    wire        cur_iswav = tb_iswav[dut_rd_idx[4:0]];
    wire [5:0]  cur_pair  = tb_pair [dut_rd_idx[4:0]];

    // ---------------- 假卡 ----------------
    localparam integer SECTORS = 400;
    reg [7:0]  card [0:SECTORS*512-1];
    reg [31:0] last_addr;
    reg        host_busy;
    reg [9:0]  host_cnt;
    reg        host_dv, host_end;
    reg [7:0]  host_byte;
    wire [31:0] dut_sec_addr;
    wire        dut_sec_read;

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            host_busy <= 1'b0; host_cnt <= 10'd0; host_dv <= 1'b0; host_end <= 1'b0;
            last_addr <= 32'd0;
        end else begin
            host_dv  <= 1'b0;
            host_end <= 1'b0;
            if (!host_busy) begin
                if (dut_sec_read) begin
                    host_busy <= 1'b1; host_cnt <= 10'd0; last_addr <= dut_sec_addr;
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

    localparam integer TICK_DIV = 1042;        // 真 48kHz
    reg [15:0] tick_div = 16'd0;
    reg        tick = 1'b0;
    always @(posedge clk) begin
        if (tick_div == TICK_DIV-1) begin tick_div <= 16'd0; tick <= 1'b1; end
        else                        begin tick_div <= tick_div + 16'd1; tick <= 1'b0; end
    end

    wav_player #(.SD_CLK_HZ(50_000_000), .AUDIO_FS(48000), .MAX_WAV(16)) dut (
        .sd_clk(clk), .rst_sd(rst),
        .i_scan_done(tb_scan_done), .i_rd_cnt(tb_cnt), .o_rd_idx(dut_rd_idx),
        .i_rd_clus(cur_clus), .i_rd_size(cur_size), .i_rd_iswav(cur_iswav), .i_rd_pair(cur_pair),
        .i_av_link(1'b1),
        .i_sel_valid(tb_sel_valid), .i_sel_item(tb_sel),
        .o_list_busy(dut_list_busy), .o_wav_cnt(dut_wav_cnt),
        .i_data_sec(32'd100), .i_fat_sec0(32'd10), .i_spc(8'd1),
        .o_sec_read(dut_sec_read), .o_sec_addr(dut_sec_addr),
        .i_sec_data_valid(host_dv), .i_sec_data(host_byte), .i_sec_end(host_end),
        .clk(clk), .rst(rst), .i_tick(tick), .i_play(1'b1),
        .o_valid(o_valid), .o_left(o_left), .o_right(o_right), .o_underrun(o_underrun),
        .o_fill(o_fill), .o_state_code(o_state), .o_hdr_state(o_hdr), .o_sec_fail());

    // ---------------- 造素材 ----------------
    integer i, k, sec, off;
    task put;   input integer s; input integer o; input [7:0] b; begin
        card[s*512 + o] = b; end endtask
    task put32; input integer s; input integer o; input [31:0] v; begin
        put(s, o+0, v[7:0]); put(s, o+1, v[15:8]); put(s, o+2, v[23:16]); put(s, o+3, v[31:24]);
    end endtask

    task wav_header;                           // 扇区 s 的偏移 0 处放一个标准 WAV 头
        input integer s;
        begin
            put32(s,  0, 32'h46464952);        // RIFF
            put32(s,  4, 32'h7FFFFFF0);
            put32(s,  8, 32'h45564157);        // WAVE
            put32(s, 12, 32'h20746D66);        // "fmt "
            put32(s, 16, 32'd16);
            put(s, 20, 8'd1);  put(s, 21, 8'd0);   // PCM
            put(s, 22, 8'd2);  put(s, 23, 8'd0);   // stereo
            put32(s, 24, 32'd48000);
            put32(s, 28, 32'd192000);
            put(s, 32, 8'd4);  put(s, 33, 8'd0);
            put(s, 34, 8'd16); put(s, 35, 8'd0);
            put32(s, 36, 32'h61746164);        // "data"
            put32(s, 40, 32'h7FFFFFF0);
        end
    endtask

    integer offered = 0, dropped = 0;
    always @(posedge clk) begin
        if ((dut.h_st == 4'd6) && (dut.pcm_byte == 2'd3) && dut.byte_ava) begin
            offered = offered + 1;
            if (dut.fifo_full) dropped = dropped + 1;
        end
    end

    integer errs = 0;
    integer i2, lat, nbad, nchk, found, wait_trig_ok;

    task run_phase;                            // sel = ?，输出应当全是 want
        input [5:0]     sel;
        input [15:0]    want;
        input integer   max_lat_us;
        input integer   check_us;
        begin
            tb_sel = sel;
            found = 0; lat = 0;
            for (i2 = 0; i2 < max_lat_us*50 && !found; i2 = i2 + 1) begin
                @(posedge clk);
                if (o_valid && (o_left[23:8] === want)) begin found = 1; lat = i2; end
            end
            if (!found) begin
                errs = errs + 1;
                $display("        sel=%0d -> new track NEVER reached the output within %0d us  *** FAIL ***",
                         sel, max_lat_us);
            end else begin
                $display("        sel=%0d -> the new track reached the output after %0d us",
                         sel, lat*20/1000);
            end

            for (i2 = 0; i2 < 5000; i2 = i2 + 1) @(posedge clk);   // 100us 让它稳定
            nbad = 0; nchk = 0;
            for (i2 = 0; i2 < check_us*50; i2 = i2 + 1) begin
                @(posedge clk);
                if (o_valid) begin
                    nchk = nchk + 1;
                    if (o_left[23:8] !== want) nbad = nbad + 1;
                end
            end
            if (nbad != 0 || nchk < 100) begin
                errs = errs + 1;
                $display("        sel=%0d -> %0d of %0d pairs are NOT %h after settling  *** FAIL ***",
                         sel, nbad, nchk, want);
            end else begin
                $display("        sel=%0d -> %0d pairs, all %h  OK", sel, nchk, want);
            end
        end
    endtask

    initial begin
        $display("---- tb_wav_link ----");
        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;

        // 列表：项0 = BMP，项1 = WAV A（簇 2），项2 = WAV B（簇 42）
        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd9;  tb_iswav[0]=1'b0; tb_pair[0]=6'd1;    // BMP 项 → 配对 WAV 在项 1
        tb_clus[1]=28'd2;  tb_iswav[1]=1'b1; tb_pair[1]=6'd0;
        tb_clus[2]=28'd42; tb_iswav[2]=1'b1; tb_pair[2]=6'd0;

        // FAT：A = 簇 2..41（扇区 100..139），B = 簇 42..81（扇区 140..179）
        for (k = 2;  k <= 40; k = k + 1) put32(10, k*4, k+1);
        put32(10, 41*4, 32'h0FFFFFFF);
        for (k = 42; k <= 80; k = k + 1) put32(10, k*4, k+1);
        put32(10, 81*4, 32'h0FFFFFFF);

        // A：0x0A0A；B：0x0B0B。扇区 100/140 有 44 字节头，其余整扇区都是 PCM
        wav_header(100);
        wav_header(140);
        for (sec = 100; sec <= 139; sec = sec + 1)
            for (off = ((sec==100) ? 44 : 0); off < 512; off = off + 4) begin
                put(sec, off+0, 8'h0A); put(sec, off+1, 8'h0A);
                put(sec, off+2, 8'h0A); put(sec, off+3, 8'h0A);
            end
        for (sec = 140; sec <= 179; sec = sec + 1)
            for (off = ((sec==140) ? 44 : 0); off < 512; off = off + 4) begin
                put(sec, off+0, 8'h0B); put(sec, off+1, 8'h0B);
                put(sec, off+2, 8'h0B); put(sec, off+3, 8'h0B);
            end

        repeat (10) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (10) @(posedge clk);
        tb_scan_done = 1'b1;

        $display("  [0] i_sel_valid = 0 -> must NOT start playing (silent)");
        tb_sel = 6'd1; tb_sel_valid = 1'b0;
        nchk = 0;
        for (i2 = 0; i2 < 20000; i2 = i2 + 1) begin @(posedge clk); if (o_valid) nchk = nchk + 1; end
        if (nchk != 0) begin
            errs = errs + 1;
            $display("        *** FAIL *** %0d pairs came out while i_sel_valid = 0", nchk);
        end else begin
            $display("        silent while i_sel_valid = 0  OK");
        end
        tb_sel_valid = 1'b1;                      // 表有效了 ⇒ 这才允许起播
        wait_trig_ok = 0;
        for (i2 = 0; i2 < 20000 && !wait_trig_ok; i2 = i2 + 1) begin
            @(posedge clk);
            if (o_valid) wait_trig_ok = 1;
        end
        if (!wait_trig_ok) begin
            errs = errs + 1;
            $display("        *** FAIL *** still silent after i_sel_valid went 1");
        end else begin
            $display("        starts playing once i_sel_valid = 1  OK");
        end

        $display("  [1-3] follow the displayed image's paired WAV; switching mid-play");
        run_phase(6'd1, 16'h0A0A, 20000, 5000);   // A（起播就是它）
        run_phase(6'd2, 16'h0B0B, 20000, 5000);   // 切到 B
        run_phase(6'd1, 16'h0A0A, 20000, 5000);   // 切回 A

        $display("  [4] i_sel_item = 6'h3F (no pairing info) -> KEEP the current track (must NOT jump)");
        run_phase(6'd2,       16'h0B0B, 20000, 5000);  // 先到 B
        // ⚠⚠ 这一条**不能**用 run_phase：它第一步是"等 want 出现在输出上"，
        //    而这里 want = **当前正在播的那首** ⇒ 恒真 ⇒ 检查窗正好落在
        //    "旧曲还在 FIFO 里排空（≈10.7ms）"的那段时间里 ⇒ **跳没跳都看不出来**
        //    （实测踩过：加了探针才发现 cur_idx 早就变成 0 了，而检查窗只看到 B）。
        // ⇒ 必须**等够长**（30ms：覆盖 FIFO 排空 + 切换 + 新轨真出来），
        //   再看整段时间里有没有出现过 0x0A0A。
        tb_sel = 6'h3F;
        nbad = 0; nchk = 0;
        for (i2 = 0; i2 < 1_500_000; i2 = i2 + 1) begin
            @(posedge clk);
            if (o_valid) begin
                nchk = nchk + 1;
                if (o_left[23:8] !== 16'h0B0B) nbad = nbad + 1;
            end
        end
        if (nbad != 0) begin
            errs = errs + 1;
            $display("        *** FAIL *** %0d of %0d pairs were NOT 0b0b -> the track JUMPED away",
                     nbad, nchk);
        end else if (nchk < 1000) begin
            errs = errs + 1;
            $display("        *** FAIL *** only %0d pairs seen in 30 ms (test is vacuous)", nchk);
        end else begin
            $display("        sel=63 -> %0d pairs over 30 ms, all 0b0b (never jumped)  OK", nchk);
        end

        $display("  [5] no sample was dropped on FIFO-full: offered=%0d dropped=%0d",
                 offered, dropped);
        if (dropped != 0) begin errs = errs + 1; $display("        *** FAIL ***"); end

        $display("");
        if (errs == 0) $display("tb_wav_link : PASS");
        else           $display("tb_wav_link : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #120_000_000;
        $display("tb_wav_link : FAIL (timeout) state=%0d sel=%0d", o_state, tb_sel);
        $finish;
    end

endmodule
