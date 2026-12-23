// ============================================================================
//  tb_state_codec.v —— [M11a6] **断电记忆 payload 的字节编码**（逐字节对拍）
//
//  【为什么要这条判据】2026-10-17 板级翻车：
//    top 里手拼 `{br(3), ct(3), dir(1), 2'b00}` 是 **9 位**，赋给 8 位线时
//    **最高位被截掉 ⇒ 整个字段左移一位**：
//      亮度 +2（010）→ 读回 100 = 4；对比度 X2（100）→ 读回 000 = 0.75。
//    这段在 `top_sp2.v` 里（不可仿真）⇒ 一条判据都抓不到。现在抽成模块并逐字节验。
//
//  判据：
//    ① idx 0：{图号, 范围, 切图方向, 开关}
//    ② idx 1：{全局亮度, 全局对比度, 全局方向, 0}
//    ③ idx 2+2i：第 i 张的三个"设过"标志
//    ④ idx 3+2i：第 i 张的三个值（**亮度必须有符号、字段必须 8 位**）
//    ⑤ 穷举 32 张 + 一轮"编码→按文档解码"回环
// ============================================================================
`timescale 1ns/1ps

module tb_state_codec;

    reg  [7:0]        idx = 0;
    reg  [4:0]        img_idx = 0;
    reg               scope = 0, sw_rev = 0, save_en = 0;
    reg  signed [2:0] g_br = 0;
    reg  [2:0]        g_ct = 0;
    reg               g_dir = 0;
    reg  [4:0]        dump_idx = 0;
    reg  signed [2:0] d_br = 0;
    reg  [2:0]        d_ct = 0;
    reg               d_dir = 0;
    reg               d_br_ovr = 0, d_ct_ovr = 0, d_dir_ovr = 0;
    reg               sub_en = 0, ts_en = 0;
    reg               trans_en = 0, wave_en = 0;   // ★ [M11a24]
    reg  [2:0]        d_vol = 0, g_vol = 0;
    reg               d_vol_ovr = 0;
    // ★ [M11a41] 动图表
    reg  [127:0]      gif_tbl = 128'd0;
    reg  [2:0]        gif_sel = 3'd0;
    reg               gif_valid = 1'b0;
    wire [7:0]        o_byte;

    state_codec #(.PAY_BYTES(120)) dut (   // ★ [M11a41] payload 100→120
        .i_idx(idx),
        .i_img_idx(img_idx), .i_scope(scope), .i_sw_rev(sw_rev), .i_save_en(save_en),
        .i_g_br(g_br), .i_g_ct(g_ct), .i_g_dir(g_dir),
        .i_sub_en(sub_en), .i_ts_en(ts_en),
        .i_trans_en(trans_en), .i_wave_en(wave_en),
        .i_dump_idx(dump_idx),
        .i_d_br(d_br), .i_d_ct(d_ct), .i_d_dir(d_dir),
        .i_d_br_ovr(d_br_ovr), .i_d_ct_ovr(d_ct_ovr), .i_d_dir_ovr(d_dir_ovr),
        .i_d_vol(d_vol), .i_d_vol_ovr(d_vol_ovr), .i_g_vol(g_vol),
        .i_gif_tbl(gif_tbl), .i_gif_sel(gif_sel), .i_gif_valid(gif_valid), .i_gif_save_en(1'b1),
        .o_byte(o_byte)
    );

    integer errs = 0;
    task expect8; input [255:0] n; input [7:0] got; input [7:0] exp; begin
        if (got !== exp) begin
            errs = errs + 1;
            $display("  [ERR] %0s : got %02x exp %02x", n, got, exp);
        end
    end endtask

    integer i;
    reg [7:0] exp_f, exp_v;
    initial begin
        $display("---- tb_state_codec ----");

        // ---- ① 非每图的两字节 ----
        img_idx = 5'd13; scope = 1'b1; sw_rev = 1'b0; save_en = 1'b1;
        g_br = 3'sd2; g_ct = 3'd4; g_dir = 1'b1;
        idx = 8'd0; #1;
        expect8("idx0 flags", o_byte, {5'd13, 1'b1, 1'b0, 1'b1});
        idx = 8'd1; #1;
        expect8("idx1 globals", o_byte, {3'sd2, 3'd4, 1'b1, 1'b0});

        // ★ [M11a10] 最后一字节：字幕/时间戳
        // ★★ [M11a17] **高 6 位必须恒 0** —— 文件夹号已移到记录头第 4 字节。
        //    这条同时钉住"别再往这里塞 SET"：塞回去会和头里的文件夹号打架。
        sub_en = 1'b1; ts_en = 1'b0; trans_en = 1'b0; wave_en = 1'b0;
        idx = 8'd66; #1;
        expect8("idx66 sub/ts", o_byte, 8'b0000_0001);   // bit0=SUB, bit1=TS
        sub_en = 1'b0; ts_en = 1'b1;
        #1;
        expect8("idx66 sub/ts (swapped)", o_byte, 8'b0000_0010);
        sub_en = 1'b1; ts_en = 1'b1;
        #1;
        expect8("idx66 sub+ts", o_byte, 8'b0000_0011);
        // ★★ [M11a24] TRANS=bit2, WAVE=bit3；高 4 位必须恒 0
        trans_en = 1'b1; wave_en = 1'b1; sub_en = 1'b0; ts_en = 1'b0;
        #1;
        expect8("idx66 TRANS/WAVE", o_byte, 8'b0000_1100);
        trans_en = 1'b1; wave_en = 1'b0; sub_en = 1'b1; ts_en = 1'b0;
        #1;
        expect8("idx66 TRANS only", o_byte, 8'b0000_0101);
        wave_en = 1'b1; trans_en = 1'b0;
        #1;
        expect8("idx66 bits7:4 must be ZERO", o_byte, 8'b0000_1001);
        // ★★ [M11a22] 音量字节：[67..98] = {4'b0, ovr, vol[2:0]}；[99] = {5'b0, g_vol}
        d_vol = 3'd2; d_vol_ovr = 1'b1; g_vol = 3'd3;
        idx = 8'd67; #1;
        expect8("idx67 vol img0 (ovr=1,vol=2)", o_byte, 8'b0000_1010);
        idx = 8'd98; #1;
        expect8("idx98 vol img31", o_byte, 8'b0000_1010);
        d_vol = 3'd1; d_vol_ovr = 1'b0;
        idx = 8'd80; #1;
        expect8("idx80 vol (ovr=0,vol=1)", o_byte, 8'b0000_0001);
        idx = 8'd99; #1;
        expect8("idx99 global vol = 3", o_byte, 8'b0000_0011);

        // ---- ★ [M11a41] 动图表：magic / sel / 16 字节表 ----
        gif_tbl = 128'h8776_6554_4332_2110_0F0E_0D0C_0B0A_0908;
        gif_sel = 3'd5; gif_valid = 1'b1;
        idx = 8'd100; #1; expect8("idx100 'G'", o_byte, 8'h47);
        idx = 8'd101; #1; expect8("idx101 'S'", o_byte, 8'h53);
        idx = 8'd102; #1; expect8("idx102 valid+save+sel", o_byte, {1'b1,3'b0,1'b1,3'd5});
        idx = 8'd103; #1; expect8("idx103 tbl[0]", o_byte, 8'h08);
        idx = 8'd104; #1; expect8("idx104 tbl[1]", o_byte, 8'h09);
        idx = 8'd118; #1; expect8("idx118 tbl[15]", o_byte, 8'h87);
        idx = 8'd119; #1; expect8("idx119 reserved", o_byte, 8'h00);

        // ---- ② 每图两字节：穷举 32 张，值带符号（−2 是 3'b110）----
        for (i = 0; i < 32; i = i + 1) begin
            dump_idx = i[4:0];
            // 让每张的值不同：br 在 −2..2 之间循环，ct 0..4 循环，dir=i[0]
            case (i % 5)
            0: d_br = -3'sd2;
            1: d_br = -3'sd1;
            2: d_br =  3'sd0;
            3: d_br =  3'sd1;
            default: d_br = 3'sd2;
            endcase
            d_ct = i[2:0] % 5;
            d_dir = i[0];
            d_br_ovr = i[0]; d_ct_ovr = i[1]; d_dir_ovr = i[2];

            idx = 8'd2 + {1'b0, i[4:0], 1'b0};
            #1;
            exp_f = {d_br_ovr, d_ct_ovr, d_dir_ovr, 5'b0};
            expect8("img flags byte", o_byte, exp_f);

            idx = 8'd3 + {1'b0, i[4:0], 1'b0};
            #1;
            exp_v = {d_br, d_ct, d_dir, 1'b0};
            expect8("img values byte", o_byte, exp_v);

            // 回环：按文档切片再还原，必须等于输入
            if (o_byte[7:5] !== d_br || o_byte[4:2] !== d_ct || o_byte[1] !== d_dir) begin
                errs = errs + 1;
                $display("  [ERR] round-trip fail at img %0d: byte=%02x (br=%0d ct=%0d dir=%0d)",
                         i, o_byte, d_br, d_ct, d_dir);
            end
        end

        // ---- ③ 特别钉死板上的两个值：+2 和 X2 ----
        dump_idx = 5'd0; d_br = 3'sd2; d_ct = 3'd1; d_dir = 0;
        idx = 8'd3; #1;
        expect8("BRIGHT +2 must stay +2 (not 4)", o_byte[7:5], 3'b010);
        dump_idx = 5'd1; d_br = 3'sd0; d_ct = 3'd4; d_dir = 0;
        idx = 8'd5; #1;
        expect8("CONTRAST X2 must stay X2 (not 0)", o_byte[4:2], 3'b100);

        $display("");
        if (errs == 0) $display("tb_state_codec : PASS");
        else           $display("tb_state_codec : FAIL (%0d errors)", errs);
        $finish;
    end

endmodule
