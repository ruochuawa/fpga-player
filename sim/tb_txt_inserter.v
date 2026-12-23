// ============================================================================
//  tb_txt_inserter.v —— [M9b] `video/txt_inserter.v` 的判据
//
//  【为什么必须有这条判据】
//    这段逻辑原来写在 `top_sp2.v` 里，而 **top 没法仿真** ⇒ 第一次上板就是
//    ★"一个字都没有"★。根因是 `osd_text` 写口优先级 `i_line_clr > 清行循环 > i_wr_en`
//    ⇒ 清行期间写进去的字符全被丢掉；而 `o_clr_busy` 是**寄存器输出**、要下一拍才拉高，
//    所以"给完清行脉冲就当拍判断 `!o_clr_busy`"是**当拍就通过**的 ⇒ 写在了清行开始之前。
//
//  【判据怎么定】不自己算字形（那是 tb_osd_text 的事），而是**与一个"直写"的参考对拍**：
//    · DUT 路：真 `txt_inserter` → 真 `osd_text`
//    · REF 路：同一个 `osd_text`，**由 tb 直接用最朴素的顺序写进去**（不经过任何握手逻辑）
//    ⇒ 跑同一帧、逐像素比 `o_cover`。**两条路必须一模一样。**
//    这样"少写了字 / 写丢了 / 尾巴没清掉"全都跑不掉，而且不需要知道字模长什么样。
//
//  用例：
//    [1] 正常一行（"AB"）        —— 与参考逐像素一致
//    [2] 先长后短（"ABCDEFGH"→"AB"）—— ★ 尾巴不许残留 ★（清行 + 全 8 格都写）
//    [3] 空行（has_text=0）      —— 整行不画
//    [4] 背靠背两次触发           —— 以最后一次为准（不丢边沿）
//    [5] 防"判据是空的"           —— [1] 必须真的有像素被点亮（否则前面全在空转）
//
//  跑法： bash sim/run_sim.sh
// ============================================================================
`timescale 1ns/1ps
// ⚠ 本 tb 直接用 `V2_M9_GLYPH_W`（字形序号位宽）⇒ 必须自己 include 一次
//   （ModelSim 默认**每个文件是一个编译单元**，别人 include 过不等于我这里也有）
`include "../user_source/hdl_source/params/display_params.vh"

