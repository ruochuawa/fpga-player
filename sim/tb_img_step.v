// ============================================================================
//  tb_img_step.v —— [M10f] "下一张图"算法的判据（media/img_step.v）
//
//  【要钉住的语义（这是规格，不是实现）】
//    ① **正序**：0→1→2→…→cnt-1→**0**（走到顶回绕到 0）
//    ② ★★ **反序**：0→**cnt-1**→cnt-2→…→1→**0**
//       —— 用户 2026-10-16 原话："图1 切最后一张图，图二切图一" ✓
//    ③ ★ **两个方向走一圈都回到原点**（回绕不丢不跳）
//    ④ ★ **反序的序列 = 正序序列的逆**（这条把"反"钉死成"真正的反向"）
//    ⑤ 边界：`cnt=1` ⇒ 正反序都停在 0；`cnt=0` ⇒ 出 0（防御）
//    ⑥ 不空转
//
//  ⚠ `$display` 一律英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
// ============================================================================
`timescale 1ns/1ps

module tb_img_step;

    reg  [4:0] cur = 5'd0, cnt = 5'd8;
    reg        rev = 1'b0;
    wire [4:0] nxt;

    img_step dut (.i_cur(cur), .i_cnt(cnt), .i_rev(rev), .o_next(nxt));

    integer errs = 0;
    integer i, k;

    // 从 cur 出发走 n 步，把每一张记到 seq[] 里
    reg [4:0] seq [0:63];
    integer   nstep;

    task walk;
        input [4:0] start;
        input integer n;
        integer t;
        begin
            cur = start;
            for (t = 0; t < n; t = t + 1) begin
                #1 seq[t] = cur;        // ★ 记"当前这张"，再走一步
                #1 cur = nxt;
            end
            nstep = n;
        end
    endtask

    initial begin
        $display("---- tb_img_step ----");

        // ================================================================
        // [1] 正序：8 张 ⇒ 0,1,2,3,4,5,6,7,0
        // ================================================================
        cnt = 5'd8; rev = 1'b0;
        walk(5'd0, 9);
        for (i = 0; i < 9; i = i + 1) begin
            if (seq[i] !== ((i == 8) ? 5'd0 : i[4:0])) begin
                errs = errs + 1;
                $display("  [ERR] [1] forward step %0d = %0d (exp %0d)", i, seq[i], (i == 8) ? 0 : i);
            end
        end
        if (errs == 0) $display("  test [1] (forward: 0..7 then wrap to 0): OK");

        // ================================================================
        // [2] ★★ 反序：8 张 ⇒ 0,7,6,5,4,3,2,1,0
        //     用户要的："图1 切最后一张图、图二切图一"
        // ================================================================
        rev = 1'b1;
        walk(5'd0, 9);
        begin : c2
            reg [4:0] exp2 [0:8];
            exp2[0] = 5'd0; exp2[1] = 5'd7; exp2[2] = 5'd6; exp2[3] = 5'd5;   // ★ 起点也算一个
            exp2[4] = 5'd4; exp2[5] = 5'd3; exp2[6] = 5'd2; exp2[7] = 5'd1; exp2[8] = 5'd0;
            for (i = 0; i < 9; i = i + 1) begin
                if (seq[i] !== exp2[i]) begin
                    errs = errs + 1;
                    $display("  [ERR] [2] reverse step %0d = %0d (exp %0d)", i, seq[i], exp2[i]);
                end
            end
            if (errs == 0) $display("  test [2] (reverse: 1st->last, 2nd->1st, wraps): OK");
        end

        // ================================================================
        // [3] ★ 反序的序列 = 正序序列的逆（把"反"钉死成真反向）
        //     正序 fwd[0..7] = 0,1,..,7 ；反序从 0 走一步是 7，从 7 反着走回来就是正序
        // ================================================================
        begin : c3
            reg [4:0] f [0:7];
            reg [4:0] b [0:7];
            integer   bad;
            bad = 0;
            rev = 1'b0; cur = 5'd0;
            for (i = 0; i < 8; i = i + 1) begin f[i] = cur; #1 cur = nxt; #1; end
            rev = 1'b1; cur = 5'd0;
            for (i = 0; i < 8; i = i + 1) begin b[i] = cur; #1 cur = nxt; #1; end
            // b[] 的第 i 个应当 = f[] 的第 (8-i)%8 个
            for (i = 0; i < 8; i = i + 1)
                if (b[i] !== f[(8 - i) % 8]) bad = bad + 1;
            if (bad != 0) begin errs = errs + 1;
                $display("  [ERR] [3] reverse walk is not the mirror of the forward walk (%0d mismatches)", bad); end
            else $display("  test [3] (reverse is exactly the forward order mirrored): OK");
        end

        // ================================================================
        // [4] 边界：cnt=1 ⇒ 两个方向都停在 0；cnt=0 ⇒ 出 0
        // ================================================================
        cnt = 5'd1;
        rev = 1'b0; cur = 5'd0; #1;
        if (nxt !== 5'd0) begin errs = errs + 1; $display("  [ERR] [4] cnt=1 fwd -> %0d (exp 0)", nxt); end
        rev = 1'b1; #1;
        if (nxt !== 5'd0) begin errs = errs + 1; $display("  [ERR] [4] cnt=1 rev -> %0d (exp 0)", nxt); end
        cnt = 5'd0; #1;
        if (nxt !== 5'd0) begin errs = errs + 1; $display("  [ERR] [4] cnt=0 -> %0d (exp 0)", nxt); end
        $display("  test [4] (boundaries: cnt=1 stays, cnt=0 gives 0): OK");

        // ================================================================
        // [5] 不空转：随机几组 (cur, cnt, rev) 都必须在 [0, cnt) 里
        // ================================================================
        begin : c5
            integer bad;
            bad = 0;
            for (k = 1; k <= 31; k = k + 1) begin
                cnt = k[4:0];
                for (i = 0; i < 32; i = i + 1) begin
                    cur = i[4:0] % cnt;
                    rev = 1'b0; #1; if (nxt >= cnt) bad = bad + 1;
                    rev = 1'b1; #1; if (nxt >= cnt) bad = bad + 1;
                end
            end
            if (bad != 0) begin errs = errs + 1;
                $display("  [ERR] [5] %0d results fell outside [0,cnt)", bad); end
            else $display("  test [5] (never leaves [0,cnt)): OK");
        end

        #10;
        $display("");
        if (errs == 0) $display("==== tb_img_step : PASS ====");
        else           $display("==== tb_img_step : FAIL (%0d errors) ====", errs);
        $display("");
        $finish;
    end

    initial begin
        #500_000;
        $display("==== tb_img_step : FAIL (global timeout) ====");
        $finish;
    end

endmodule
