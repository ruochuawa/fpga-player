`ifndef V2_DISPLAY_PARAMS_VH
`define V2_DISPLAY_PARAMS_VH

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_H_ACTIVE     640
`define V2_H_FP         16
`define V2_H_SYNC       96
`define V2_H_BP         48
`define V2_V_ACTIVE     480
`define V2_V_FP         10
`define V2_V_SYNC       2
`define V2_V_BP         33
`define V2_HS_POL       1'b0
`define V2_VS_POL       1'b0

`define V2_H_TOTAL      (`V2_H_ACTIVE + `V2_H_FP + `V2_H_SYNC + `V2_H_BP)   // 800
`define V2_V_TOTAL      (`V2_V_ACTIVE + `V2_V_FP + `V2_V_SYNC + `V2_V_BP)   // 525

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_PIX_CLK_HZ   25000000

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_FRAME_PIXELS (`V2_H_ACTIVE * `V2_V_ACTIVE)     // 307200
`define V2_BUF0_ADDR    24'd0
`define V2_BUF1_ADDR    (1 * `V2_FRAME_PIXELS)
`define V2_BUF2_ADDR    (2 * `V2_FRAME_PIXELS)
`define V2_BUF3_ADDR    (3 * `V2_FRAME_PIXELS)

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_AUDIO_FS     48000
`define V2_ACR_N        6144

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_CYCLE_SEL_W      2
`define V2_CYCLE_TRIM_W     8
`define V2_CYCLE_FRAMES_W   20
`define V2_DISP_MODE_W      1
`define V2_OSD_EN_W         1
`define V2_AV_LINK_W        1

`define V2_CYCLE_SEC0       2
`define V2_CYCLE_SEC1       4
`define V2_CYCLE_SEC2       8
`define V2_CYCLE_SEC3       16
`define V2_CYCLE_FRAMES_MIN 60
`define V2_CYCLE_FRAMES_MAX 1920

// ---------------------------------------------------------------------------
// b_0 = 0 ; b_{k+1} = min(b_k + STEP, V2_TRANS_W)
// ---------------------------------------------------------------------------
`define V2_TRANS_W      `V2_H_ACTIVE
`define V2_TRANS_STEP   27

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_OSD_COLS      320
`define V2_OSD_PIX_PER_COL 2
`define V2_OSD_BAND_H    80
`define V2_OSD_RAM_DEPTH 1024
`define V2_OSD_SMP_PER_FRAME 807
`define V2_OSD_ALPHA_SH 2
`define V2_OSD_GAIN_SH   8

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_M9_MAX_CH    64
`define V2_M9_CELL_W    16
`define V2_M9_CELL_H    16
`define V2_M9_SCALE     1
`define V2_M9_BAND_ROW  86
`define V2_M9_TEXT_RGB  24'hFFFFFF
// `define V2_M9_COLOR_ONE

`define V2_M9_SCROLL_PX_PER_SEC 60
// `define V2_M9_SCROLL_OFF
`define V2_TXT_CLUS_NONE 28'hFFFFFFF
`define V2_M9_GLYPH_W  10
`define V2_M9_CP_NONE   16'hFFFF

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_M9_TS_BAND_ROW  456
`define V2_M9_TS_X_OFF     10'd504
`define V2_M9_TS_MAX_CH    8
`define V2_M9_TS_TICK_DIV  25_000_000
`define V2_M9_TS_TEXT_RGB  24'hFF00FF
`define V2_M9_TS_BOLD       1

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_ADJ_BR_STEP   16
`define V2_ADJ_BR_DFLT   0
`define V2_ADJ_CT_DFLT   1

`define V2_VOL_DFLT      3'd3

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_M10D_ROW1      458
`define V2_M10D_ROW2      440
`define V2_M10D_X_OFF     10'd8
`define V2_M10D_W1        12
`define V2_M10D_W2        16
`define V2_M10D_MAX_CH    16
`define V2_M10D_TEXT_RGB  24'hFF0000
`define V2_M10D_BOLD      1
`define V2_M10D_CELL_W    16
`define V2_M10D_SCALE     1
`define V2_M10D_VSTEP     1

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_FLASH_SCK_HZ    6_250_000
`define V2_FLASH_POLL_MS   1000

// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
// ---------------------------------------------------------------------------
`define V2_STATE_BOOT_MS     2
`define V2_STATE_BOOT_CYC   (50_000_000/1000*`V2_STATE_BOOT_MS)
`define V2_STATE_SETTLE_MS   1000
`define V2_STATE_SETTLE_CYC  (50_000_000/1000*`V2_STATE_SETTLE_MS)
`define V2_STATE_A_BASE      24'h000000
`define V2_STATE_B_BASE      24'h001000

`define V2_NUM_PAGES      3            // P0 ~ P2

`endif
