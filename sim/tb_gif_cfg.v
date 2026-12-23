// ============================================================================
//  tb_gif_cfg.v —— [M11a41] 动图配置表：默认 / 捕获 / 切换 / flash 恢复
// ----------------------------------------------------------------------------
`timescale 1ns/1ps
module tb_gif_cfg;
    reg clk = 0, rst_all = 1, rst_n = 0;
    always #10 clk = ~clk;                 // 50MHz

    reg [2:0] sel = 0;
    reg logo = 1;
    reg signed [2:0] br = 0;
    reg [2:0] ct = 1, vol = 3;
    reg dir = 0, sub = 1, ts = 1, wave = 1;
    reg edit = 0;
    reg sstrb = 0;   // 保存快照

    reg rvld = 0;
    reg [7:0] ridx = 0, rbyte = 0;

    wire [127:0] tbl;
    wire [2:0]   last_sel, rest_sel, o_ct, o_vol;
    wire signed [2:0] o_br;
    wire o_dir, o_sub, o_ts, o_wave, o_valid;
    wire commit;

    gif_cfg dut (
        .clk(clk), .rst_all(rst_all), .rst_n(rst_n),
        .i_sel(sel), .i_logo_mode(logo),
        .i_br(br), .i_ct(ct), .i_dir(dir), .i_vol(vol),
        .i_sub(sub), .i_ts(ts), .i_wave(wave), .i_edit(edit), .i_save_strobe(sstrb),
        .i_rest_vld(rvld), .i_rest_idx(ridx), .i_rest_byte(rbyte),
        .o_tbl(tbl), .o_last_sel(last_sel), .o_rest_sel(rest_sel), .o_valid(o_valid), .o_rest_commit(commit),
        .o_br(o_br), .o_ct(o_ct), .o_dir(o_dir), .o_vol(o_vol),
        .o_sub(o_sub), .o_ts(o_ts), .o_wave(o_wave)
    );

    // ---- 第二块 + state_codec：模拟"捕获 → 编码 → 写 flash → 恢复"整条链 ----
    reg         rvld2 = 0;
    reg  [7:0]  ridx2 = 0, rbyte2 = 0;
    wire [127:0] tbl2;
    wire [2:0]   last_sel2, rest_sel2, ct2, vol2;
    wire signed [2:0] br2;
    wire dir2, sub2, ts2, wave2, valid2, commit2;
    gif_cfg dut2 (
        .clk(clk), .rst_all(rst_all), .rst_n(rst_n),
        .i_sel(sel), .i_logo_mode(1'b0),
        .i_br(3'sd0), .i_ct(3'd1), .i_dir(1'b0), .i_vol(3'd3),
        .i_sub(1'b1), .i_ts(1'b1), .i_wave(1'b1), .i_edit(1'b0), .i_save_strobe(1'b0),
        .i_rest_vld(rvld2), .i_rest_idx(ridx2), .i_rest_byte(rbyte2),
        .o_tbl(tbl2), .o_last_sel(last_sel2), .o_rest_sel(rest_sel2), .o_valid(valid2), .o_rest_commit(commit2),
        .o_br(br2), .o_ct(ct2), .o_dir(dir2), .o_vol(vol2),
        .o_sub(sub2), .o_ts(ts2), .o_wave(wave2)
    );
    reg  [7:0]  cidx = 0;
    wire [7:0]  cbyte;
    state_codec #(.PAY_BYTES(120)) codec (
        .i_idx(cidx),
        .i_img_idx(5'd0), .i_scope(1'b0), .i_sw_rev(1'b0), .i_save_en(1'b1),
        .i_g_br(3'sd0), .i_g_ct(3'd1), .i_g_dir(1'b0),
        .i_sub_en(1'b1), .i_ts_en(1'b1), .i_trans_en(1'b1), .i_wave_en(1'b1),
        .i_dump_idx(5'd0),
        .i_d_br(3'sd0), .i_d_ct(3'd0), .i_d_dir(1'b0),
        .i_d_br_ovr(1'b0), .i_d_ct_ovr(1'b0), .i_d_dir_ovr(1'b0),
        .i_d_vol(3'd0), .i_d_vol_ovr(1'b0), .i_g_vol(3'd3),
        .i_gif_tbl(tbl), .i_gif_sel(last_sel), .i_gif_valid(o_valid), .i_gif_save_en(1'b1),
        .o_byte(cbyte)
    );

    integer errs = 0;
    task adv; input integer n; begin repeat (n) @(posedge clk); end endtask
    task rest_two; input [7:0] ix; input [7:0] by; begin
        @(negedge clk); ridx2 = ix; rbyte2 = by; rvld2 = 1;
        @(negedge clk); rvld2 = 0; adv(1);
    end endtask
    task chk; input [255:0] n; input [7:0] g; input [7:0] e; begin
        if (g !== e) begin errs = errs + 1; $display("  [ERR] %0s: got %02x exp %02x", n, g, e); end
    end endtask
    task rest_one; input [7:0] ix; input [7:0] by; begin
        @(negedge clk); ridx = ix; rbyte = by; rvld = 1;
        @(negedge clk); rvld = 0; adv(1);
    end endtask

    integer k;
    initial begin
        adv(4); rst_n = 1; rst_all = 0; adv(4);

        // ---- [1] 默认：亮度 0 / 对比度 1 / 音量 3 / 方向 0 / sub=ts=wave=1 ----
        sel = 0; adv(2);
        chk("def br",  {3'b0, o_br}, 8'd0);
        chk("def ct",  {5'b0, o_ct}, 8'd1);
        chk("def vol", {5'b0, o_vol}, 8'd3);
        chk("def dir", {7'b0, o_dir}, 8'd0);
        chk("def sub", {7'b0, o_sub}, 8'd1);
        chk("def ts",  {7'b0, o_ts}, 8'd1);
        chk("def wave",{7'b0, o_wave}, 8'd1);
        $display("  test [1] defaults: OK");

        // ---- [2] 捕获到 slot2 ----
        sel = 3'd2; br = 3'sd1; ct = 3'd2; vol = 3'd1; dir = 1; sub = 0; ts = 0; wave = 0;
        @(negedge clk); edit = 1; @(negedge clk); edit = 0; adv(2);
        chk("slot2 br",  {3'b0, o_br}, 8'd1);
        chk("slot2 ct",  {5'b0, o_ct}, 8'd2);
        chk("slot2 vol", {5'b0, o_vol}, 8'd1);
        chk("slot2 dir", {7'b0, o_dir}, 8'd1);
        chk("slot2 sub", {7'b0, o_sub}, 8'd0);
        // 切到 slot3：仍是默认
        sel = 3'd3; adv(2);
        chk("slot3 br",  {3'b0, o_br}, 8'd0);
        chk("slot3 sub", {7'b0, o_sub}, 8'd1);
        $display("  test [2] per-folder capture/select: OK");

        // ---- [3] 从 flash 流恢复：magic + last_sel=3 + 16 字节表 ----
        rest_one(8'd100, 8'h47);
        rest_one(8'd101, 8'h53);
        rest_one(8'd102, {1'b1, 3'b0, 1'b1, 3'd3});   // save_en=1
        // ★ [M11a53] 用**合法字段**的字节（ta=0x10: br=0/ct=4；tb=0x11），
        //   避免触发"非法值换默认"的保护
        for (k = 0; k < 16; k = k + 1)
            rest_one(8'd103 + k, (k % 2 == 0) ? 8'h10 : 8'h11);
        adv(2);
        if (!o_valid) begin errs = errs + 1; $display("  [ERR] restore valid flag not set"); end
        chk("rest_sel", {5'b0, rest_sel}, 8'd3);
        // slot3 = ta[3]=0x16, tb[3]=0x17
        sel = 3'd3; adv(2);
        // ta[3]=0x10 → br=0, ct=4；tb[3]=0x11 → vol=0, dir=1, sub=0, ts=0, wave=0
        chk("restore slot3 br",  {3'b0, o_br},  8'd0);
        chk("restore slot3 ct",  {5'b0, o_ct},  8'd4);
        chk("restore slot3 vol", {5'b0, o_vol}, 8'd0);
        chk("restore slot3 dir", {7'b0, o_dir}, 8'd1);
        chk("restore slot3 sub", {7'b0, o_sub}, 8'd0);
        chk("restore slot3 ts",  {7'b0, o_ts},  8'd0);
        chk("restore slot3 wave",{7'b0, o_wave},8'd0);
        $display("  test [3] flash restore stream: OK");

        // ---- [4] 恢复后捕获不会串到别的槽 ----
        sel = 3'd0; br = 3'sd2; @(negedge clk); edit = 1; @(negedge clk); edit = 0; adv(2);
        chk("slot0 br", {3'b0, o_br}, 8'd2);
        sel = 3'd3; adv(2);
        if (o_br === 3'sd2) begin errs = errs + 1;
            $display("  [ERR] capture leaked across folders"); end
        $display("  test [4] capture stays in its own folder: OK");

        // ---- [5] ★★ 端到端：捕获 +2 → state_codec 编码 → 恢复 → 必须还是 +2 ----
        sel = 3'd1;
        br = 3'sd2; ct = 3'd3; vol = 3'd2; dir = 1; sub = 0; ts = 1; wave = 0;
        // ★ 走"保存快照"这条路径（M11a42：以按下保存那一刻的值为准）
        @(negedge clk); sstrb = 1; @(negedge clk); sstrb = 0; adv(2);
        for (k = 0; k <= 18; k = k + 1) begin
            cidx = 8'd100 + k[7:0]; #1;
            rest_two(8'd100 + k[7:0], cbyte);
        end
        sel = 3'd1; adv(2);
        chk("e2e br (+2)", {3'b0, br2}, 8'd2);
        chk("e2e ct",      {5'b0, ct2}, 8'd3);
        chk("e2e vol",     {5'b0, vol2}, 8'd2);
        chk("e2e dir",     {7'b0, dir2}, 8'd1);
        chk("e2e sub",     {7'b0, sub2}, 8'd0);
        chk("e2e ts",      {7'b0, ts2}, 8'd1);
        chk("e2e wave",    {7'b0, wave2}, 8'd0);
        chk("e2e rest_sel", {5'b0, rest_sel2}, 8'd1);
        $display("  test [5] capture -> codec -> restore end-to-end: OK");

        // ---- [6] ★★ [M11a53] **擦除态记录（整条 0xFF）⇒ 必须落回默认值** ----
        //   用户板上现象：调整 SD 卡后再上电，动图参数变成 −1 / X2 / 8。
        //   那正是把 0xFF 当成了 {br=111, ct=111} / {vol=111}。
        //   ⚠ 这条是**牙齿测试**：去掉 gif_cfg 的 ta_ok/tb 保护，它会报 −1/X2/8。
        rest_two(8'd100, 8'h47);
        rest_two(8'd101, 8'h53);
        rest_two(8'd102, 8'hFF);                 // 擦除态的 102：save 位=1（0xFF 的 bit3）
        for (k = 0; k < 16; k = k + 1) rest_two(8'd103 + k, 8'hFF);
        adv(2);
        sel = 3'd3; adv(2);
        chk("erased br",  {3'b0, br2},  8'd0);
        chk("erased ct",  {5'b0, ct2},  8'd1);
        chk("erased vol", {5'b0, vol2}, 8'd3);
        chk("erased dir", {7'b0, dir2}, 8'd0);
        chk("erased sub", {7'b0, sub2}, 8'd1);
        chk("erased ts",  {7'b0, ts2},  8'd1);
        chk("erased wave",{7'b0, wave2},8'd1);
        // 非法字段（不是 0xFF，但字段越界）：ct=5 ⇒ 也换默认
        rest_two(8'd109, 8'h16);                 // ta[3]：br=0 / ct=5（合法只有 0..4）
        adv(2);
        chk("bad-field ct", {5'b0, ct2}, 8'd1);
        // 非法音量（vol=7 ⇒ 会显示成 8）⇒ 也换默认
        rest_two(8'd110, 8'hFF);                 // tb[3] 已是 0xFF（上面那条循环），这里显式再来一次
        rest_two(8'd110, 8'hF0);                 // vol=111 但 bit0=0，不是 0xFF
        adv(2);
        chk("bad-field vol", {5'b0, vol2}, 8'd3);
        $display("  test [6] erased / illegal record -> defaults: OK");

        adv(4);
        if (errs == 0) $display("==== tb_gif_cfg : PASS ====");
        else           $display("==== tb_gif_cfg : FAIL (%0d errors) ====", errs);
        $finish;
    end
    initial begin #2_000_000; $display("==== tb_gif_cfg : FAIL (timeout) ===="); $finish; end
endmodule
