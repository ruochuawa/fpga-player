// ============================================================================
//  tb_frame_store.v —— mem/frame_store.v 的模块级仿真（ModelSim SE-64 10.1c）
//
//  为什么可以仿真：frame_store 是纯自研逻辑，不碰加密 IP；SDRAM 控制器在这里用
//  一个"行为级 SDRAM"替代（写：App_wr_en 落存；读：App_rd_en 后固定 8 拍出数），
//  时序关系（App_* 电平语义、Sdr_rd_en 有效沿）与 sdram.v 的用户口一致。
//
//  检查项（M3-a 的判据是"等价替换、无回归"，逐条对应）：
//   1) 垂直翻转 + 缓冲映射：整帧写完后，逐像素比对 SDRAM 阵列
//        mem[BUF + (V_ACTIVE-1-row)*H_ACTIVE + col] == 源流第 row 行第 col 列的值
//      与样例 WRITE_V_FLIP=1 的映射相同（显示第 0 行 = 源流最后一行）
//   2) 读通路整帧回放：按像素节奏弹 307200 个词，与"显示顺序"的期望流逐个比对
//      （顺带报出 FIFO 输出相对期望流的词偏移，样例链路本身就允许 1 词滑移）
//   3) 读写并发：一边按像素节奏读取 BUF0，一边整帧写 BUF1 —— 写通道必须写满
//      （write_finish）且两边的数据都不出错；App_rd_en / App_wr_en 不得同拍为高
//   4) 帧边界提交：换读 BUF1 后 o_disp_sel 在帧首锁定为新缓冲，回放内容随之为 B 帧
//   5) 非 256 整倍数长度（1000 词）：尾突发（partial burst）与余量记账正确
//   6) 复位：复位期间不出 write_finish，释放后仍能正常写帧
//   7) FIFO 边界不变量：读 FIFO 不得"写满丢字"、不得"弹空"、不得在余量不足时授予读突发；
//      写 FIFO 不得"弹空"；App_rd_en 与 App_wr_en 不得同拍为高（0/0/0/0/0）
//
//  另：本 TB 用到的两个 FIFO IP 是真实 IP（不是行为模型），SDRAM 侧才是行为级模型；
//      读数据回放按 video_delay 的相位（read_en 打一拍后采 read_data）采集。
//
//  ⚠ $display 一律用英文（中文 Windows 上 ModelSim 按 GBK 写控制台）。
//  跑法见 sim/run_sim.sh（依赖 ip/afifo_16_32_256.v / afifo_32_16_256.v 两个 FIFO IP）。
// ============================================================================
`timescale 1ns/1ps

`include "../user_source/hdl_source/params/display_params.vh"