module tb_txt_inserter;

    localparam integer PW   = 160;       // 面板宽（窄一点跑得快）
    localparam integer PH   = 64;
    localparam integer MAXC = 8;         // 一行几个字符（验逻辑，不用 64）
    localparam integer CWR  = 16;        // ★[阶段③] 16x16 格子（1 倍）
    localparam integer CHR  = 16;
    localparam integer SCL  = 1;
    localparam integer BROW = 2;
    localparam integer BH   = CHR*SCL;              // 16
    localparam integer BTOP = PH - BROW - BH;       // 46
    localparam integer GW   = `V2_M9_GLYPH_W;       // 字形序号位数（10）

    reg clk = 0, rst = 1;
    always #10 clk = ~clk;

    // ⚠ 声明必须在使用它的 osd_text 例化**之前**（vlog-2388 "already declared"）
    reg  [9:0] x, y;
    reg        de = 0, vs = 1;

    // ---------------- 角色：假字符 RAM（同步读，1 拍延迟，与 txt_reader 同口径）--------
    //   ★[阶段③] 里面装的**不再是 ASCII 码，而是字形序号**（10 位）
    reg  [GW-1:0] ram [0:MAXC-1];
    wire [5:0] rd_addr;                       // ← 由 txt_inserter 的 o_rd_addr 驱动 ⇒ wire
    reg  [GW-1:0] rd_data;                    // ← 同步读 ⇒ 必须是 reg
    always @(posedge clk) rd_data <= ram[rd_addr];

    // 触发侧（模拟 txt_reader 在 sd_card_clk 域的那两个信号）
    reg        tog = 0;
    reg        has = 0;

    // ---------------- DUT 路：txt_inserter → osd_text ----------------
    wire        i_wr_en, i_line_clr, i_has_text;
    wire [6:0]  i_wr_idx;
    wire [GW-1:0] i_wr_glyph;
    wire        dut_clr_busy, dut_busy;
    wire [23:0] dut_rgb;
    wire        dut_cover;

    txt_inserter #(.MAX_CH(MAXC)) u_ins (
        .clk        (clk),
        .rst        (rst),
        .i_toggle   (tog),
        .i_has_text (has),
        .i_rd_data  (rd_data),
        .o_rd_addr  (rd_addr),
        .o_wr_en    (i_wr_en),
        .o_wr_idx   (i_wr_idx),
        .o_wr_glyph (i_wr_glyph),
        .o_line_clr (i_line_clr),
        .i_clr_busy (dut_clr_busy),
        .o_has_text (i_has_text),
        .o_busy     (dut_busy)
    );

    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(24'hFFFFFF)
    ) u_dut (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(24'h123456),
        .i_en(1'b1), .i_has_text(i_has_text), .i_scroll_x(16'd0), .i_x_off(10'd0),
        .i_wr_en(i_wr_en), .i_wr_idx(i_wr_idx), .i_wr_glyph(i_wr_glyph),
        .i_line_clr(i_line_clr),
        .o_rgb(dut_rgb), .o_cover(dut_cover), .o_in_band(),
        .o_clr_busy(dut_clr_busy)
    );

    // ---------------- REF 路：同一个 osd_text，tb 直写 ----------------
    reg        r_wr_en = 0, r_line_clr = 0;
    reg  [6:0] r_wr_idx = 0;
    reg  [GW-1:0] r_wr_glyph = 0;
    reg        r_has = 0;
    wire       ref_clr_busy;
    wire [23:0] ref_rgb;
    wire        ref_cover;

    osd_text #(
        .PANEL_W(PW), .PANEL_H(PH), .MAX_CH(MAXC),
        .CELL_W(CWR), .CELL_H(CHR), .SCALE(SCL), .BAND_ROW(BROW),
        .TEXT_RGB(24'hFFFFFF)
    ) u_ref (
        .clk(clk), .rst(rst), .i_de(de), .i_vs(vs), .i_rgb(24'h123456),
        .i_en(1'b1), .i_has_text(r_has), .i_scroll_x(16'd0), .i_x_off(10'd0),
        .i_wr_en(r_wr_en), .i_wr_idx(r_wr_idx), .i_wr_glyph(r_wr_glyph),
        .i_line_clr(r_line_clr),
        .o_rgb(ref_rgb), .o_cover(ref_cover), .o_in_band(),
        .o_clr_busy(ref_clr_busy)
    );

    // ---------------- 扫描激励（与 tb_osd_text 同款；x/y/de/vs 的声明已上移）----------------
    task run_frame;
        begin
            vs = 0; de = 0; @(posedge clk); @(posedge clk);
            vs = 1; @(posedge clk);
            for (y = 0; y < PH; y = y + 1) begin
                @(posedge clk); de = 1;
                for (x = 0; x < PW; x = x + 1) @(posedge clk);
                de = 0;
            end
            @(posedge clk);
        end
    endtask

    // ---------------- 覆盖采集 ----------------
    reg cov_dut [0:BH-1][0:PW-1];
    reg cov_ref [0:BH-1][0:PW-1];
    integer cx, cy;

    task clr_cov;
        begin
            for (cy = 0; cy < BH; cy = cy + 1)
                for (cx = 0; cx < PW; cx = cx + 1) begin
                    cov_dut[cy][cx] = 1'b0;
                    cov_ref[cy][cx] = 1'b0;
                end
        end
    endtask

    always @(posedge clk) begin
        if (!rst && de && (y >= BTOP) && (y < BTOP+BH) && (x < PW)) begin
            if (dut_cover) cov_dut[y-BTOP][x] <= 1'b1;
            if (ref_cover) cov_ref[y-BTOP][x] <= 1'b1;
        end
    end

    // ---------------- 工具 ----------------
    integer errs = 0;
    integer i, n;
    reg [255:0] case_name;

    task set_ram;                 // 把一整行内容放进假字符 RAM（不够的补 0 = 空格）
        input [63:0] s;           // 字符串（Verilog 字符串字面量是 **LSB 对齐**）
        input integer len;        // 用前 len 个字符（第 i 个字符在 8*(len-1-i)）
        integer k;
        begin
            // ★[阶段③] 这里写的是**字形序号**，不是 ASCII 码
            //   ⇒ 把大写字母换算过去：字单前 95 个就是 ASCII 0x20..0x7E
            //     ⇒ `序号 = 字符码 - 0x20`（'A'=0x41 ⇒ 序号 33）
            //   （本 tb 只验"搬运"，字形对不对是 tb_osd_text 的事）
            for (k = 0; k < MAXC; k = k + 1) ram[k] = {GW{1'b0}};
            for (k = 0; k < len; k = k + 1)
                ram[k] = {2'b0, (s[8*(len-1-k) +: 8] - 8'h20)};
        end
    endtask

    task clr_ram;
        integer k;
        begin
            for (k = 0; k < MAXC; k = k + 1) ram[k] = {GW{1'b0}};
        end
    endtask

    // 参考路：等它自己的上电清行跑完，然后**最朴素地**把 8 个字符写进去
    task ref_write;
        begin
            while (ref_clr_busy) @(posedge clk);
            for (i = 0; i < MAXC; i = i + 1) begin
                @(negedge clk);
                r_wr_en    = 1'b1;
                r_wr_idx   = i[6:0];
                r_wr_glyph = ram[i];
            end
            @(negedge clk); r_wr_en = 1'b0;
            repeat (4) @(posedge clk);
        end
    endtask

    // 触发一次搬运，并等它收工
    task fire;
        input has_v;
        begin
            @(negedge clk); has = has_v; tog = ~tog;
            n = 0;
            @(posedge clk);
            while (dut_busy !== 1'b1 && n < 100) begin @(posedge clk); n = n + 1; end
            n = 0;
            while (dut_busy !== 1'b0 && n < 5000) begin @(posedge clk); n = n + 1; end
            if (n >= 5000) begin
                errs = errs + 1;
                $display("  [ERR] %0s : txt_inserter never finished (stuck in clear handshake?)", case_name);
            end
            repeat (4) @(posedge clk);
        end
    endtask

    // 逐像素比两条路
    integer bad, lit;
    task cmp_cov;
        begin
            bad = 0; lit = 0;
            for (cy = 0; cy < BH; cy = cy + 1)
                for (cx = 0; cx < PW; cx = cx + 1)
                    if (cov_dut[cy][cx] !== cov_ref[cy][cx]) begin
                        bad = bad + 1;
                        if (bad <= 5)
                            $display("  [ERR] %0s : pixel x=%0d y=%0d  DUT=%b REF=%b",
                                     case_name, cx, BTOP+cy, cov_dut[cy][cx], cov_ref[cy][cx]);
                    end else if (cov_dut[cy][cx]) lit = lit + 1;
            if (bad != 0) begin
                errs = errs + 1;
                $display("  [ERR] %0s : %0d/%0d pixels differ from the direct-write reference",
                         case_name, bad, BH*PW);
            end else begin
                $display("         %0s : matches reference, %0d lit", case_name, lit);
            end
        end
    endtask

    // ---------------- 主流程 ----------------
    initial begin
        rst = 1;
        repeat (20) @(posedge clk);
        rst = 0;
        repeat (40) @(posedge clk);

        // ==============================================================
        // [1] 正常一行 "AB"
        // ==============================================================
        case_name = "case1 basic";
        set_ram("AB", 2);
        r_has = 1'b1;
        fire(1'b1);
        ref_write;
        clr_cov;
        run_frame;
        cmp_cov;
        // [5] 防"判据是空的"：这一行必须真的点亮了像素
        if (lit == 0) begin
            errs = errs + 1;
            $display("  [ERR] case1: NO pixel lit -- this criterion is vacuous!");
        end

        // ==============================================================
        // [2] 先长后短：尾巴不许残留
        // ==============================================================
        case_name = "case2 long-then-short";
        set_ram("ABCDEFGH", 8);
        r_has = 1'b1;
        fire(1'b1);
        ref_write;
        clr_cov;
        run_frame;
        cmp_cov;                       // 先确认长的那条两条路一致
        set_ram("AB", 2);
        r_has = 1'b1;
        fire(1'b1);
        ref_write;
        clr_cov;
        run_frame;
        cmp_cov;                       // ★ 尾巴（CDEFGH）不许残留

        // ==============================================================
        // [3] 空行（has_text = 0）⇒ 整行不画
        // ==============================================================
        case_name = "case3 empty line";
        clr_ram;
        r_has = 1'b0;
        fire(1'b0);
        ref_write;                     // 参考路也写全 0、并且 has=0
        clr_cov;
        run_frame;
        cmp_cov;
        if (lit != 0) begin
            errs = errs + 1;
            $display("  [ERR] case3: empty line lit %0d pixels (exp 0)", lit);
        end

        // ==============================================================
        // [4] 背靠背两次触发 ⇒ 以最后一次为准
        // ==============================================================
        case_name = "case4 back-to-back";
        set_ram("IJKL", 4);
        @(negedge clk); has = 1'b1; tog = ~tog;      // 第一次触发
        // ⚠ 故意在**清行还没跑完**的时候再触发一次 —— 专盯"清行期间来的边沿会不会丢"
        repeat (3) @(posedge clk);
        set_ram("XY", 2);
        @(negedge clk); tog = ~tog;                  // 第二次触发（换内容）
        repeat (600) @(posedge clk);                 // 足够跑完两遍
        if (dut_busy !== 1'b0) begin
            errs = errs + 1;
            $display("  [ERR] case4: still busy after 600 cycles (edge lost -> extra pass?)");
        end
        r_has = 1'b1;
        ref_write;                                   // 参考路按"最后一次"的内容写
        clr_cov;
        run_frame;
        cmp_cov;

        // ==============================================================
        repeat (20) @(posedge clk);
        $display("");
        if (errs == 0) $display("==== tb_txt_inserter : PASS ====");
        else           $display("==== tb_txt_inserter : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #5_000_000;
        $display("==== tb_txt_inserter : FAIL (global timeout) ====");
        $finish;
    end

endmodule
