// ============================================================================
//  sim/font_expect.vh —— 由 `tools/gen_font16.py` 生成，**别手改**
//
//  给判据（tb_osd_text / tb_txt_reader）用的**字模黄金表**：
//    · 几个测试字形的**序号**（序号会随字单变 ⇒ 不许在 tb 里写死）
//    · 它们**逐行的 16 位点阵**（真值源 = GNU Unifont 原始点阵表，**不是**生成物）
//
//  ⚠ 换字单（改 DEMO_CJK / N_CJK）后重跑生成器即可；三个 tb **一个字都不用动**。
// ============================================================================
`ifndef FE_EXPECT_VH
`define FE_EXPECT_VH

`define FE_NGLYPH 681
`define FE_NCJK   600
`define FE_USES_CJK 1      // 1 = 字库里有汉字（tb 的中文用例才会跑）
`define FE_GI_A   33      // 'A'
`define FE_GI_P   64      // 第一个全角标点（-1 = 字单里没有）
`define FE_GI1    81      // 的 (U+7684) 字形序号
`define FE_CP1    16'h7684 // 的 的 Unicode 码点（喂 UTF-8 用）
`define FE_GI2    83      // 是 (U+662F) 字形序号
`define FE_CP2    16'h662F // 是 的 Unicode 码点（喂 UTF-8 用）
`define FE_CP_P   16'hFF0C // ， 的 Unicode 码点

// ★ 黄金点阵：gi = 字形序号，row = 0..15 ⇒ 该行 16 位（bit15 = 最左列）
function [15:0] fe_gold;
    input [9:0] gi;
    input [3:0] row;
    begin
        fe_gold = 16'h0000;
        if (gi == 10'd33) begin              // A
            case (row)
                4'd4 : fe_gold = 16'h1800;
                4'd5 : fe_gold = 16'h2400;
                4'd6 : fe_gold = 16'h2400;
                4'd7 : fe_gold = 16'h4200;
                4'd8 : fe_gold = 16'h4200;
                4'd9 : fe_gold = 16'h7E00;
                4'd10: fe_gold = 16'h4200;
                4'd11: fe_gold = 16'h4200;
                4'd12: fe_gold = 16'h4200;
                4'd13: fe_gold = 16'h4200;
                default: fe_gold = 16'h0000;
            endcase
        end else
        if (gi == 10'd81) begin              // 的
            case (row)
                4'd0 : fe_gold = 16'h1040;
                4'd1 : fe_gold = 16'h1040;
                4'd2 : fe_gold = 16'h2040;
                4'd3 : fe_gold = 16'h7E7C;
                4'd4 : fe_gold = 16'h4284;
                4'd5 : fe_gold = 16'h4284;
                4'd6 : fe_gold = 16'h4304;
                4'd7 : fe_gold = 16'h4244;
                4'd8 : fe_gold = 16'h7E24;
                4'd9 : fe_gold = 16'h4224;
                4'd10: fe_gold = 16'h4204;
                4'd11: fe_gold = 16'h4204;
                4'd12: fe_gold = 16'h4204;
                4'd13: fe_gold = 16'h7E04;
                4'd14: fe_gold = 16'h4228;
                4'd15: fe_gold = 16'h0010;
                default: fe_gold = 16'h0000;
            endcase
        end else
        if (gi == 10'd83) begin              // 是
            case (row)
                4'd0 : fe_gold = 16'h1FF0;
                4'd1 : fe_gold = 16'h1010;
                4'd2 : fe_gold = 16'h1010;
                4'd3 : fe_gold = 16'h1FF0;
                4'd4 : fe_gold = 16'h1010;
                4'd5 : fe_gold = 16'h1010;
                4'd6 : fe_gold = 16'h1FF0;
                4'd8 : fe_gold = 16'hFFFE;
                4'd9 : fe_gold = 16'h0100;
                4'd10: fe_gold = 16'h1100;
                4'd11: fe_gold = 16'h11F8;
                4'd12: fe_gold = 16'h1100;
                4'd13: fe_gold = 16'h2900;
                4'd14: fe_gold = 16'h4500;
                4'd15: fe_gold = 16'h83FE;
                default: fe_gold = 16'h0000;
            endcase
        end else
        fe_gold = 16'h0000;
    end
endfunction

`endif