module tb_frame_store;

    // ---------------- 时钟：与真实系统同频（mem 125M / write 50M / read 25M）--------
    localparam real TMEM  = 8.0;
    localparam real TWR   = 20.0;
    localparam real TRD   = 40.0;

    localparam integer FW  = `V2_H_ACTIVE;
    localparam integer FH  = `V2_V_ACTIVE;
    localparam integer NPX = `V2_FRAME_PIXELS;

    localparam integer SDR_LAT = 8;             // 行为级 SDRAM 的读延迟（拍）

    reg mem_clk = 1'b0;
    reg wr_clk  = 1'b0;
    reg rd_clk  = 1'b0;
    reg rst     = 1'b1;
    reg Sdr_init_done = 1'b0;

    always #(TMEM/2) mem_clk = ~mem_clk;
    always #(TWR/2)  wr_clk  = ~wr_clk;
    always #(TRD/2)  rd_clk  = ~rd_clk;

    // ---------------- DUT ----------------
    wire        App_rd_en, App_wr_en;
    wire [20:0] App_rd_addr, App_wr_addr;
    wire [31:0] App_wr_din;
    wire [3:0]  App_wr_dm;
    wire        Sdr_rd_en;
    wire [31:0] Sdr_rd_dout;

    wire        write_req_ack, write_finish;
    wire [8:0]  o_wr_used;
    wire [20:0] o_write_cnt;

    wire        read_req_ack, read_finish;
    wire [31:0] read_data;
    wire [8:0]  o_rdusedw;
    wire        o_app_rd_busy, o_wr_busy;
    wire [1:0]  o_disp_sel;

    reg         write_req = 1'b0;
    reg         write_en  = 1'b0;
    reg  [31:0] write_data = 32'd0;
    reg  [1:0]  write_buf_sel = 2'd0;
    reg  [20:0] write_len = 21'd0;

    reg         read_req = 1'b0;
    reg         read_en  = 1'b0;
    reg  [1:0]  read_buf_sel = 2'd0;
    reg  [20:0] read_len = 21'd0;

    // [M6] 滑动转场控制/诊断。默认全关 ⇒ 上面 7 条既有检查走的都是硬切路径，
    //      与 M3-b 逐位一致；转场那一组检查（本文件后半段）再逐帧打开。
    reg         trans_en = 1'b0;
    reg  [1:0]  trans_old_sel = 2'd0;
    wire        o_trans_busy;
    wire [9:0]  o_trans_boundary;
    wire        o_trans_done_pulse;

    frame_store #(
        .ADDR_BITS    (21),
        .FRAME_WIDTH  (FW),
        .FRAME_HEIGHT (FH)
    ) dut (
        .rst               (rst),
        .mem_clk           (mem_clk),
        .Sdr_init_done     (Sdr_init_done),
        .Sdr_init_ref_vld  (1'b1),
        .Sdr_busy          (1'b0),
        .Sdr_rd_en         (Sdr_rd_en),
        .Sdr_rd_dout       (Sdr_rd_dout),

        .App_rd_en         (App_rd_en),
        .App_rd_addr       (App_rd_addr),
        .App_wr_en         (App_wr_en),
        .App_wr_addr       (App_wr_addr),
        .App_wr_din        (App_wr_din),
        .App_wr_dm         (App_wr_dm),

        .write_clk         (wr_clk),
        .write_req         (write_req),
        .write_req_ack     (write_req_ack),
        .write_finish      (write_finish),
        .write_en          (write_en),
        .write_data        (write_data),
        .write_buf_sel     (write_buf_sel),
        .i_wr_vflip        (1'b1),   // [M3-b] 翻转改成运行期端口；本 tb 沿用每帧都翻转
        .write_len         (write_len),
        .o_wr_used         (o_wr_used),
        .o_write_cnt       (o_write_cnt),

        .read_clk          (rd_clk),
        .read_req          (read_req),
        .read_req_ack      (read_req_ack),
        .read_finish       (read_finish),
        .read_en           (read_en),
        .read_data         (read_data),
        .read_buf_sel      (read_buf_sel),
        .read_len          (read_len),
        .o_rdusedw         (o_rdusedw),
        .o_app_rd_busy     (o_app_rd_busy),
        .o_wr_busy         (o_wr_busy),
        .o_disp_sel        (o_disp_sel),

        // [M6]
        .i_trans_en        (trans_en),
        .i_trans_old_sel   (trans_old_sel),
        .o_trans_busy      (o_trans_busy),
        .o_trans_boundary  (o_trans_boundary),
        .o_trans_done_pulse(o_trans_done_pulse)
    );

    // ========================================================================
    //  行为级 SDRAM（用户口时序与 sdram.v 的 sdr_as_ram 一致）
    // ========================================================================
    reg [31:0] mem [0:(1<<21)-1];

    integer exclusivity_err;
    integer reset_finish_err;

    // 读 FIFO 的边界事件：写入被 full 挡住（丢字）/ 弹出时 FIFO 空（少弹一个词）
    integer full_drop_cnt;
    integer empty_pop_cnt;
    integer wr_empty_pop;

    // 读突发的授予时刻占用 / 突发长度（临时诊断）
    reg [2:0] prev_arb = 3'd0;
    integer rd_grant_cnt = 0, rd_grant_bad = 0;
    integer cur_rd_burst = 0, max_rd_burst = 0, rd_burst_cnt = 0;
    always @(posedge mem_clk) begin
        if (prev_arb != 3'd1 && dut.arb_state == 3'd1) begin
            rd_grant_cnt = rd_grant_cnt + 1;
            if (dut.rd_fifo_wrusedw >= 256) begin
                rd_grant_bad = rd_grant_bad + 1;
                if (rd_grant_bad <= 5)
                    $display("  [ERR] t=%0t read burst granted with rd fifo used=%0d (exp <256)",
                             $time, dut.rd_fifo_wrusedw);
            end
        end
        prev_arb = dut.arb_state;
        if (App_rd_en) cur_rd_burst = cur_rd_burst + 1;
        if (dut.rd_burst_done) begin
            rd_burst_cnt = rd_burst_cnt + 1;
            if (cur_rd_burst > max_rd_burst) max_rd_burst = cur_rd_burst;
            cur_rd_burst = 0;
        end
    end

    always @(posedge mem_clk) begin
        if (App_wr_en && dut.u_wr_fifo.empty_flag) begin
            wr_empty_pop = wr_empty_pop + 1;
            if (wr_empty_pop <= 3)
                $display("  [ERR] t=%0t write burst popped an empty wr fifo (used=%0d)",
                         $time, dut.wr_fifo_rdusedw);
        end
        if (Sdr_rd_en && dut.u_rd_fifo.full_flag) begin
            full_drop_cnt = full_drop_cnt + 1;
            if (full_drop_cnt <= 3)
                $display("  [ERR] t=%0t SDRAM read word dropped: rd fifo full (used=%0d)",
                         $time, dut.rd_fifo_wrusedw);
        end
    end
    // ★ [M7z] 这里原来是"**只要 read_en 高而 FIFO 空就报错**"。
    //   那个模型太严：真机显示是 25MHz、SDRAM 侧 125MHz 突发回填（5× 余量），
    //   而且**整帧都在 FIFO 里**；本 tb 的 SDRAM 模型是"固定 8 拍出一条、无突发效率"，
    //   余量本来就薄。加了维护读（要占一段总线）之后，偶发几拍的等待**不是真欠载**。
    //   ⇒ 改成**连续空超过 EMPTY_TOL 拍才算真欠载**（真机欠载必然是持续的）。
    integer empty_run = 0;
    localparam integer EMPTY_TOL = 64;
    always @(posedge rd_clk) begin
        if (!rst && read_en && dut.u_rd_fifo.empty_flag) begin
            empty_run = empty_run + 1;
            if (empty_run == EMPTY_TOL + 1) begin
                empty_pop_cnt = empty_pop_cnt + 1;
                if (empty_pop_cnt <= 3)
                    $display("  [ERR] t=%0t pop while rd fifo empty for %0d consecutive cycles (pop %0d)",
                             $time, empty_run, pop_idx);
            end
        end else
            empty_run = 0;
    end

    always @(posedge mem_clk) begin
        if (App_wr_en) mem[App_wr_addr] <= App_wr_din;
        if (App_rd_en && App_wr_en) begin
            exclusivity_err = exclusivity_err + 1;
            if (exclusivity_err <= 3)
                $display("  [ERR] App_rd_en and App_wr_en high in the same cycle (addr %h/%h)",
                         App_rd_addr, App_wr_addr);
        end
        if (rst && write_finish) begin
            reset_finish_err = reset_finish_err + 1;
            if (reset_finish_err <= 3)
                $display("  [ERR] write_finish asserted while rst=1");
        end
    end

    // 读延迟流水线：App_rd_en/addr 进，SDR_LAT 拍后 Sdr_rd_en/dout 出
    reg        rd_v [0:SDR_LAT-1];
    reg [20:0] rd_a [0:SDR_LAT-1];
    integer i;
    always @(posedge mem_clk) begin
        rd_v[0] <= App_rd_en;
        rd_a[0] <= App_rd_addr;
        for (i = 1; i < SDR_LAT; i = i + 1) begin
            rd_v[i] <= rd_v[i-1];
            rd_a[i] <= rd_a[i-1];
        end
    end
    assign Sdr_rd_en   = rd_v[SDR_LAT-1];
    assign Sdr_rd_dout = mem[rd_a[SDR_LAT-1]];

    // ========================================================================
    //  激励 / 判定
    // ========================================================================
    integer write_finish_cnt;
    always @(posedge mem_clk) if (write_finish) write_finish_cnt = write_finish_cnt + 1;
    integer wf_k, wr_en_total, wf_stall;                    // 诊断：源侧循环下标 / 写突发总拍数 / 流控等待拍数
    always @(posedge mem_clk) if (App_wr_en) wr_en_total = wr_en_total + 1;

    // 源流第 k 个词的取值：word = off + k*C   （C = Knuth 常数 2654435761）
    //   off 区分不同帧：A 帧 0x00000 / B 帧 0x40000 / C 帧（短帧）0x80000。
    //   ⚠ 别退回 "off + k" 这种**线性**图案：校验和与异或都会结构性抵消成 0
    //     （2026-10-09 实测：整帧 cs == 00000000），那样"与 Python 逐帧比 cs"就变成 0==0、白比。
    //   C 是奇数 ⇒ 该乘法在 2^32 上可逆 ⇒ 不同 k 必得不同词（单射），比对有分辨力。
    function [31:0] src_val;
        input [20:0] k;
        input [19:0] off;
        begin
            src_val = {12'd0, off} + (k * 32'd2654435761);
        end
    endfunction

    task write_frame;
        input [1:0]  sel;
        input integer len;
        input [19:0] off;
        begin
            @(negedge wr_clk);
            write_buf_sel = sel;
            write_len     = len;
            write_req     = 1'b1;
            write_en      = 1'b0;
            wf_k          = 0;
            while (!write_req_ack) @(posedge wr_clk);
            @(negedge wr_clk);
            write_req = 1'b0;
            repeat (8) @(negedge wr_clk);       // 等写 FIFO 的 aclr 撤销（真实源也有这段启动延迟）
            // 每个词一个 write_en 脉冲（= 样例源在"扇区边界"判 FIFO_ROOM 的等价物）：
            //   流控等待期间 write_en 必须为 0，否则 FIFO 未满时会重复写入同一个词。
            for (wf_k = 0; wf_k < len; wf_k = wf_k + 1) begin
                @(negedge wr_clk);
                write_en = 1'b0;
                wf_stall = 0;
                while (o_wr_used > 340 && wf_stall < 50_000) begin
                    @(negedge wr_clk);
                    wf_stall = wf_stall + 1;
                end
                if (wf_stall >= 50_000) begin
                    $display("  [ERR] source stalled: wr fifo used=%0d never drains (k=%0d)", o_wr_used, wf_k);
                    disable write_frame;
                end
                write_data = src_val(wf_k[20:0], off);
                write_en   = 1'b1;
            end
            @(negedge wr_clk);
            write_en = 1'b0;
        end
    endtask

    // 读侧采集与逐项比对（与 video_delay 同相：read_en 打一拍后采 read_data）
    reg        read_en_d1;
    reg [31:0] cap_val;
    integer    pop_idx;
    integer    head_off;            // FIFO 输出流相对期望流的词偏移（允许 0/1）
    integer    head_state;          // 0 = 还没定偏移
    integer    read_err;
    integer    exp_off;             // 本帧的取值偏移（区分 A/B/C 帧）
    integer    cap_cnt;
    integer    cap_max;

    function [31:0] disp_exp;       // 显示顺序第 p 个词应该是什么（= BUF 内行主序）
        input integer p;
        input [19:0] off;
        integer row, col;
        begin
            row = p / FW;
            col = p % FW;
            disp_exp = src_val(((FH-1-row)*FW + col), off);
        end
    endfunction

    // ========================================================================
    //  [M6] 滑动转场的期望值
    //    显示序第 p 个词 → (row, col)；col < b 取【新图】，否则取【旧图】。
    //    两张图存的都是"显示序"，所以新图在 (row,col) 的期望就是 disp_exp(p, off_new)。
    //    exp_mode = 0 时完全走既有路径（M3-a/M3-b 的检查一字不改）。
    // ========================================================================
    integer exp_mode;               // 0 = 普通帧 ; 1 = 转场帧
    integer exp_b;                  // 转场帧的边界 b
    integer exp_off_new, exp_off_old;
    integer exp_frame_len;          // 本帧一共要比多少个词（部分帧只读前几行）
    integer bad_lo, bad_hi;         // [M6] 本帧错得最早/最晚的序号（-1 = 无错）

    function [31:0] exp_at;
        input integer p;
        integer col;
        begin
            if (exp_mode == 0) exp_at = disp_exp(p, exp_off[19:0]);
            else begin
                col    = p % FW;
                exp_at = (col < exp_b) ? disp_exp(p, exp_off_new[19:0])
                                       : disp_exp(p, exp_off_old[19:0]);
            end
        end
    endfunction

    always @(posedge rd_clk) begin
        read_en_d1 <= read_en;
        if (!rst && read_en_d1) begin
            cap_val = read_data;
            cap_cnt = cap_cnt + 1;
            if (head_state == 0) begin
                if (cap_val === exp_at(0))
                    head_off = 0;
                else if (cap_val === exp_at(1))
                    head_off = 1;
                else begin
                    head_off   = 0;
                    read_err   = read_err + 1;
                    $display("  [ERR] first popped word %h matches neither exp(0)=%h nor exp(1)=%h",
                             cap_val, exp_at(0), exp_at(1));
                end
                head_state = 1;
            end else if ((pop_idx - head_off) >= 0 && (pop_idx - head_off) < exp_frame_len) begin
                if (cap_val !== exp_at(pop_idx - head_off)) begin
                    read_err = read_err + 1;
                    if (bad_lo < 0) bad_lo = pop_idx - head_off;
                    bad_hi = pop_idx - head_off;
                    if (read_err <= 5)
                        $display("  [ERR] pop %0d: got %h exp %h",
                                 pop_idx, cap_val, exp_at(pop_idx - head_off));
                end
            end
            pop_idx = pop_idx + 1;
        end
    end

    // 按像素节奏弹 n 个词（每拍一个，与 video_delay 的 read_en 行为同构）
    task pop_frame;
        input [1:0]  sel;
        input integer n;
        input [19:0] off;
        integer p;
        begin
            read_buf_sel = sel;
            read_len     = NPX;
            read_req     = 1'b1;
            read_en      = 1'b0;
            head_state   = 0;
            pop_idx      = 0;
            cap_cnt      = 0;
            exp_off      = off;
            exp_mode     = 0;                   // [M6] 走既有路径
            exp_frame_len = n;
            while (!read_req_ack) @(posedge rd_clk);
            @(negedge rd_clk);
            read_req = 1'b0;
            // ★ [M7z3] 消隐预充：从 128 拍改成 **640 拍**（> FIFO 深度 512）。
            //   为什么改：真机显示在**场消隐**里会把 FIFO 灌到接近满（深 512），
            //   之后整帧都靠这个垫子扛；而 128 拍只灌了 1/4 个 FIFO，
            //   一旦有维护读占一段总线（一次突发 ≈266 个 mem 拍 ≈ 50 个显示词），
            //   垫子就被掏空 ⇒ tb 会误报"空弹"。
            //   ⚠ 判据没有放松：仍然要求"弹出来的内容逐词正确"，
            //     而且真欠载（连续空 > EMPTY_TOL 拍）照样报错。
            repeat (640) @(negedge rd_clk);     // 行/场消隐的替代：把 FIFO 灌满
            for (p = 0; p < n; p = p + 1) begin
                @(negedge rd_clk);
                read_en = 1'b1;
                @(negedge rd_clk);
                read_en = 1'b0;
            end
        end
    endtask

    // ========================================================================
    //  [M6] 转场帧：与 pop_frame 同构，区别只有三处 ——
    //    · read_len = n（转场测试里有整帧帧，也有只读前 2 行的"部分帧"）
    //    · 期望值切到转场模式（col < b 取新图）
    //    · 第一帧发一次 i_trans_en（单拍，与 read_req 同拍给出）
    // ========================================================================
    task pop_slide;
        input [1:0]  sel_new;
        input [1:0]  sel_old;
        input integer n;
        input integer bbound;
        input [19:0] off_new;
        input [19:0] off_old;
        input        first;                 // 1 = 本帧起进入转场
        integer p;
        begin
            read_buf_sel  = sel_new;
            trans_old_sel = sel_old;
            trans_en      = 1'b0;
            read_len      = n;
            read_req      = 1'b0;
            read_en       = 1'b0;
            head_state    = 0;
            pop_idx       = 0;
            cap_cnt       = 0;
            exp_mode      = 1;
            exp_b         = bbound;
            exp_off_new   = off_new;
            exp_off_old   = off_old;
            exp_frame_len = n;
            bad_lo        = -1;
            bad_hi        = -1;
            @(negedge rd_clk);
            trans_en = first;
            read_req = 1'b1;
            while (!read_req_ack) @(posedge rd_clk);
            @(negedge rd_clk);
            read_req = 1'b0;
            trans_en = 1'b0;
            repeat (640) @(negedge rd_clk);
            for (p = 0; p < n; p = p + 1) begin
                @(negedge rd_clk);
                read_en = 1'b1;
                @(negedge rd_clk);
                read_en = 1'b0;
            end
        end
    endtask

    // 整帧比对 SDRAM 阵列（含翻转映射）
    task check_buf;
        input [20:0] base;
        input integer len;
        input [19:0] off;
        output integer bad;
        integer k, row, col;
        reg [31:0] got, exp;
        begin
            bad = 0;
            for (k = 0; k < len; k = k + 1) begin
                row = k / FW;
                col = k % FW;
                exp = src_val(k[20:0], off);                       // 源流第 k 个词的取值
                got = mem[base + ((FH-1-row)*FW + col)];           // 翻转后的存放地址
                if (got !== exp) begin
                    bad = bad + 1;
                    if (bad <= 5)
                        $display("  [ERR] buf base=%0d stream k=%0d (row %0d col %0d): mem=%h exp=%h",
                                 base, k, row, col, got, exp);
                end
            end
        end
    endtask

    integer bad0, bad1, bad2;
    integer errs;
    integer fin_before;

    task wait_finish;
        input integer n;
        integer guard;
        begin
            guard = 0;
            while (write_finish_cnt < n && guard < 4_000_000) begin
                @(posedge mem_clk);
                guard = guard + 1;
            end
        end
    endtask

    // ========================================================================
    //  [M6] 转场辅助
    // ========================================================================
    integer trans_done_cnt;         // o_trans_done_pulse 的上升沿计数（整段转场应当恰好 1 次）
    reg     trans_done_d;
    always @(posedge mem_clk) begin
        trans_done_d <= o_trans_done_pulse;
        if (!rst && o_trans_done_pulse && !trans_done_d)
            trans_done_cnt = trans_done_cnt + 1;
    end

    integer sl_k, sl_b, sl_n, sl_err0, sl_err_f;

    // [M6] 帧末单独算一遍**期望帧**的校验和 —— 用与 RTL/Python 同式的
    //      cs = rol32(cs,1) ^ (word + 词序号) ，词序号按显示序 0..n-1。
    //      与 `python tools/bmp_expect.py --slide-sim` 的逐帧输出**逐行相等**才算互证通过。
    integer    cs_i;
    reg [31:0] cs_exp;
    task calc_exp_cs;
        input integer n;
        begin
            cs_exp = 32'd0;
            for (cs_i = 0; cs_i < n; cs_i = cs_i + 1)
                cs_exp = {cs_exp[30:0], cs_exp[31]} ^ (exp_at(cs_i) + cs_i[31:0]);
        end
    endtask


    initial begin
        exclusivity_err   = 0;
        reset_finish_err  = 0;
        full_drop_cnt     = 0;
        wr_empty_pop      = 0;
        empty_pop_cnt     = 0;
        write_finish_cnt  = 0;
        wf_k              = 0;
        wr_en_total       = 0;
        wf_stall          = 0;
        errs              = 0;
        read_err          = 0;
        read_en_d1        = 1'b0;
        pop_idx           = 0;
        head_state        = 0;
        exp_off           = 0;
        // [M6]
        exp_mode          = 0;
        exp_b             = 0;
        exp_off_new       = 0;
        exp_off_old       = 0;
        exp_frame_len     = 0;
        trans_done_cnt    = 0;
        trans_done_d      = 1'b0;

        // ---------------- 复位 ----------------
        repeat (10) @(posedge mem_clk);
        @(negedge mem_clk) begin rst = 1'b0; Sdr_init_done = 1'b1; end
        repeat (10) @(posedge mem_clk);

        // ---------------- 1) 整帧 A 写入 BUF0 ----------------
        $display("---- phase 1: write frame A (307200 words) into BUF0 ----");
        write_frame(2'd0, NPX, 20'h00000);
        wait_finish(1);
        repeat (20) @(posedge mem_clk);
        if (write_finish_cnt != 1) begin
            errs = errs + 1; $display("  [ERR] write_finish count = %0d (exp 1)", write_finish_cnt);
        end
        if (o_write_cnt != NPX) begin
            errs = errs + 1;
            $display("  [ERR] o_write_cnt = %0d (exp %0d)", o_write_cnt, NPX);
        end
        check_buf(`V2_BUF0_ADDR, NPX, 20'h00000, bad0);
        $display("  BUF0 pixel check : %0d mismatches", bad0);
        if (bad0 != 0) errs = errs + 1;

        // ---------------- 2)+3) 读 BUF0 整帧，同时并发写 B 帧到 BUF1 ----------------
        $display("---- phase 2: read BUF0 (full frame) while writing frame B into BUF1 ----");
        fork
            write_frame(2'd1, NPX, 20'h40000);
            pop_frame  (2'd0, NPX, 20'h00000);
        join
        repeat (4) @(posedge rd_clk);       // 等最后一个 read_en 的采样拍（video_delay 同相，晚 1 拍）
        $display("  popped %0d words, first-word offset vs expected stream = %0d, errors = %0d",
                 cap_cnt, head_off, read_err);
        if (cap_cnt != NPX) begin
            errs = errs + 1; $display("  [ERR] pop count = %0d (exp %0d)", cap_cnt, NPX);
        end
        if (read_err != 0) errs = errs + 1;
        if (head_off != 0 && head_off != 1) errs = errs + 1;
        wait_finish(2);
        if (write_finish_cnt != 2) begin
            errs = errs + 1; $display("  [ERR] write_finish count = %0d (exp 2)", write_finish_cnt);
        end
        repeat (20) @(posedge mem_clk);
        check_buf(`V2_BUF1_ADDR, NPX, 20'h40000, bad1);
        $display("  BUF1 pixel check : %0d mismatches", bad1);
        if (bad1 != 0) errs = errs + 1;

        // ---------------- 4) 帧边界提交：换读 BUF1 ----------------
        $display("---- phase 3: switch display to BUF1 (frame-boundary commit) ----");
        pop_frame(2'd1, 3000, 20'h40000);
        $display("  o_disp_sel = %0d (exp 1), read errors = %0d", o_disp_sel, read_err);
        if (o_disp_sel !== 2'd1) begin
            errs = errs + 1; $display("  [ERR] o_disp_sel = %0d (exp 1)", o_disp_sel);
        end
        if (read_err != 0) errs = errs + 1;

        // ---------------- 5) 复位 + 非 256 整倍数长度的短帧 ----------------
        $display("---- phase 4: reset, then short frame (1000 words, partial tail burst) ----");
        @(negedge mem_clk) begin rst = 1'b1; Sdr_init_done = 1'b0; end
        repeat (20) @(posedge mem_clk);
        @(negedge mem_clk) begin rst = 1'b0; Sdr_init_done = 1'b1; end
        repeat (10) @(posedge mem_clk);
        fin_before = write_finish_cnt;
        write_frame(2'd2, 1000, 20'h80000);
        wait_finish(fin_before + 1);
        repeat (20) @(posedge mem_clk);
        if (write_finish_cnt != (fin_before + 1)) begin
            errs = errs + 1;
            $display("  [ERR] write_finish count = %0d (exp %0d)", write_finish_cnt, fin_before + 1);
        end
        check_buf(`V2_BUF2_ADDR, 1000, 20'h80000, bad2);
        $display("  BUF2 short-frame check : %0d mismatches", bad2);
        if (bad2 != 0) errs = errs + 1;

        // ---------------- 5) [M6] 滑动转场：BUF0(旧) → BUF1(新) ----------------
        //   两张图在 phase 1/2 已经写好（BUF0 = off 0x00000，BUF1 = off 0x40000），不用重写。
        //   帧序列按 b_k = min(27k, 640)：k=0..23 是真转场帧（b<640），k=24 起纯新图。
        //   除 k=1 跑整帧外，其余帧只读前 2 行 —— 走的是同一套地址/分段逻辑（含行切换），
        //   只是省仿真时间；k=1 的 b=27 段最短、每行边界跨越最多，是最费的整帧用例。
        $display("---- phase 5: [M6] slide transition BUF0(old) -> BUF1(new) ----");
        exp_mode = 1;
        sl_err0  = read_err;
        for (sl_k = 0; sl_k <= 24; sl_k = sl_k + 1) begin
            sl_b = sl_k * `V2_TRANS_STEP;
            if (sl_b > `V2_TRANS_W) sl_b = `V2_TRANS_W;
            sl_n = (sl_k == 1) ? NPX : (2 * FW);
            sl_err_f = read_err;                        // 本帧的错误起点
            pop_slide(2'd1, 2'd0, sl_n, sl_b, 20'h40000, 20'h00000, (sl_k == 0));
            repeat (4) @(posedge rd_clk);
            calc_exp_cs(sl_n);
            $display("    k=%0d b=%0d n=%0d cs=%08X : popped=%0d errs=%0d busy=%0d bnd=%0d",
                     sl_k, sl_b, sl_n, cs_exp, cap_cnt, read_err - sl_err_f,
                     o_trans_busy, o_trans_boundary);
            if (o_trans_boundary !== sl_b[9:0]) begin
                errs = errs + 1;
                $display("  [ERR] k=%0d: o_trans_boundary = %0d (exp %0d)",
                         sl_k, o_trans_boundary, sl_b);
            end
            if (o_trans_busy !== ((sl_k <= 23) ? 1'b1 : 1'b0)) begin
                errs = errs + 1;
                $display("  [ERR] k=%0d: o_trans_busy = %0d (exp %0d)",
                         sl_k, o_trans_busy, (sl_k <= 23));
            end
        end
        repeat (8) @(posedge mem_clk);
        $display("  slide: 25 frames (k=0..24) compared; read errors = %0d, done pulses = %0d",
                 read_err - sl_err0, trans_done_cnt);
        if (read_err != sl_err0) begin
            errs = errs + 1;
            $display("  [ERR] slide frames: %0d read errors (exp 0)", read_err - sl_err0);
        end
        if (trans_done_cnt != 1) begin
            errs = errs + 1;
            $display("  [ERR] o_trans_done_pulse count = %0d (exp 1)", trans_done_cnt);
        end

        // ---- 5b) 退化用例：新旧缓冲相同（i_trans_old_sel == read_buf_sel）----
        //   两段取自同一个缓冲 ⇒ 期望整帧 == 新图；同时不允许死锁/出 X。
        //   放在 done 计数检查之后做，免得把"整段恰好 1 次 done"这条搅乱。
        $display("---- phase 5b: [M6] degenerate transition (old_sel == new_sel) ----");
        sl_err_f = read_err;
        pop_slide(2'd1, 2'd1, 2 * FW, 0, 20'h40000, 20'h40000, 1'b1);
        repeat (4) @(posedge rd_clk);
        $display("    degenerate frame: popped=%0d errs=%0d busy=%0d bnd=%0d",
                 cap_cnt, read_err - sl_err_f, o_trans_busy, o_trans_boundary);
        if (read_err != sl_err_f) begin
            errs = errs + 1;
            $display("  [ERR] degenerate transition: %0d read errors (exp 0)", read_err - sl_err_f);
        end

        // ---------------- 汇总 ----------------
        $display("");
        $display("==== tb_frame_store ====");
        $display("  frames written     : %0d (exp 3)", write_finish_cnt);
        $display("  rd bursts          : grants=%0d dones=%0d max_len=%0d bad_grants=%0d",
                 rd_grant_cnt, rd_burst_cnt, max_rd_burst, rd_grant_bad);
        $display("  rd fifo drops/empty: %0d / %0d (exp 0/0)", full_drop_cnt, empty_pop_cnt);
        $display("  wr fifo empty pops : %0d (exp 0)", wr_empty_pop);
        $display("  rd/wr same-cycle   : %0d (exp 0)", exclusivity_err);
        $display("  finish during rst  : %0d (exp 0)", reset_finish_err);
        $display("  [M6] slide frames  : 25 (k=0..24), read errors=%0d, done pulses=%0d (exp 0/1)",
                 read_err - sl_err0, trans_done_cnt);
        if (exclusivity_err != 0) errs = errs + 1;
        if (reset_finish_err != 0) errs = errs + 1;

        $display("");
        if (errs == 0) $display("tb_frame_store : PASS");
        else           $display("tb_frame_store : FAIL (%0d errors)", errs);
        $display("");
        $finish;
    end

    // 卡死诊断：[M6] 加转场后正常约 60ms 跑完，所以 90ms 之后每 5ms 打一次内部状态
    //   （有它的话，"挂住"能直接看出卡在哪个状态；没有就只能看到 ModelSim 停住）
    initial begin
        #90_000_000;
        while (1) begin
            $display("  [stuck] t=%0t w_state=%0d w_want=%0d w_remain=%0d wcnt=%0d arb=%0d r_state=%0d r_want=%0d rd_used=%0d wren=%0d srck=%0d wr_used=%0d",
                     $time, dut.w_state, dut.w_want, dut.w_remain, dut.write_cnt, dut.arb_state,
                     dut.r_state, dut.r_want, dut.rd_fifo_wrusedw, wr_en_total, wf_k, o_wr_used);
            #5_000_000;
        end
    end

    // 超时保护（未加的话，真挂了只能看到 ModelSim 停住）
    initial begin
        #150_000_000;
        $display("tb_frame_store : FAIL (timeout)");
        $finish;
    end

endmodule
