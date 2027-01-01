/*==============================================================================
 * scope_baremetal_main.c
 * Vitis Bare-Metal (Standalone BSP) bring-up & acquisition firmware for
 * XAVIER-001 (XC7Z020-CLG484) + BTB-FMC Carrier + Dual AD9434BCPZ-500 (adeh).
 *
 * Performs full hardware bring-up over UART0 console:
 *   1. Verifies PL firmware signature, FMC presence, and IDELAYCTRL lock
 *   2. Reads AD9434 Chip ID (0x01 == 0x6A) on both CH1 & CH2 at 250 MSPS
 *   3. Runs 24-lane IDELAYE2 Checkerboard + PN9 eye calibration at 250 MSPS
 *   4. Switches CDCM61002 CLK_OD0 -> 0 (500 MSPS) and re-calibrates
 *   5. Captures dual-channel triggered frames into DDR3 and prints live stats
 *============================================================================*/

#include <stdio.h>
#include "xil_printf.h"
#include "xil_cache.h"
#include "sleep.h"
#include "scope_driver.h"

int main(void) {
    scope_dev_t dev;
    scope_eye_cal_t cal_ch1, cal_ch2;

    xil_printf("\r\n========================================================\r\n");
    xil_printf(" Dual AD9434BCPZ-500 500 MSPS Oscilloscope (Bare-Metal)\r\n");
    xil_printf(" Target: XAVIER-001 (XC7Z020-CLG484) + BTB-FMC + adeh\r\n");
    xil_printf("========================================================\r\n");

    scope_open_baremetal(&dev,
                         SCOPE_CTRL_BASE_ADDR,
                         SCOPE_CH1_DDR_DEFAULT,
                         SCOPE_CH2_DDR_DEFAULT,
                         16U * 1024U * 1024U);

    uint32_t ver  = scope_rd(&dev, REG_VERSION);
    uint32_t ts   = scope_rd(&dev, REG_BUILD_TS);
    uint32_t stat = scope_rd(&dev, REG_GLOBAL_STAT);
    xil_printf("[INFO] PL Version = 0x%08X, Build = 0x%08X, GlobalStat = 0x%08X\r\n",
               (unsigned)ver, (unsigned)ts, (unsigned)stat);

    xil_printf("[INFO] Initializing AD9434 & running 250->500 MSPS eye calibration...\r\n");
    int rc = scope_init_hardware(&dev, 1, &cal_ch1, &cal_ch2);
    if (rc != 0) {
        xil_printf("[WARN] 500 MSPS init returned rc=%d, retrying at 250 MSPS...\r\n", rc);
        rc = scope_init_hardware(&dev, 0, &cal_ch1, &cal_ch2);
    }

    if (rc == 0) {
        xil_printf("[PASS] Hardware ready at %u MSPS!\r\n",
                   (unsigned)(dev.sample_rate_hz / 1000000U));
        xil_printf("       CH1 IDELAY center=%u (window=%u taps)\r\n",
                   cal_ch1.best_tap[0], cal_ch1.window_width[0]);
        xil_printf("       CH2 IDELAY center=%u (window=%u taps)\r\n",
                   cal_ch2.best_tap[0], cal_ch2.window_width[0]);
    } else {
        xil_printf("[ERR ] Hardware init failed with rc=%d (check FMC_PRSNT / 25MHz XTAL / SPI)\r\n", rc);
        xil_printf("       Entering register monitor loop.\r\n");
        while (1) {
            sleep(2);
            xil_printf("[MON ] STAT=0x%08X\r\n", (unsigned)scope_rd(&dev, REG_GLOBAL_STAT));
        }
    }

    /* Configure continuous dual-channel triggered capture: 1024 pre + 3072 post = 4096 samples/ch */
    scope_acq_cfg_t cfg = {
        .ch_mask     = 0x03U,
        .trig_src    = TRIG_SRC_CH1,
        .trig_edge   = 0U, /* Rising */
        .decim_mode  = DECIM_MODE_NORMAL,
        .decim_ratio = 1U,
        .trig_level  = 0x0800U,
        .trig_hyst   = 0x0020U,
        .pre_beats   = 256U,
        .post_beats  = 768U
    };
    scope_configure_acq(&dev, &cfg);

    uint32_t frame = 0;
    while (1) {
        uint8_t trig_sub = 0;
        uint32_t acq_st  = 0;
        int cap_rc = scope_capture_blocking(&dev, 0, 500, &trig_sub, &acq_st);
        if (cap_rc != 0) {
            /* Auto-trigger fallback */
            cap_rc = scope_capture_blocking(&dev, 1, 200, &trig_sub, &acq_st);
        }

        uint32_t freq   = scope_rd(&dev, REG_TRIG_FREQ);
        uint32_t c1_mm  = scope_rd(&dev, REG_CH1_STAT_MM);
        uint32_t c1_avg = scope_rd(&dev, REG_CH1_STAT_AVG) & 0xFFFFU;
        uint32_t c2_mm  = scope_rd(&dev, REG_CH2_STAT_MM);
        uint32_t c2_avg = scope_rd(&dev, REG_CH2_STAT_AVG) & 0xFFFFU;

        xil_printf("[CAP #%04u] rc=%d sub=%u freq=%u Hz | CH1[%u..%u avg=%u s0=%u] | CH2[%u..%u avg=%u s0=%u]\r\n",
                   (unsigned)frame++,
                   cap_rc,
                   (unsigned)trig_sub,
                   (unsigned)freq,
                   (unsigned)(c1_mm & 0xFFFFU), (unsigned)(c1_mm >> 16), (unsigned)c1_avg,
                   (unsigned)dev.ch1_buf[0],
                   (unsigned)(c2_mm & 0xFFFFU), (unsigned)(c2_mm >> 16), (unsigned)c2_avg,
                   (unsigned)dev.ch2_buf[0]);
        sleep(1);
    }

    return 0;
}
