// ============================================================================
//  tb_wav_fmt.v —— [M7j] "WAV 头格式必须真校验" 判据（media/wav_player.v）
//
//  【为什么要有这个 tb】
//    板上实测（2026-10-11，用户报）：**切到某一首之后直接 2 倍速**。
//    根因：`H_FMT` 那个状态**只检查了 fmt 里第 1/3/15 个字节是不是 0**
//    （= 只验"格式/声道/位深的高字节为 0"，**采样率看都没看**），
//    而且算出来的 `hdr_bad` **没有任何地方读它** ⇒ 等于完全不校验。
//    而播放端是按 **48kHz / 每拍 4 字节一对 L/R** 写死的：
//      · 24000Hz  ⇒ 正好 **2 倍速**
//      · 单声道   ⇒ 4 字节 = 2 个采样 ⇒ 也是 **2 倍速**
//      · 8bit     ⇒ 4 字节 = 4 个采样 ⇒ 同样 **2 倍速**
//
//  【判据】
//    A 48kHz / 立体声 / 16bit  ⇒ **正常放**（有采样出来、格式位=0）
//    B 24000Hz                 ⇒ 格式位置 1、**一个采样都不放**
//    C 单声道                   ⇒ 同上
//    D 8bit                    ⇒ 同上
//    E 48kHz/立体声/16bit，但 **fmt 块是 18 字节（带 cbSize）** ⇒ 仍然正常放
//      （多出来的 2 字节必须跳过，否则解析器从此整体错位）
//    F * [M7l] 44100Hz 立体声 16bit => **必须能放**（不再拒）*
//      板级实测（2026-10-11）：用户那 7 首素材**全是 44100** => 原来 `!= 48000` 一首都没放过
//      => 表现成"音频全哑"。44100 播出来快 1.088 倍（音高高约 1.5 个半音），能听不刺耳；
//      而 32000/24000 是 1.5x/2x，那才是不能听 => 只放行 44.1k 这一个。
//
//  ⚠ 拿掉 `H_FMT` 里的真校验（回到"只验三个高字节"），B/C/D 会 FAIL。
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_fmt;

    reg clk = 1'b0, rst = 1'b1;
    always #10 clk = ~clk;                       // 50MHz

    // ---------------- 假 fat32_read 的列表口 ----------------
    reg [31:0] tb_size [0:31];
    reg        tb_iswav[0:31];
    reg [5:0]  tb_pair [0:31];
    reg [5:0]  tb_cnt = 6'd1;
    reg        tb_scan_done = 1'b0;

    wire [4:0]  dut_rd_idx, dut_wav_cnt;
    wire        dut_list_busy;
    wire [27:0] cur_clus  = 28'd2;
    wire [31:0] cur_size  = tb_size [dut_rd_idx[4:0]];
    wire        cur_iswav = tb_iswav[dut_rd_idx[4:0]];
    wire [5:0]  cur_pair  = tb_pair[dut_rd_idx[4:0]];

    // ---------------- 假卡 ----------------
    localparam integer SECTORS = 128;   // ⚠ 数据放在扇区 100 起 ⇒ 数组必须盖得住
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
    wire        o_valid, o_underrun, o_hdr_bad;
    wire [23:0] o_left, o_right;
    wire [8:0]  o_fill;
    wire [3:0]  o_state, o_hdr;

    localparam integer TICK_DIV = 1042;          // 50MHz / 1042 ≈ 48.0 kHz
    reg [15:0] tick_div = 16'd0;
    reg        tick = 1'b0;
    always @(posedge clk) begin
        if (tick_div == TICK_DIV-1) begin tick_div <= 16'd0;  tick <= 1'b1; end
        else                        begin tick_div <= tick_div + 16'd1; tick <= 1'b0; end
    end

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
        .i_sel_valid(1'b1),
        .i_sel_item   (6'h3F),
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
        .o_hdr_state  (o_hdr),
        .o_sec_fail   (),
        .o_hdr_bad    (o_hdr_bad)
    );

    // ---------------- 造素材 ----------------
    integer i, k, sec, off, bi;
    task put;    input integer s; input integer o; input [7:0] b; begin
        card[s*512 + o] = b; end endtask
    task put32;  input integer s; input integer o; input [31:0] v; begin
        put(s,o+0,v[7:0]); put(s,o+1,v[15:8]); put(s,o+2,v[23:16]); put(s,o+3,v[31:24]);
    end endtask
    task put16;  input integer s; input integer o; input [15:0] v; begin
        put(s,o+0,v[7:0]); put(s,o+1,v[15:8]);
    end endtask

    // 造一首 WAV（放在扇区 100 起）。extra = fmt 块多出来的字节数（0 = 标准 16 字节）
    localparam integer NSEC = 4;                 // 4 个簇 = 4 个扇区
    localparam integer NF   = 300;               // 300 对采样
    task build_wav;
        input [15:0] a_fmt, a_ch, a_bits;
        input [31:0] a_rate;
        input integer extra;
        integer hs, total, pcm;
        begin
            for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;
            pcm  = a_ch * (a_bits/8) * NF;       // PCM 字节数
            hs   = 12 + 8 + (16+extra) + 8;      // RIFF+WAVE + (fmt id/sz) + fmt + (data id/sz)
            total = hs + pcm;
            // RIFF
            put(100,  0, 8'h52); put(100,1,8'h49); put(100,2,8'h46); put(100,3,8'h46);   // "RIFF"
            put32(100, 4, total-8);
            put(100,  8, 8'h57); put(100, 9,8'h41); put(100,10,8'h56); put(100,11,8'h45); // "WAVE"
            // fmt
            put(100, 12, 8'h66); put(100,13,8'h6D); put(100,14,8'h74); put(100,15,8'h20); // "fmt "
            put32(100,16, 16+extra);
            put16(100,20, a_fmt);
            put16(100,22, a_ch);
            put32(100,24, a_rate);
            put32(100,28, a_rate * a_ch * (a_bits/8));       // byteRate
            put16(100,32, a_ch * (a_bits/8));                // blockAlign
            put16(100,34, a_bits);
            for (i = 0; i < extra; i = i + 1) put(100, 36+i, 8'hAA);   // cbSize 之类的填充
            // data
            put(100, 36+extra, 8'h64); put(100,37+extra,8'h61);
            put(100, 38+extra, 8'h74); put(100,39+extra,8'h61);        // "data"
            put32(100, 40+extra, pcm);
            // PCM：第 k 对的 L 值就是 k
            for (i = 0; i < pcm; i = i + 1) begin
                bi = i / 4;                       // 第几对采样（L 值 = 序号）
                put(100 + (44+extra+i)/512, (44+extra+i)%512, bi[7:0]);
            end
            // FAT：簇 2→3→4→5→EOC
            for (k = 2; k <= 4; k = k + 1) put32(10, k*4, k+1);
            put32(10, 5*4, 32'h0FFFFFFF);
            tb_size[0]  = total;
            tb_iswav[0] = 1'b1;
            tb_pair[0]  = 6'h3F;
        end
    endtask

    // ---------------- 观测 ----------------
    integer errs = 0;
    integer valid_cnt = 0;
    integer req_cnt = 0;
    integer hdrbad_cnt = 0;
    always @(posedge clk) begin
        if (o_valid)   valid_cnt   = valid_cnt + 1;
        if (dut_sec_read) req_cnt = req_cnt + 1;
        if (o_hdr_bad) hdrbad_cnt  = hdrbad_cnt + 1;
    end

    task run_case;
        input [15:0] a_fmt, a_ch, a_bits;
        input [31:0] a_rate;
        input integer extra;
        input integer exp_play;                  // 1 = 应该能放；0 = 应该不放
        input [127:0] tag;
        integer t;
        begin
            // 复位 → 重建素材 → 跑一段
            rst = 1'b1; repeat (30) @(posedge clk);
            build_wav(a_fmt, a_ch, a_bits, a_rate, extra);
            valid_cnt = 0; hdrbad_cnt = 0; req_cnt = 0;
            @(negedge clk) rst = 1'b0;
            repeat (10) @(posedge clk);
            tb_scan_done = 1'b1;
            repeat (60_000) @(posedge clk);      // 600us：足够把 FIFO 填满并出采样
            $display("  %-26s fmt=%0d ch=%0d rate=%0d bits=%0d extrab=%0d -> valid=%0d hdr_bad=%0d",
                     tag, a_fmt, a_ch, a_rate, a_bits, extra, valid_cnt, o_hdr_bad);
            $display("        [probe] p_st=%0d h_st=%0d sc_st=%0d wav_cnt=%0d sec_req=%0d fifo_full=%b sec_wp=%0d",
                     dut.p_st, dut.h_st, dut.sc_st, dut_wav_cnt, req_cnt, dut.fifo_full, dut.sec_wp);
            if (exp_play) begin
                if (o_hdr_bad !== 1'b0) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: a GOOD wav was flagged as bad format", tag);
                end else if (valid_cnt < 50) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: only %0d samples came out (expect a stream)", tag, valid_cnt);
                end else $display("        %0s: plays normally  OK", tag);
            end else begin
                if (o_hdr_bad !== 1'b1) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: bad format NOT detected (o_hdr_bad=0)", tag);
                end else if (valid_cnt != 0) begin
                    errs = errs + 1;
                    $display("  [ERR] %0s: bad wav still emitted %0d samples", tag, valid_cnt);
                end else $display("        %0s: rejected, ZERO samples out  OK", tag);
            end
        end
    endtask

    initial begin
        $display("---- tb_wav_fmt ----");
        for (k = 0; k < 32; k = k + 1) begin
            tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end

        run_case(16'd1, 16'd2, 16'd16, 32'd48000, 0, 1, "A 48k/16bit/stereo");
        run_case(16'd1, 16'd2, 16'd16, 32'd24000, 0, 0, "B 24000Hz");
        run_case(16'd1, 16'd1, 16'd16, 32'd48000, 0, 0, "C mono");
        run_case(16'd1, 16'd2, 16'd8,  32'd48000, 0, 0, "D 8bit");
        run_case(16'd1, 16'd2, 16'd16, 32'd48000, 2, 1, "E 48k + 18B fmt");
        run_case(16'd1, 16'd2, 16'd16, 32'd44100, 0, 1, "F 44100Hz stereo 16bit");

        $display("");
        if (errs == 0) $display("tb_wav_fmt : PASS");
        else           $display("tb_wav_fmt : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("tb_wav_fmt : FAIL (timeout)");
        $finish;
    end

endmodule
