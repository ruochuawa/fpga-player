#!/bin/bash
# ============================================================================
#  run_sim.sh —— 自研模块的模块级仿真（ModelSim SE-64，10.1c 和 10.6d 都跑过）
#
#  只仿真纯逻辑模块：加密厂商 IP（HDMI 发射核、SDRAM 控制器）不参与。
#  已覆盖自研的 audio/（M1）、media/（M2）、mem/（M3-a，SDRAM 用行为模型替代）；
#  加新测试时在下面按同样的两行加即可。
#
#  用法（Git Bash）：  bash sim/run_sim.sh            # 在 hdmi_player_v2/ 下
#                      bash run_sim.sh               # 或在 sim/ 下
#
#  eg_logic_bram_standin.v 是安路芯片自带存储块的仿真替身（自己写的，不是官方模型）。
#  有 10 组要用 ip/ 里的 afifo_16_32_256.v、afifo_32_16_256.v，得先用安路软件生成；
#  有 5 组要用开发板例程里的 common/spi_master.v、sd_card_cmd.v、sd_card_sec_read_write.v。
#  缺文件的那几组会显示 COMPILE FAIL，其余照常跑。
#
#  关键点：acr_gen.v / audio_top.v 里写的是
#      `include "../user_source/hdl_source/params/display_params.vh"
#  这个路径以 td_project/ 为基准（见 README 维护约定 2）。
#  本脚本用 +incdir+ 把 td_project 拼在前面，让 ModelSim 也能解析同一份源码，
#  **不改 RTL 里的一行**。
# ============================================================================
set -u

cd "$(dirname "$0")" || exit 1

MSIM="${MSIM:-D:/ModelSim/win64}"     # 可用环境变量覆盖
PRJ="../src/td_project"               # include 路径基准（见上）
RTL="../src/user_source/hdl_source/audio"
MEDIA="../src/user_source/hdl_source/media"   # [M2]
MEM="../src/user_source/hdl_source/mem"       # [M3-a]
COMMON="../src/user_source/hdl_source/common" # [M3-b]（key_press_debounce 从 legacy 搬出来了）
UI="../src/user_source/hdl_source/ui"         # [M4]（ui_ctrl）
IP="../src/user_source/hdl_source/ip"         # [M3-a]（frame_store 用两个异步 FIFO IP）
VIDEO="../src/user_source/hdl_source/video"      # [M5.5]（osd_layer / osd_wave）
LOG="sim.log"

if [ ! -x "$MSIM/vlog.exe" ]; then
    echo "找不到 ModelSim：$MSIM（用 MSIM=<安装目录> bash run_sim.sh 覆盖）" | tee "$LOG"
    exit 2
fi

: > "$LOG"                            # 清空日志

