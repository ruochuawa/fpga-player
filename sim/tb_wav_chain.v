// ============================================================================
//  tb_wav_chain.v —— media/wav_player.v 的**FAT 簇链解码**判据（M5 ②c-fix2 加）
//
//  【为什么要有这个 tb】
//    ②c 跟 FAT 簇链时只拼了表项的**低 16 位**（表项是 32 位、簇号占低 28 位）
//    ⇒ 下一次簇号 ≥ 65536 就被截断。在 4KB 簇的卡上，文件一过数据区第 65536 簇
//    就断链；断链后算出的扇区号可能越界，而"卡拒绝一条 CMD17"会让整条 SD 通路
//    永久卡死（sd_card_cmd 的 S_READ_WAIT 等数据令牌时没有超时）⇒ 整机冻住。
//
//  【判据】把簇 2 的表项写成 4 种值，看 wav_player 跟到哪：
//    · 0x0FFFFFFF  EOC        ⇒ 必须**停**（回到头重播，簇号仍是 2）
//    · 0x00010005  簇 65541   ⇒ 必须**跟到 65541**（②c 会跟到 5 —— 截断）
//    · 0x00000000  空闲簇     ⇒ 必须**停**（跟过去会让 (cur_clus-2) 下溢成天文数字扇区号）
//    · 0x0FFFFFF7  坏簇       ⇒ 必须**停**
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_wav_chain;

    reg clk = 1'b0;
    reg rst = 1'b1;
    always #5 clk = ~clk;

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

    localparam integer SECTORS = 40;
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

    wire        o_valid;
    wire [23:0] o_left, o_right;
    wire        o_underrun;
    wire [8:0]  o_fill;
    wire [3:0]  o_state, o_hdr;
    reg         tick = 1'b0;
    always @(posedge clk) tick <= ~tick;

    wav_player #(.SD_CLK_HZ(50_000_000), .AUDIO_FS(48000), .MAX_WAV(16)) dut (
        .sd_clk(clk), .rst_sd(rst),
        .i_scan_done(tb_scan_done), .i_rd_cnt(tb_cnt), .o_rd_idx(dut_rd_idx),
        .i_rd_clus(cur_clus), .i_rd_size(cur_size), .i_rd_iswav(cur_iswav), .i_rd_pair(cur_pair),
        .i_av_link(1'b0),
        .i_sel_valid(1'b1),                    // [M5 linkage] not tested here: off = play the first wav
        .i_sel_item(6'h3F),                   //                 6'h3F = no pairing info
        .o_list_busy(dut_list_busy), .o_wav_cnt(dut_wav_cnt),
        .i_data_sec(32'd100), .i_fat_sec0(32'd10), .i_spc(8'd1),
        .o_sec_read(dut_sec_read), .o_sec_addr(dut_sec_addr),
        .i_sec_data_valid(host_dv), .i_sec_data(host_byte), .i_sec_end(host_end),
        .clk(clk), .rst(rst), .i_tick(tick), .i_play(1'b1),
        .o_valid(o_valid), .o_left(o_left), .o_right(o_right), .o_underrun(o_underrun),
        .o_fill(o_fill), .o_state_code(o_state), .o_hdr_state(o_hdr), .o_sec_fail());

    integer i, k, ci, seen, got_clus, errs = 0;
    reg [31:0] entry [0:3];
    reg [27:0] expect[0:3];

    task run_case;
        input integer cid;
        begin
            // 写簇 2 的表项（扇区 10 偏移 8，小端）
            card[10*512+8] = entry[cid][7:0];   card[10*512+9]  = entry[cid][15:8];
            card[10*512+10]= entry[cid][23:16]; card[10*512+11] = entry[cid][31:24];

            rst = 1'b1;  tb_scan_done = 1'b0;
            repeat (20) @(posedge clk);
            @(negedge clk) rst = 1'b0;
            repeat (10) @(posedge clk);
            tb_scan_done = 1'b1;

            got_clus = -1; seen = 0;
            for (i = 0; i < 4000; i = i + 1) begin
                @(posedge clk);
                if (!seen && dut.cur_clus !== 28'd2 && dut.cur_clus !== 28'd0) begin
                    got_clus = dut.cur_clus; seen = 1;
                end
            end
            if (!seen) got_clus = 28'd2;                 // 从头到尾没离开过簇 2 = 停住了

            if (got_clus !== expect[cid]) begin
                errs = errs + 1;
                $display("        entry %h -> followed to %0d  (exp %0d)  *** FAIL ***",
                         entry[cid], got_clus, expect[cid]);
            end else begin
                $display("        entry %h -> %0d  OK", entry[cid], got_clus);
            end
        end
    endtask

    initial begin
        $display("---- tb_wav_chain ----");
        $display("  [1] where does wav_player follow the FAT entry of cluster 2?");

        entry[0] = 32'h0FFFFFFF;  expect[0] = 28'd2;       // EOC      -> 停
        entry[1] = 32'h00010005;  expect[1] = 28'd65541;   // 簇 65541 -> 必须跟到（②c 会跟到 5）
        entry[2] = 32'h00000000;  expect[2] = 28'd2;       // 空闲簇   -> 停
        entry[3] = 32'h0FFFFFF7;  expect[3] = 28'd2;       // 坏簇     -> 停

        for (i = 0; i < SECTORS*512; i = i + 1) card[i] = 8'h00;
        for (k = 0; k < 32; k = k + 1) begin
            tb_clus[k]=28'd0; tb_size[k]=32'd0; tb_iswav[k]=1'b0; tb_pair[k]=6'h3F;
        end
        tb_clus[0]=28'd2; tb_iswav[0]=1'b1; tb_pair[0]=6'd0; tb_size[0]=32'd852;

        // 扇区 100（簇 2）放一个最小可解析的 WAV 头
        card[100*512+0]=8'h52; card[100*512+1]=8'h49; card[100*512+2]=8'h46; card[100*512+3]=8'h46;
        card[100*512+8]=8'h57; card[100*512+9]=8'h41; card[100*512+10]=8'h56; card[100*512+11]=8'h45;
        card[100*512+36]=8'h64; card[100*512+37]=8'h61; card[100*512+38]=8'h74; card[100*512+39]=8'h61;
        card[100*512+40]=8'hFF; card[100*512+41]=8'hFF; card[100*512+42]=8'hFF; card[100*512+43]=8'h7F;

        for (ci = 0; ci < 4; ci = ci + 1) run_case(ci);

        $display("");
        if (errs == 0) $display("tb_wav_chain : PASS");
        else           $display("tb_wav_chain : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    initial begin
        #10_000_000;
        $display("tb_wav_chain : FAIL (timeout)");
        $finish;
    end

endmodule
