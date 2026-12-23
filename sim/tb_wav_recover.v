// ============================================================================
//  tb_wav_recover.v —— [M7f] "读失败不许把播放位置丢掉" 判据（media/wav_player.v）
//
//  【为什么要有这个 tb】
//    板上实测（M7e，2026-10-11）：卡拔掉再插回来，**图能恢复、音频也回来了**，
//    但**要等很久，而且等的时间正好等于"已经听到的位置"**。
//
//    根因：`wav_player` 在**一笔读失败（空扇区）**时走的是
//        `p_st <= P_IDLE`  ⇒  P_IDLE 会 ① `fifo_aclr` 清空音频 FIFO
//                              ② `cur_clus <= wav_clus[tgt_idx]`（回**这首歌的第一个簇**）
//                              ③ 字节泵**重新解析 WAV 头**
//    ⇒ **整首歌从头重来**。而 P_SEC 的流控又让它只能按实时速率前进
//    ⇒ 插回卡之后音乐从**开头**放，你得等它放回原来的位置 —— 等待时间正好 ∝ 位置。
//    （P_FATW 跟簇链那一笔读失败时是同样的写法。）
//
//  【判据】"读失败"只该让这一笔**重试**，不该动播放位置：
//    A 正常播放时，读侧第 k 对就是源里第 k 对（沿用 tb_wav_flow 的口径）
//    B ★中途插一段"卡不在"（若干笔空读），恢复之后：
//        读侧出来的第一个 L **必须接着断供前那一个往下**，
//        **绝不许跳回一个小值**（跳回 = 从头重放了）★
//
//  ⚠ 拿掉 wav_player 里"空扇区重试"那段（回到 `p_st <= P_IDLE`），B 会 FAIL。
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_recover;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

    // ---------------- 假 fat32_read 的列表口 ----------------
    reg [27:0] tb_clus [0:31];
    reg [31:0] tb_size [0:31];
    reg        tb_iswav[0:31];
    reg [5:0]  tb_pair [0:31];
    reg [5:0]  tb_cnt = 6'd1;
    reg        tb_scan_done = 1'b0;

    wire [4:0]  dut_rd_idx, dut_wav_cnt;
    wire        dut_list_busy;
    wire [27:0] cur_clus  = tb_clus [dut_rd_idx[4:0]];
    wire [31:0] cur_size  = tb_size [dut_rd_idx[4:0]];
    wire        cur_iswav = tb_iswav[dut_rd_idx[4:0]];
    wire [5:0]  cur_pair  = tb_pair [dut_rd_idx[4:0]];

    // ---------------- 假卡（可"拔掉"）----------------
    localparam integer SECTORS = 200;
    reg [7:0]  card [0:SECTORS*512-1];
    reg        card_absent = 1'b0;          // ★ 1 = 卡不在 ⇒ 读回来是"空"（有 end、没 dv）
    reg [31:0] last_addr;
    reg        host_busy;
    reg [9:0]  host_cnt;
    reg [9:0]  host_end_at;
    reg        host_dv, host_end;
    reg [7:0]  host_byte;

    wire [31:0] dut_sec_addr;
    wire        dut_sec_read;

    localparam [9:0] DATA_LEN = 10'd512;
    localparam [9:0] EMPTY_LEN= 10'd700;    // "空读"也要花点时间（模拟真卡的超时）

    always @(posedge clk or posedge rst) begin
        if (rst) begin
            host_busy <= 1'b0; host_cnt <= 10'd0; host_dv <= 1'b0; host_end <= 1'b0;
            host_end_at <= DATA_LEN; last_addr <= 32'd0;
        end else begin
            host_dv  <= 1'b0;
            host_end <= 1'b0;
            if (!host_busy) begin
                if (dut_sec_read) begin
                    host_busy   <= 1'b1;
                    host_cnt    <= 10'd0;
                    host_end_at <= card_absent ? EMPTY_LEN : DATA_LEN;
                    last_addr   <= dut_sec_addr;
                end
            end else if (host_cnt < host_end_at) begin
                // 只在"卡在位"时吐数据；卡不在 ⇒ 一个字节都不给（正是 sd_arb 的 lost_end 语义）
                if (!card_absent && host_cnt < DATA_LEN) begin
                    host_byte <= card[last_addr*512 + host_cnt];
                    host_dv   <= 1'b1;
                end
                host_cnt <= host_cnt + 10'd1;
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

    localparam integer TICK_DIV = 1042;      // 50MHz / 1042 ≈ 48.0 kHz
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
        .o_hdr_state  (o_hdr), .o_sec_fail());
    wire [15:0] L_cur = o_left[23:8];        // L 值 = 这一对在源里的序号

    // ---------------- 造素材 ----------------
    integer i, k, sec, off, pai;
    task put;   input integer s; input integer o; input [7:0] b; begin
        card[s*512 + o] = b; end endtask
    task put32; input integer s; input integer o; input [31:0] v; begin
        put(s, o+0, v[7:0]); put(s, o+1, v[15:8]); put(s, o+2, v[23:16]); put(s, o+3, v[31:24]);
    end endtask

    localparam integer NCLUS    = 100;
    localparam integer DATA_OFF = 44;

    // ---------------- 观测 ----------------
    integer cyc = 0;
    integer got = 0;
    reg [15:0] got_l [0:8191];
    integer    got_t [0:8191];

    integer t_absent_on = 0, t_absent_off = 0;
    integer bad_k = -1;
    integer errs = 0, first_bad = -1;
    integer n_before = 0;

    always @(posedge clk) begin
        cyc = cyc + 1;
        if (o_valid && got < 8192) begin
            got_l[got] = L_cur;
            got_t[got] = cyc;
            got = got + 1;
            if (t_absent_on == 0) n_before = got;      // 断供前一共出来多少对
        end
    end

    initial begin
        $display("---- tb_wav_recover ----");
        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;

        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd2; tb_iswav[0]=1'b1; tb_pair[0]=6'd0; tb_size[0]=32'd0;

        for (k = 2; k <= 100; k = k + 1) put32(10, k*4, k+1);
        put32(10, 101*4, 32'h0FFFFFFF);

        put32(100,  0, 32'h46464952);
        put32(100,  4, 32'h7FFFFFF0);
        put32(100,  8, 32'h45564157);
        put32(100, 12, 32'h20746D66);
        put32(100, 16, 32'd16);
        put(100, 20, 8'd1); put(100, 21, 8'd0);
        put(100, 22, 8'd2); put(100, 23, 8'd0);
        put32(100, 24, 32'd48000);
        put32(100, 28, 32'd192000);
        put(100, 32, 8'd4); put(100, 33, 8'd0);
        put(100, 34, 8'd16);put(100, 35, 8'd0);
        put32(100, 36, 32'h61746164);
        put32(100, 40, 32'h7FFFFFF0);

        // PCM：第 k 对 = L 值就是 k（序号）⇒ 读侧一看 L 就知道播到哪了
        for (sec = 100; sec < 100+NCLUS; sec = sec + 1)
            for (off = ((sec==100) ? DATA_OFF : 0); off < 512; off = off + 4) begin
                pai = ((sec==100) ? 0 : (117 + (sec-101)*128))
                    + (off - ((sec==100) ? DATA_OFF : 0))/4;
                put(sec, off+0, pai[7:0]);
                put(sec, off+1, pai[15:8]);
                put(sec, off+2, 8'hEE);
                put(sec, off+3, 8'hEE);
            end

        repeat (10) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (10) @(posedge clk);
        tb_scan_done = 1'b1;

        // ---- ① 正常播放，先播到一个"有意义的位置" ----
        repeat (300_000) @(posedge clk);
        $display("  [1] played normally: %0d pairs out, L now = %0d", got, L_cur);

        // ---- ② 卡不在：连续很多笔读都是"空的" ----
        t_absent_on = cyc;
        @(negedge clk) card_absent = 1'b1;
        $display("  [2] card pulled out  (L was %0d) ...", L_cur);
        repeat (200_000) @(posedge clk);

        // ---- ③ 卡插回来 ----
        @(negedge clk) card_absent = 1'b0;
        t_absent_off = cyc;
        $display("  [3] card back ...");
        repeat (300_000) @(posedge clk);

        $display("  [4] pairs out total = %0d  (outage began after %0d pairs)", got, n_before);

        // ---- 判据 A：整体必须严格递增（第 k 对 == k，中间只许有时间上的停顿）----
        for (k = 1; k < got && first_bad < 0; k = k + 1)
            if (got_l[k] !== k[15:0]) first_bad = k;
        if (first_bad >= 0) begin
            errs = errs + 1;
            $display("  [ERR] pair %0d has L=%0d (exp %0d) -- sequence broken",
                     first_bad, got_l[first_bad], first_bad);
        end else begin
            $display("        all %0d pairs are consecutive 0,1,2,...  OK", got);
        end

        // ---- 判据 B：★ 断供恢复后，读侧不许"跳回头" ★ ----
        for (k = 1; k < got && bad_k < 0; k = k + 1)
            if (got_l[k] <= got_l[k-1]) bad_k = k;
        if (n_before < 20) begin
            errs = errs + 1;
            $display("  [ERR] only %0d pairs came out before the outage -- test is vacuous", n_before);
        end else if (got_l[n_before-1] < 20) begin
            errs = errs + 1;
            $display("  [ERR] player never got to a meaningful position before the outage");
        end else if (bad_k < 0) begin
            $display("        position kept: L went %0d -> ... -> %0d, never went backwards  OK",
                     got_l[0], got_l[got-1]);
        end else begin
            errs = errs + 1;
            $display("  [ERR] *** playback position was LOST at pair %0d: L jumped %0d -> %0d ***",
                     bad_k, got_l[bad_k-1], got_l[bad_k]);
            $display("  [ERR]     (= the whole WAV restarted from its first cluster)");
        end

        $display("");
        if (errs == 0) $display("tb_wav_recover : PASS");
        else           $display("tb_wav_recover : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("tb_wav_recover : FAIL (timeout)");
        $finish;
    end

endmodule