# 激发数据和期望值（*.hex、font_expect.vh）已经放在本文件夹里，直接用。
# 字库是二进制文本，仿真时从当前文件夹读，先复制过来。
cp -f "$VIDEO"/*.dat . || exit 2

"$MSIM/vlib.exe" work >>"$LOG" 2>&1

run_test () {                          # $1 = tb 顶层名, 其余 = 依赖的 RTL 文件
    local tb="$1"; shift
    echo "---- $tb ----" | tee -a "$LOG"
    "$MSIM/vlog.exe" -quiet -incr -work work "+incdir+$PRJ" "$@" eg_logic_bram_standin.v "${tb}.v" >>"$LOG" 2>&1 || {
        echo "$tb : COMPILE FAIL（见 sim/sim.log）"; return 1; }
    # 10.1c 的 vsim 没有 -work，用 modelsim.ini 默认映射（cwd 下的 ./work）
    # ⚠ -novopt 是本机（2026-10-06）必需的：vopt 优化阶段会挂住（进程 CPU≈0、
    #   无任何输出、transcript 停在 "Design is being optimized..."）。加 -novopt 走
    #   经典流程即正常。机器上没有这个毛病的话，去掉它可以快一些。
    "$MSIM/vsim.exe" -c -quiet -novopt -do "run -all; quit -f" "$tb" ${EXTRA:-} 2>&1 \
        | grep -vE '^#? *$' | tee -a "$LOG" | grep -E '====|PASS|FAIL|\[ERR\]|Error'
}

TESTS=43
rc=0
run_test tb_acr_gen   "$RTL/acr_gen.v"   || rc=1
run_test tb_audio_top "$RTL/audio_top.v" "$RTL/acr_gen.v" || rc=1
# [M11a22] 数字音量：24 位有符号 × (n+1)/8，8 档逐值对拍（含负数、保持语义）
run_test tb_audio_vol "$RTL/audio_vol.v" || rc=1
# [M11a25] 音频电平灯：4 个门限 / 峰值保持 / 缓慢回落
run_test tb_audio_led "$RTL/audio_led.v" || rc=1
# [M3-a] 自研帧缓存：三份参考实现（frame_read_write / frame_fifo_*）都已被它替换
#        依赖两个 FIFO IP（wfifo/rfifo），SDRAM 控制器用行为级模型替代
run_test tb_frame_store "$MEM/frame_store.v" "$IP/afifo_16_32_256.v" "$IP/afifo_32_16_256.v" || rc=1
# [M2] FAT32 只读解析：激发数据与期望值都由脚本生成（生成脚本没有放进仓库）
#      跑两份镜像：默认超软盘布局（扇区 0 就是 VBR）+ +MBR 带分区表布局（真卡是这种）
run_test tb_fat32     "$MEDIA/fat32_read.v" || rc=1
# [M11a13] **资源文件夹选择**：根目录预扫 RES1..RES8 → 从子目录簇链开始扫；
#   找不到 ⇒ 回退根目录。镜像里真的放了 RES1/RES2 两个子目录。
run_test tb_dir_sel  "$MEDIA/fat32_read.v" || rc=1
EXTRA="+MBR" run_test tb_dir_sel "$MEDIA/fat32_read.v" || rc=1
EXTRA="+MBR" run_test tb_fat32 "$MEDIA/fat32_read.v" || rc=1
# [M3-b] 整条播放链路：fat32_read（建列表）→ bmp_loader → 假 frame_store（含垂直翻转 + 故意很浅的
#        写 FIFO 逼出背压）。判据是"还原出的显示序整帧逐像素 == Python 黄金模型"。
run_test tb_bmp_loader "$MEDIA/fat32_read.v" "$MEDIA/bmp_loader.v" "$MEDIA/img_step.v" "$COMMON/key_press_debounce.v" || rc=1
# [M4] 交互/配置总线：档位→帧数、短/长按互斥、轮播节拍、pending 守卫
run_test tb_ui_ctrl    "$UI/ui_ctrl.v" "$COMMON/key_press_debounce.v" || rc=1
# [M5] 音频播放器：每个 tick 恰好一个采样、欠载时不吐垃圾、恢复后能继续
run_test tb_wav_player "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
# [M5 ②c-fix1] 上面那个 tb 只查前 4 对采样、且 tick 打成 50MHz ⇒ 有两个 bug 它碰不到，
#   补两个判据把它们钉住（两个都是"修前必 FAIL、修后才 PASS"，故意留着的回归网）：
#   · tb_wav_stream —— 每个扇区灌进头解析器的字节数必须 == 512（②c 是 513，
#     跨扇区第 117 对开始错位；tb_wav_player 只查前 4 对，全在第一个扇区里）
#   · tb_wav_flow   —— 真 48kHz 节拍下"因 FIFO 满而丢采样"必须是 0（②c 没有流控，
#     实测丢 98.5%，而且顺手把 SD 总线占满；tb_wav_player 的 50MHz tick 把 FIFO 一直抽空）
run_test tb_wav_stream "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
run_test tb_wav_flow   "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
#   · tb_wav_chain  —— FAT 表项是 32 位、簇号占低 28 位：下一簇号 ≥ 65536 必须跟得下去
#     （②c 只拼低 16 位 ⇒ 表项 0x00010005 会跟到簇 5）；EOC/空闲簇/坏簇必须停，
#     否则 (cur_clus-2) 下溢成天文数字扇区号 ⇒ 卡拒绝 CMD17 ⇒ SD 通路永久卡死
run_test tb_wav_chain  "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
#   · tb_wav_link   —— [M5 联动] 按"当前显示那张图"切曲：切得过去、切完一直是新的、
#     切过去的延迟有界、no-pairing 时退回列表第一首
run_test tb_wav_link   "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
# [M5] SD 扇区请求仲裁：音频优先 + 抢占粒度=1扇区 + **响应线单播**（不加音频时的零回归）
run_test tb_sd_arb      "$MEDIA/sd_arb.v" || rc=1
# [M11a] 用户 SPI Flash（板载 W25Q64）控制器：**对面是真的 W25Q64 行为模型**（JEDEC ID /
#        页内回绕 / WEL 只在 CS 抬升时锁存 / 擦只动自己 4KB / 0x03 连续读跨页不回绕）
run_test tb_spi_flash   "$MEDIA/spi_flash.v" "$COMMON/spi_master.v" || rc=1
# [M11a-2] 断电记忆：A/B 双槽轮换 + 序号 + 校验 + 防抖；
#          ★ 对面是**忠实模拟 NOR 语义**的桩（擦=FF、编程=**只能 1→0** ⇒ 忘了擦就写不进去）
run_test tb_flash_state "$MEDIA/flash_state.v" || rc=1
# [M11a2] ★★ **集成判据**：flash_state + **真的 spi_flash** + W25Q64 模型
#   2026-10-17 的教训：`o_wvld` 用了「先默认后覆盖」⇒ 每拍翻转 ⇒ 跟**单拍**的 `o_wrdy`
#   永远撞不上 ⇒ 一个字节都收不进去。**桩里 fl_wrdy 是电平，测不出来** ⇒ 必须有这条。
run_test tb_flash_integ "$MEDIA/flash_state.v" "$MEDIA/spi_flash.v" "$COMMON/spi_master.v" || rc=1
# [M5.5] 通用图层（音频可视化叠加层）：表判据 + 像素判据 + 不撕裂 + vs 只认下降沿
#        判据原话见工作包 §M5.5："某列表值 == 该列采样窗口的峰值"
run_test tb_osd_layer  "$VIDEO/osd_layer.v" "$VIDEO/osd_wave.v" "$VIDEO/osd_info.v" "$VIDEO/osd_overlay.v" || rc=1
# [M9] 图层字幕（官方扩展(1)）：字模查表 + **2D 文字层**逐像素渲染 + 无 1 像素位移 + 零回归。
#      ⚠️ 文字层**跟帧缓存/SDRAM 完全无关** ⇒ 纯仿真可自闭环（和 M6 转场同理，不用板子）。
#      ★ [阶段③] 字模换成 **16x16 中文 ROM**（osd_font16）；判据里的黄金字形表是
#        **Unifont 的原始点阵**（用 tools/font_probe.py 打出来抄进 tb 的），**不是从生成物抄的**。
run_test tb_osd_text   "$VIDEO/osd_font16.v" "$VIDEO/osd_text.v" || rc=1
# [M9b/③] 图层字幕"读卡"那半边：从 SD 读一个扇区 → **解 UTF-8** → 查码点表换成字形序号，
#        遇 CR/LF 截断、64 字符上限，外加"没配对的图一次卡都不许碰"、"换图必须把上一张的尾巴清干净"、
#        "空扇区要原地重发"、"首簇 0/1（空文件）不许当文本"。
#        ⚠️ 要 `osd_cmap.v`（码点表）—— **"码点→序号"那一半就在这个 tb 里对拍**。
run_test tb_txt_reader "$MEDIA/txt_reader.v" "$VIDEO/osd_cmap.v" || rc=1
# [M9b/③] 图层字幕的"搬字"半边：txt_inserter + **真 osd_text** 对拍"直写参考"。
#        这段原来写在 top 里（没法仿真）⇒ 第一次上板就是"一个字都没有"。
#        判据有牙齿：砍掉"等清行真的起来" ⇒ FAIL；把读地址改回寄存器输出 ⇒ FAIL（整行右移一格）。
run_test tb_txt_inserter "$VIDEO/osd_font16.v" "$VIDEO/osd_text.v" "$VIDEO/txt_inserter.v" || rc=1
# [M9-d] 时间戳带（上电运行时间 HH:MM:SS）：**计时 + 写手**。
#   判据用的是**另一套算法**：tb 自己数总秒数、用整除算时分秒（RTL 是 BCD 进位链）
#   ⇒ 进位错、十位个位接反、'0' 的序号算错 都会被抓出来。
#   还盯两件踩过的事：① 上电第一笔必须是 00:00:00（不等 1 秒）
#                     ② **清行期间一个字都不许写**（写了会被 osd_text 的上电清行擦掉）
#                     ③ 23:59:59 之后必须**封住**（正好 86400 行，不再写）
#   ⚠ 要**两份字模表**都编进来：tb 会把小表和大字库的同一批字**逐行对拍**
run_test tb_ts_writer  "$VIDEO/ts_writer.v" "$VIDEO/osd_font_ts.v" "$VIDEO/osd_font16.v" || rc=1
# [M10d] **参数信息带**写手：把"图号 + 参数名 + 值"拼成**定长 26 个字**的一行。
#   判据：布局逐字对拍、四项各自的值逐档对拍、**定长（值变短时不留上一串的尾巴）**、
#         `i_clr_busy` 还高时一个写都不许发、值一变整串重写、不空转。
#   ★ 牙齿：去掉"定长补齐" ⇒ [7] 抓住；去掉"等 clr_busy" ⇒ [1] 抓住；
#     拿寄存器输出 o_wr_en/o_wr_idx 去判"最后一拍" ⇒ [2] 抓住（整串写两遍）。
run_test tb_param_writer "$VIDEO/param_writer.v" || rc=1
# [M10e] **老化重装节拍**：空闲满 5s 才给一拍；装载器一忙就**清零重数**。
#   ★ 为什么要有它：原来是"自由运转 5s"，而大图重装要 ~6.1s ⇒ 装载器永远在重装
#     ⇒ 按键挤不进去 ⇒ **切不了图**（用户 2026-10-16 报的）。
#   ★ 牙齿：把"忙就清零"去掉 ⇒ [3] 抓到（忙 3 拍和忙 60 拍的窗口不一样了）。
run_test tb_refetch_timer "$MEDIA/refetch_timer.v" || rc=1
# [M10f] **"下一张图"的算法**（正序/反序 + 回绕）：`bmp_loader` 里手动推进 / 自动轮播 /
#   **预取目标** 三处共用它 —— 只反"切"不反"预取" ⇒ 反切过去那张没预取 ⇒ 板上会"卡一下"。
#   ★ 牙齿：把反序的回绕写错（0 不回绕到 cnt-1）⇒ [2] 抓；把反序写成正序 ⇒ [3] 抓。
run_test tb_img_step "$MEDIA/img_step.v" || rc=1
# [M10 · 官方扩展(4)] 画面调节层（亮度 / 对比度）：**逐像素对"规格公式"**（黄金模型独立算）。
#   四条：① **零回归**（×1 + 亮度0 ⇒ 逐位等于输入）② 档位穷举逐值对拍（含两端钳位）
#        ③ **顺序是规格的一部分**（"先对比度后亮度"，错模型必须能区分）④ 判据不空转（钳位真的发生过）
run_test tb_video_adj  "$VIDEO/video_adj.v" || rc=1
# [M10c] 每张图一套亮度/对比度（`ui/param_perimg.v`）：插在 ui_ctrl 与 video_adj 之间。
#   要钉的语义：① 没被单独设过的图 **逐位跟随全局**（零回归）② 在配置模式里、菜单停在那一项、
#   值真变了 ⇒ 才写"当前显示那张图"那一格 ③ **只写那一格** ④ 切图回来还记得
#   ⑤ 菜单项不对不写 ⑥ 不在配置模式不写 ⑦ 亮度/对比度各自独立。
#   ★ 验过牙齿（三处都抓得住）：写表索引写死成图 0 ⇒ FAIL(4)；去掉"必须在配置模式" ⇒ FAIL(1)；
#     去掉"菜单必须停在亮度" ⇒ FAIL(4)。
#   ⚠ 这条判据的 [6] **改过两次**才长牙 —— 前两版都是"改完立刻看输出"，
#     而那时"被误写过"和"跟全局"恰好同值 ⇒ **假绿**。现在改成"先把菜单挪走、再改一次全局"。
run_test tb_param_perimg "$UI/param_perimg.v" || rc=1
# [M11a41] 动图表：默认 / 每文件夹捕获 / flash 恢复
run_test tb_gif_cfg    "$UI/gif_cfg.v" "$UI/state_codec.v" || rc=1
# [M11a6] ★★ **payload 字节编码**（top 不可仿真 ⇒ 抽成 `state_codec` 单独对拍）
#   2026-10-17 的板级事故：`{br,ct,dir,2'b00}` 拼成 9 位 ⇒ 截掉最高位、字段左移一位
#   ⇒ 亮度 +2 读回 4、对比度 X2 读回 0.75。这条判据逐字节钉死。
run_test tb_state_codec "$UI/state_codec.v" || rc=1
# [M9③] 数码管**页号**（KEY3）：短按切页、**长按不许动页号**（只给时间戳开关）。
#   ⚠ "`press_pulse` 不区分短长"这个坑**连踩三次**（KEY4 两次、KEY3 一次）⇒ 这条判据专治它。
run_test tb_page_ctrl  "$UI/page_ctrl.v" "$COMMON/key_press_debounce.v" || rc=1
# [M11a29] LOGO 逐帧推进：GAP/PULSE 宽度、pending 按住间隔、active 落下立即停
run_test tb_logo_anim  "$UI/logo_anim.v" || rc=1
# [M9③] 跑马灯位移生成（**方向可配**）：两个方向逐像素对"规格公式" + 换行复位 + 无缝循环
run_test tb_marquee_gen "$VIDEO/marquee_gen.v" || rc=1
# [M9③] **层序（谁压谁）** —— 任务定义点名要的"混合帧逐像素对拍"：
#   用**真** osd_overlay（参数图标那一路，不需要音频就会覆盖）+ 真 osd_text 搭两层，
#   ① order=0（默认）**逐位等于原来的串联**（零回归）
#   ② order=1 重叠处必须是叠加层的颜色 ③ 不空转（重叠像素必须真的出现）
run_test tb_layer_mix   "$VIDEO/osd_font16.v" "$VIDEO/osd_text.v" "$VIDEO/osd_layer.v" "$VIDEO/osd_wave.v" "$VIDEO/osd_info.v" "$VIDEO/osd_overlay.v" "$VIDEO/layer_mix.v" || rc=1
# [M7] 卡不应答(SD 数据令牌 0xFE 永不来)时必须超时解冻，而不是把 SD 总线锁死 ——
#        这就是"拔卡/接触不良 ⇒ 整机冻住"那条洞的判据（拿掉超时本 tb 会报 FROZEN）
run_test tb_sd_timeout "$COMMON/sd_card_cmd.v" || rc=1
# [M7-2c] 重初始化入口：卡热拔后再插回来必须能恢复 —— 拉一拍 i_reinit 就要回到 S_IDLE
#         重跑整条 SPI 初始化（否则重插的卡处于 SD 模式、我们只说 SPI，永远谈不通）
run_test tb_sd_reinit   "$COMMON/sd_card_sec_read_write.v" || rc=1
# [M7e] ★ "卡插回来 ⇒ 真的能重新谈通" —— 补 tb_sd_reinit 的盲区 ★
#         tb_sd_reinit 把 sd_card_cmd 换成了"无条件 ack"的假命令层，只验了一个模块；
#         本 tb 把 sd_card_cmd + sd_card_sec_read_write 按 sd_card_top 的接法连起来，
#         配一张讲规矩的字节级假卡（CMD0 之前必须给过 ≥74 个 CS 高时钟）
#         ⇒ 拔卡 → 插回来 + 一拍 i_reinit 必须能重新初始化并读回数据。
#         拿掉 sd_card_top 里 i_reinit → sd_card_cmd 那条线（= M7d 的写法），本 tb 会 FAIL。
run_test tb_sd_probe    "$COMMON/sd_card_cmd.v" "$COMMON/sd_card_sec_read_write.v" || rc=1
# [M7f] ★ "读失败不许把播放位置丢掉" ★（板级：拔插后要等"已听过的时长"才回到原位）
#         一笔读失败（空扇区）时，wav_player 原来回 P_IDLE = 清空 FIFO + 拨回第一簇
#         + 重新解 WAV 头 ⇒ **整首歌从头重来**。判据：断供恢复后读侧出的 L 不许跳回头。
#         改回 `p_st <= P_IDLE` 两条中的任意一条，本 tb 会报 position was LOST。
run_test tb_wav_recover "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
# [M7g] ★ 真 bmp_loader + 真 frame_store + 显示读侧（整链）★
#        之前两条 tb 各覆盖一半：tb_bmp_loader 的 frame_store 是**假的**、
#        tb_frame_store 的装载方是"随便推一串词" ⇒ **两者的交接从没一起跑过**。
#        本 tb 判据：A 每张图写进 SDRAM 的整帧 == 黄金模型；B **每一帧被显示出来的内容**
#        == 该图号黄金模型。SDRAM 侧建了**写延迟**（真核不是当拍落盘）——
#        这也顺带记录了一件事：write_finish 只表示"写命令都发出去了"，不等于数据已落盘。
# [M7j] ★ WAV 头格式必须**真校验** ★（板级：切到某一首直接 2 倍速）
#         H_FMT 原来只检查 fmt 里第 1/3/15 个字节是不是 0，**采样率看都没看**，
#         而且 hdr_bad 没人读 ⇒ 等于不校验；而播放端写死 48kHz/每拍 4 字节一对 L/R
#         ⇒ 24kHz / 单声道 / 8bit 一律静默播成 2 倍速。
#         判据：好的能放；24000Hz / 单声道 / 8bit 必须"格式位置 1 且零采样"；
#               18 字节 fmt（带 cbSize）仍能正常放（多出的字节要跳过）。
run_test tb_wav_fmt    "$MEDIA/wav_player.v" "$IP/afifo_16_32_256.v" || rc=1
# [M7p] ★ 拔卡那一瞬间的"短扇区"（给前半截 + 给 end）绝不许被当成完整帧提交 ★
#      板级现象（2026-10-12）：拔卡正好落在装载中途 ⇒ 下一张图**上半张乱码、下半张正常**
#      （写侧做过垂直翻转 ⇒ 先收进来的行落在下半张），而且**失败码还是 A**。
#      根因：B_RD / B_FATRD 收到 i_sec_read_end 就推进游标，**从不校验收回来几个字节**
#      ⇒ sec_ram 里上一笔扇区的旧字节被当像素写进帧；而 wcnt 照样数到 FRAME_WORDS
#      ⇒ S_DRAIN 守卫拦不住 ⇒ S_DONE 提交上屏。
#      判据：注入一笔"只给 100 字节"的扇区 ⇒
#        ① 写入 SDRAM 的整帧仍必须 == 黄金模型（判据 A）
#        ② 不许有脏内容被显示出去（判据 B）
#        ③ 失败码必须是 3（扇区读异常）—— 读到 A 就说明装载器没发现扇区不全
#      两跑：默认（注入）+short_at=0（零回归，证明加的两个校验在扇区收满时完全不改变行为）
run_test tb_bmp_chain   "$MEDIA/fat32_read.v" "$MEDIA/bmp_loader.v" "$MEDIA/img_step.v" "$COMMON/key_press_debounce.v" "$MEM/frame_store.v" "$IP/afifo_16_32_256.v" "$IP/afifo_32_16_256.v" || rc=1
EXTRA="+short_at=0" run_test tb_bmp_chain "$MEDIA/fat32_read.v" "$MEDIA/bmp_loader.v" "$MEDIA/img_step.v" "$COMMON/key_press_debounce.v" "$MEM/frame_store.v" "$IP/afifo_16_32_256.v" "$IP/afifo_32_16_256.v" || rc=1

# 判据：两条 PASS 都出现，且日志里没有 FAIL / 编译加载错误
passes=$(grep -c ' : PASS' "$LOG")
echo ""
if [ "$passes" -ne "$TESTS" ] || grep -qE 'FAIL|Error loading|: \*\* Error' "$LOG"; then
    echo "==> 未全部通过：PASS $passes/$TESTS（完整输出见 sim/sim.log）"
    exit 1
fi
echo "==> 全部 PASS：$passes/$TESTS（完整输出见 sim/sim.log）"
exit $rc
