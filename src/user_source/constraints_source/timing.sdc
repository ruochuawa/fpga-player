# ============================================================
# 时序约束：板级主时钟、PLL 输出时钟命名、HDMI 像素/串行时钟组、
# 跨时钟域的同步器入口
# ============================================================

# ------------------------------------------------------------
# 1. 板级输入主时钟 50MHz
# ------------------------------------------------------------
create_clock -name clk -period 20 -waveform {0 10} [get_ports {clk}]

# ------------------------------------------------------------
# 2. 自动推导 PLL 输出时钟
# ------------------------------------------------------------
derive_clocks

# ------------------------------------------------------------
# 3. 给关键 PLL 输出命名
#    路径按当前工程实例名：sys_pll -> sys_pll_m0，video_pll -> video_pll_m0。
#    综合后实例路径若有变化，按 Timing Analyzer 里的实际 pin 路径改。
#    sd_card_clk / ext_mem_clk 来自 sys_pll；video_clk / hdmi_5x_clk 来自 video_pll；
#    音频段没有独立主时钟（wav_player 与 audio_top 同在 video_clk 域）。
# ------------------------------------------------------------
rename_clock -name {sd_card_clk} -source [get_ports {clk}] -master_clock {clk} [get_pins {sys_pll_m0/pll_inst.clkc[0]}]
rename_clock -name {ext_mem_clk} -source [get_ports {clk}] -master_clock {clk} [get_pins {sys_pll_m0/pll_inst.clkc[1]}]
rename_clock -name {video_clk}   -source [get_ports {clk}] -master_clock {clk} [get_pins {video_pll_m0/pll_inst.clkc[0]}]
rename_clock -name {hdmi_5x_clk} -source [get_ports {clk}] -master_clock {clk} [get_pins {video_pll_m0/pll_inst.clkc[1]}]

# ------------------------------------------------------------
# 4. HDMI 像素/串行时钟组
#    video_clk 与 hdmi_5x_clk 都由 video_pll 产生、derive_clocks 已建出，
#    这里只保留组关系，不再重复 create_clock。
# ------------------------------------------------------------
set_clock_groups -exclusive \
    -group [get_clocks {video_clk}] \
    -group [get_clocks {hdmi_5x_clk}]

# ------------------------------------------------------------
# 5. 伪路径：SDRAM 的 CLK 输出引脚
#    `sys_pll_m0/pll_inst.clkc[2]` 是 PLL 直接输出到 SDRAM CLK 引脚的那一根时钟
#    （扇出 = 1），不是任何寄存器的时钟；STA 仍会把 SDRAM 的 DQ 引脚当成
#    由它发出的寄存器来算，报出 `sdram.dq[*] -> sdram_syn_*.bpad` 这一族
#    （−6.5ns 量级）。这属于引脚时序，由 SDRAM 走线与 PCB 负责，本设计没有时序要求。
#    因此把它与 ext_mem_clk 之间两个方向都设成 false path。
#    ⚠ 只切这两条，不碰 sd_card_clk / video_clk / hdmi_5x_clk ——
#      那几对之间是真跨域（受 FIFO / 同步器保护），不能一起盖掉。
# ------------------------------------------------------------
set_false_path -from [get_clocks {sys_pll_m0/pll_inst.clkc[2]}] -to [get_clocks {ext_mem_clk}]
set_false_path -from [get_clocks {ext_mem_clk}] -to [get_clocks {sys_pll_m0/pll_inst.clkc[2]}]

# ------------------------------------------------------------
# 6. 两个已同步的跨域入口：用 set_max_delay -datapath_only 约束
#    这两个方向只走同步器 / 复位释放，不要求时钟到时钟的建立关系。
#      · ext_mem_clk → clk  ：top 里 dbg_app_rd_busy 的两拍同步器
#      · clk → ext_mem_clk  ：rst_all 释放进厂商 SDRAM 核那一族
#    ⚠ 用 -datapath_only（不是 set_false_path）：路径本身仍然"看得见"，
#      只是不按跨时钟的建立/保持来算 —— 将来同步器接错了，仍会以"路径太慢"报出来。
# ------------------------------------------------------------
set_max_delay -datapath_only 20.000 -from [get_clocks {ext_mem_clk}] -to [get_clocks {clk}]
set_max_delay -datapath_only  8.000 -from [get_clocks {clk}] -to [get_clocks {ext_mem_clk}]

# ------------------------------------------------------------
# 7. sd_card_clk → clk / video_clk → clk 的同步器入口
#    这两族的 hold 违例来自两棵时钟树的 skew（clk 是输入脚直连，
#    sd_card_clk / video_clk 由 PLL 分出），不是数据走线太长。
#    跨域本身都经过 2 拍同步器 / 准静态监控值：
#      · sd_card_clk → clk：logo_c0/c1、menu_vis_s0/s1、准静态 logo_sel、
#                           board_status 的 P0~P2 监控值（只给数码管看）
#      · video_clk   → clk：aud_lev_s0/s1（音频电平灯 2 拍同步）
#    ⇒ 与第 6 节同一口径：不按跨时钟的建立/保持算，但保留路径可见性。
#    ⚠ 不要改成 `set_clock_groups -asynchronous`：那会把真跨域问题一起盖掉。
# ------------------------------------------------------------
set_max_delay -datapath_only 20.000 -from [get_clocks {sd_card_clk}] -to [get_clocks {clk}]
set_max_delay -datapath_only 20.000 -from [get_clocks {video_clk}]   -to [get_clocks {clk}]
