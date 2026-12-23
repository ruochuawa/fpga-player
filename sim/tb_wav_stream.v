// ============================================================================
//  tb_wav_stream.v —— media/wav_player.v 的**跨扇区字节流**判据（M5 ②c-fix1 加）
//
//  【为什么要有这个 tb】
//    ②c 有一个只有在**扇区边界**才现形的 bug：字节泵的退出条件写成 `sec_rp > 512`，
//    而"字节有效"判的是 `sec_rp != 0` ⇒ 状态机在 `sec_rp = 513` 那一拍才退出，
//    那一拍把已经绕回的 `sec_buf[0]` **又当成第 513 个字节**灌进 WAV 头解析器
//    ⇒ 每过 512 字节，PCM 的 L/R 配对就错位一次。
//    原来的 tb_wav_player 只查前 4 对采样（全在第一个扇区里），**碰不到这个边界**。
//
//  【判据】
//    1) 每个扇区灌进头解析器的字节数 == **512**（原来是 513）
//    2) 一个横跨两个扇区、共 200 对采样的 WAV，**逐对全对**
//       （每对的 L 值 = 它的序号 ⇒ 第一个不匹配的序号就是错位点）
//    tick 打成 50MHz ⇒ FIFO 永远吃不满，把"溢出丢样本"那条路排除掉，
//    单独把"字节数 / 对齐"逼出来。
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_stream;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;                      // 两个域合用一路时钟，仿真里足够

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

    reg tick = 1'b0;
    always @(posedge clk) tick <= ~tick;        // 50MHz 弹一对：FIFO 永远吃不满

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
    reg [15:0] lv, rv;
    task put;   input integer s; input integer o; input [7:0] b; begin
        card[s*512 + o] = b; end endtask
    task put32; input integer s; input integer o; input [31:0] v; begin
        put(s, o+0, v[7:0]); put(s, o+1, v[15:8]); put(s, o+2, v[23:16]); put(s, o+3, v[31:24]);
    end endtask

    localparam integer NPAIR    = 200;          // 200 对 = 800 字节，横跨两个扇区
    localparam integer DATA_OFF = 44;           // PCM 在扇区 100 里的起始偏移

    // ---------------- 观测点 ----------------
    // [a] 每次 P_PUMP 期间 byte_ava 的脉冲数 = 该扇区灌进解析器的字节数（正确 = 512）
    integer pump_cnt = 0, pump_bytes [0:3], pump_n = 0;
    reg     pump_q = 1'b0;
    // [b] 读侧弹出的采样对
    reg [23:0] got_l [0:1023];
    integer    got = 0;
    integer    first_bad = -1, bad_act = -1, bad_exp = -1;
    integer    offered = 0, dropped = 0;

    always @(posedge clk) begin
        pump_q <= (dut.p_st == 4'd3);
        if ((dut.p_st == 4'd3) && dut.byte_ava) pump_cnt = pump_cnt + 1;
        if (pump_q && (dut.p_st != 4'd3)) begin
            if (pump_n < 4) pump_bytes[pump_n] = pump_cnt;
            pump_n = pump_n + 1;
            pump_cnt = 0;
        end
        if ((dut.h_st == 4'd6) && (dut.pcm_byte == 2'd3) && dut.byte_ava) begin
            offered = offered + 1;
            if (dut.fifo_full) dropped = dropped + 1;
        end
        if (o_valid && got < 1024) begin
            got_l[got] = o_left;
            got = got + 1;
        end
    end

    integer errs = 0;
    initial begin
        $display("---- tb_wav_stream ----");
        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;

        // 列表：item0 = WAV（簇 2）
        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd2; tb_iswav[0]=1'b1; tb_pair[0]=6'd0; tb_size[0]=32'd852;

        // FAT（扇区 10）：簇2 -> 簇3 -> EOC
        put32(10,  8, 32'd3);
        put32(10, 12, 32'h0FFFFFFF);

        // WAV 头（扇区 100 = 簇 2）
        put32(100,  0, 32'h46464952);            // "RIFF"
        put32(100,  4, 32'd844);
        put32(100,  8, 32'h45564157);            // "WAVE"
        put32(100, 12, 32'h20746D66);            // "fmt "
        put32(100, 16, 32'd16);
        put(100, 20, 8'd1); put(100, 21, 8'd0);  // PCM
        put(100, 22, 8'd2); put(100, 23, 8'd0);  // stereo
        put32(100, 24, 32'd48000);
        put32(100, 28, 32'd192000);
        put(100, 32, 8'd4); put(100, 33, 8'd0);
        put(100, 34, 8'd16);put(100, 35, 8'd0);
        put32(100, 36, 32'h61746164);            // "data"
        put32(100, 40, NPAIR*4);                 // 800

        // PCM：第 k 对 = (0100+k, 0200+k)，字节流从扇区 100 偏移 44 起**连续**铺过去
        for (pai = 0; pai < NPAIR; pai = pai + 1) begin
            k   = DATA_OFF + 4*pai;
            sec = 100 + (k / 512);
            off = k % 512;
            lv  = 16'h0100 + pai[15:0];
            rv  = 16'h0200 + pai[15:0];
            put(sec, off+0, lv[7:0]);  put(sec, off+1, lv[15:8]);
            put(sec, off+2, rv[7:0]);  put(sec, off+3, rv[15:8]);
        end

        repeat (10) @(posedge clk);
        @(negedge clk) rst = 1'b0;
        repeat (10) @(posedge clk);
        tb_scan_done = 1'b1;

        for (i = 0; i < 200000 && got < NPAIR; i = i + 1) @(posedge clk);
        repeat (3000) @(posedge clk);            // 让最后一个扇区的字节泵也跑完，计数才是稳态

        // ---- 判据 1：每个扇区 512 字节 ----
        $display("  [1] bytes fed into the WAV parser per sector");
        for (k = 0; k < pump_n && k < 4; k = k + 1) begin
            if (pump_bytes[k] !== 512) begin
                errs = errs + 1;
                $display("        sector %0d: %0d bytes  (exp 512)  *** FAIL ***", k+1, pump_bytes[k]);
            end else begin
                $display("        sector %0d: %0d bytes  OK", k+1, pump_bytes[k]);
            end
        end

        // ---- 判据 2：跨扇区的 200 对逐对全对 ----
        $display("  [2] PCM across the sector boundary (each L = its own pair index)");
        for (k = 0; k < NPAIR && k < got && first_bad < 0; k = k + 1)
            if (got_l[k] !== {16'h0100+k[15:0], 8'd0}) begin
                first_bad = k; bad_act = got_l[k][23:8]; bad_exp = 16'h0100+k[15:0];
            end
        if (got < NPAIR) begin
            errs = errs + 1;
            $display("        only %0d/%0d pairs came out  *** FAIL ***", got, NPAIR);
        end else if (first_bad >= 0) begin
            errs = errs + 1;
            $display("        FIRST MISMATCH at pair %0d: got L=%h exp %h  *** FAIL ***",
                     first_bad, bad_act, bad_exp);
        end else begin
            $display("        all %0d pairs matched, incl. across the boundary  OK", NPAIR);
        end

        $display("  (info: offered=%0d dropped-on-full=%0d)", offered, dropped);
        $display("");
        if (errs == 0) $display("tb_wav_stream : PASS");
        else           $display("tb_wav_stream : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #20_000_000;
        $display("tb_wav_stream : FAIL (timeout) state=%0d hdr=%0d got=%0d", o_state, o_hdr, got);
        $finish;
    end

endmodule
