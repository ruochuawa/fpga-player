// ============================================================================
//  tb_wav_flow.v —— media/wav_player.v 的**真实播放速率下的流控**判据（M5 ②c-fix1 加）
//
//  【为什么要有这个 tb】
//    ②c 的播放状态机**没有任何流控**：它按 SD 总线能给的极限一路读 WAV，
//    而写 FIFO 只按 48kHz 被取走 ⇒ FIFO 512 对一满，`fifo_we <= ~fifo_full`
//    就开始**静默丢采样**（凑好的那一对被扔掉、`data_left` 照减 = 数据被跳过），
//    同时它还在把 SD 总线占满（图像那条路被拖着走）。
//    原来的 tb_wav_player 把 `tick` 打成 ~50MHz（真值是 48kHz，差 1000 倍），
//    FIFO 永远吃不满，**这个 bug 完全藏住了**。
//
//  【判据】真 48kHz 节拍（50MHz/1042）跑 600us：
//    1) **因 FIFO 满而丢掉的采样对数 == 0**
//    2) 写进去的对数 == 凑满的对数
//    3) 读侧第 k 对正好是源里的**第 k 对**（连续、不跳、不重）
//    修前实测：凑满 165556 / 写进 2429 / **丢 163127（98.5%）**；
//    修后实测：凑满 2293 / 写进 2293 / **丢 0**、且第 k 对 == 第 k 对。
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_flow;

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

    // ---------------- 假卡 ----------------
    localparam integer SECTORS = 200;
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

    // ★ 真速率：50MHz / 1042 ≈ 48.0 kHz
    localparam integer TICK_DIV = 1042;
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
    integer i, k, sec, off, pai;
    task put;   input integer s; input integer o; input [7:0] b; begin
        card[s*512 + o] = b; end endtask
    task put32; input integer s; input integer o; input [31:0] v; begin
        put(s, o+0, v[7:0]); put(s, o+1, v[15:8]); put(s, o+2, v[23:16]); put(s, o+3, v[31:24]);
    end endtask

    localparam integer NCLUS    = 100;          // 簇 2..101 -> 扇区 100..199
    localparam integer DATA_OFF = 44;           // 只有扇区 100 有 44 字节的头

    integer offered = 0, written = 0, dropped = 0, rq = 0;
    reg [23:0] got_l [0:255];
    integer    got = 0;
    integer    first_bad = -1;

    always @(posedge clk) begin
        if ((dut.h_st == 4'd6) && (dut.pcm_byte == 2'd3) && dut.byte_ava) begin
            offered = offered + 1;
            if (dut.fifo_full) dropped = dropped + 1;
        end
        if (dut.fifo_we)  written = written + 1;
        if (dut_sec_read) rq = rq + 1;
        if (o_valid && got < 256) begin got_l[got] = o_left; got = got + 1; end
    end

    integer errs = 0;
    initial begin
        $display("---- tb_wav_flow ----");
        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;

        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd2; tb_iswav[0]=1'b1; tb_pair[0]=6'd0; tb_size[0]=32'd0;

        // FAT：簇 2->3->...->101->EOC
        for (k = 2; k <= 100; k = k + 1) put32(10, k*4, k+1);
        put32(10, 101*4, 32'h0FFFFFFF);

        // WAV 头（扇区 100 = 簇 2），data 长度给到"永远播不完"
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

        // PCM：第 k 对 = L 值就是 k（序号）⇒ 读侧一看 L 就知道有没有被抽稀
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

        // 600us：FIFO 填满只要 ~5k 拍 ⇒ 足够看清填满之后的稳态
        repeat (60_000) @(posedge clk);

        $display("  real playback rate (48.0 kHz tick), 600 us simulated");
        $display("  offered=%0d  written=%0d  dropped-on-full=%0d  (fifo depth 512)",
                 offered, written, dropped);
        $display("  sd sector requests = %0d   fill at end = %0d", rq, o_fill);

        // ---- 判据 1/2：不丢样本 ----
        if (dropped != 0 || written != offered) begin
            errs = errs + 1;
            $display("        *** FAIL *** %0d pairs offered but %0d dropped on full", offered, dropped);
        end else begin
            $display("        no pair was dropped on FIFO-full  OK");
        end

        // ---- 判据 3：读侧第 k 对 == 源里第 k 对 ----
        if (got < 20) begin
            errs = errs + 1;
            $display("        only %0d pairs came out  *** FAIL ***", got);
        end else begin
            for (k = 0; k < got && first_bad < 0; k = k + 1)
                if (got_l[k][23:8] !== k[15:0]) first_bad = k;
            if (first_bad >= 0) begin
                errs = errs + 1;
                $display("        read pair %0d has L=%0d (exp %0d)  *** FAIL ***",
                         first_bad, got_l[first_bad][23:8], first_bad);
            end else begin
                $display("        first %0d pairs are consecutive 0,1,2,...  OK", got);
            end
            $write("        L = ");
            for (k = 0; k < 8 && k < got; k = k + 1) $write("%0d ", got_l[k][23:8]);
            $write("...\n");
        end

        $display("");
        if (errs == 0) $display("tb_wav_flow : PASS");
        else           $display("tb_wav_flow : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("tb_wav_flow : FAIL (timeout)");
        $finish;
    end

endmodule
