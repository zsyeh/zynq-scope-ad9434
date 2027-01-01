#include "scope_driver.h"
#include <stdio.h>
#include <string.h>

#if defined(__linux__)
#include <fcntl.h>
#include <unistd.h>
#include <sys/mman.h>
static void scope_delay_us(uint32_t us) { usleep(us); }
#else
/* Vitis Bare-metal (Xilinx Standalone BSP) */
#include "sleep.h"
#include "xil_cache.h"
static void scope_delay_us(uint32_t us) { usleep(us); }
#endif

int scope_open_baremetal(scope_dev_t *dev, uintptr_t ctrl_base,
                         uintptr_t ch1_base, uintptr_t ch2_base, size_t buf_bytes) {
    memset(dev, 0, sizeof(*dev));
    dev->regs           = (volatile uint32_t *)ctrl_base;
    dev->ch1_buf        = (volatile uint16_t *)ch1_base;
    dev->ch2_buf        = (volatile uint16_t *)ch2_base;
    dev->ch1_phys       = (uint32_t)ch1_base;
    dev->ch2_phys       = (uint32_t)ch2_base;
    dev->buf_bytes      = buf_bytes;
    dev->mem_fd         = -1;
    dev->sample_rate_hz = 250000000U;
    return 0;
}

#if defined(__linux__)
int scope_open_linux(scope_dev_t *dev, uint32_t ctrl_phys,
                     uint32_t ch1_phys, uint32_t ch2_phys, size_t buf_bytes) {
    memset(dev, 0, sizeof(*dev));
    dev->mem_fd = open("/dev/mem", O_RDWR | O_SYNC);
    if (dev->mem_fd < 0) return -1;

    void *r = mmap(NULL, SCOPE_CTRL_MAP_SIZE, PROT_READ | PROT_WRITE,
                   MAP_SHARED, dev->mem_fd, ctrl_phys);
    if (r == MAP_FAILED) { close(dev->mem_fd); return -2; }

    void *b1 = mmap(NULL, buf_bytes, PROT_READ | PROT_WRITE,
                    MAP_SHARED, dev->mem_fd, ch1_phys);
    void *b2 = mmap(NULL, buf_bytes, PROT_READ | PROT_WRITE,
                    MAP_SHARED, dev->mem_fd, ch2_phys);
    if (b1 == MAP_FAILED || b2 == MAP_FAILED) {
        munmap(r, SCOPE_CTRL_MAP_SIZE);
        if (b1 != MAP_FAILED) munmap(b1, buf_bytes);
        if (b2 != MAP_FAILED) munmap(b2, buf_bytes);
        close(dev->mem_fd);
        return -3;
    }

    dev->regs           = (volatile uint32_t *)r;
    dev->ch1_buf        = (volatile uint16_t *)b1;
    dev->ch2_buf        = (volatile uint16_t *)b2;
    dev->ch1_phys       = ch1_phys;
    dev->ch2_phys       = ch2_phys;
    dev->buf_bytes      = buf_bytes;
    dev->sample_rate_hz = 250000000U;
    return 0;
}

void scope_close(scope_dev_t *dev) {
    if (dev->mem_fd >= 0) {
        if (dev->regs)    munmap((void *)dev->regs, SCOPE_CTRL_MAP_SIZE);
        if (dev->ch1_buf) munmap((void *)dev->ch1_buf, dev->buf_bytes);
        if (dev->ch2_buf) munmap((void *)dev->ch2_buf, dev->buf_bytes);
        close(dev->mem_fd);
        dev->mem_fd = -1;
    }
}
#else
void scope_close(scope_dev_t *dev) { (void)dev; }
#endif

static int spi_wait_idle(scope_dev_t *dev) {
    for (int i = 0; i < 10000; ++i) {
        if ((scope_rd(dev, REG_SPI_STAT) & SPI_STAT_BUSY) == 0) return 0;
        scope_delay_us(1);
    }
    return -1;
}

int scope_spi_write(scope_dev_t *dev, uint8_t cs_mask, uint16_t addr, uint8_t val, int auto_xfer) {
    if (spi_wait_idle(dev) != 0) return -1;
    uint32_t cmd = ((uint32_t)(addr & 0x1FFFU)) |
                   (((uint32_t)(cs_mask & 0x3U)) << 13) |
                   (((uint32_t)val) << 16) |
                   (auto_xfer ? SPI_AUTO_XFER : 0U) |
                   SPI_START;
    scope_wr(dev, REG_SPI_CTRL, cmd);
    return spi_wait_idle(dev);
}

int scope_spi_read(scope_dev_t *dev, uint8_t cs_mask, uint16_t addr, uint8_t *val_out) {
    if (spi_wait_idle(dev) != 0) return -1;
    uint32_t cmd = ((uint32_t)(addr & 0x1FFFU)) |
                   (((uint32_t)(cs_mask & 0x3U)) << 13) |
                   SPI_RW_READ |
                   SPI_START;
    scope_wr(dev, REG_SPI_CTRL, cmd);
    if (spi_wait_idle(dev) != 0) return -1;
    *val_out = (uint8_t)(scope_rd(dev, REG_SPI_STAT) & SPI_STAT_RDATA_MASK);
    return 0;
}

void scope_set_idelay(scope_dev_t *dev, int ch, int bit_idx, uint8_t tap) {
    uint32_t v = ((uint32_t)(tap & 0x1FU)) |
                 (((uint32_t)(bit_idx & 0xFU)) << 8) |
                 (ch ? IDELAY_CH2_SEL : 0U) |
                 IDELAY_LOAD;
    scope_wr(dev, REG_IDELAY_CTRL, v);
}

void scope_set_idelay_all(scope_dev_t *dev, int ch, uint8_t tap) {
    uint32_t v = ((uint32_t)(tap & 0x1FU)) |
                 (ch ? IDELAY_CH2_SEL : 0U) |
                 IDELAY_LOAD_ALL |
                 IDELAY_LOAD;
    scope_wr(dev, REG_IDELAY_CTRL, v);
}

int scope_calibrate_channel(scope_dev_t *dev, int ch, scope_eye_cal_t *res) {
    uint8_t cs = ch ? 0x2U : 0x1U;
    uint32_t err_reg = ch ? REG_CH2_PAT_ERR : REG_CH1_PAT_ERR;
    uint32_t lock_bit = ch ? GSTAT_CH2_PAT_LOCKED : GSTAT_CH1_PAT_LOCKED;

    /* Put AD9434 into Checkerboard test pattern (0x0D = 0x04) + Transfer */
    if (scope_spi_write(dev, cs, AD9434_REG_TEST_MODE, 0x04U, 1) != 0) return -1;

    /* Enable hardware Checkerboard checker on selected channel */
    uint32_t pat_val = ch ? (PAT_MODE_CHECKERBOARD << 2) : PAT_MODE_CHECKERBOARD;
    scope_wr(dev, REG_PAT_CTRL, pat_val);

    /* Sweep taps 0..31 across all 12 lanes together to find widest error-free eye */
    int pass[32];
    for (int t = 0; t < 32; ++t) {
        scope_set_idelay_all(dev, ch, (uint8_t)t);
        scope_delay_us(10);
        uint32_t gctrl = scope_rd(dev, REG_GLOBAL_CTRL);
        scope_wr(dev, REG_GLOBAL_CTRL, gctrl | GCTRL_STAT_CLR);
        scope_delay_us(200); /* Check ~50k-100k samples */
        uint32_t st = scope_rd(dev, REG_GLOBAL_STAT);
        uint32_t ec = scope_rd(dev, err_reg);
        pass[t] = ((st & lock_bit) != 0U) && (ec == 0U);
    }

    /* Find longest contiguous passing window */
    int best_start = 0, best_len = 0, cur_start = -1, cur_len = 0;
    for (int t = 0; t < 32; ++t) {
        if (pass[t]) {
            if (cur_start < 0) cur_start = t;
            cur_len++;
            if (cur_len > best_len) {
                best_len   = cur_len;
                best_start = cur_start;
            }
        } else {
            cur_start = -1;
            cur_len   = 0;
        }
    }

    uint8_t center = (uint8_t)(best_start + best_len / 2);
    scope_set_idelay_all(dev, ch, center);

    if (res) {
        for (int b = 0; b < 12; ++b) {
            res->best_tap[b]     = center;
            res->window_width[b] = (uint8_t)best_len;
        }
        res->cal_ok = (best_len >= 3) ? 1 : 0;
    }

    /* Verify with PN9 test pattern (0x0D = 0x06) at locked eye center */
    scope_spi_write(dev, cs, AD9434_REG_TEST_MODE, 0x06U, 1);
    scope_wr(dev, REG_PAT_CTRL, ch ? (PAT_MODE_PN9 << 2) : PAT_MODE_PN9);
    scope_delay_us(10);
    scope_wr(dev, REG_GLOBAL_CTRL, scope_rd(dev, REG_GLOBAL_CTRL) | GCTRL_STAT_CLR);
    scope_delay_us(300);
    uint32_t pn9_err = scope_rd(dev, err_reg);

    /* Restore normal ADC sampling mode (0x0D = 0x00) */
    scope_spi_write(dev, cs, AD9434_REG_TEST_MODE, 0x00U, 1);
    scope_wr(dev, REG_PAT_CTRL, 0U);

    return (best_len >= 3 && pn9_err == 0U) ? 0 : -2;
}

int scope_init_hardware(scope_dev_t *dev, int enable_500msps,
                        scope_eye_cal_t *cal_ch1, scope_eye_cal_t *cal_ch2) {
    /* 1. Verify PL firmware signature & FMC presence */
    uint32_t ver = scope_rd(dev, REG_VERSION);
    if ((ver & 0xFFFF0000U) != 0x53430000U) return -10;

    uint32_t st = scope_rd(dev, REG_GLOBAL_STAT);
    if ((st & GSTAT_FMC_PRSNT_L) != 0U) return -11; /* FMC card not seated */
    if ((st & GSTAT_IDELAYCTRL_RDY) == 0U) return -12;

    /* 2. Safe startup at 250 MSPS (CLK_OD0 = 1), Offset Binary, Both channels enabled */
    scope_wr(dev, REG_GLOBAL_CTRL, GCTRL_CLK_OD0_250M | GCTRL_CH1_EN | GCTRL_CH2_EN);
    dev->sample_rate_hz = 250000000U;
    scope_delay_us(1000);

    /* 3. Read AD9434 Chip ID (0x01 == 0x6A) on both CH1 and CH2 */
    uint8_t id1 = 0, id2 = 0;
    if (scope_spi_read(dev, 0x1U, AD9434_REG_CHIP_ID, &id1) != 0 || id1 != AD9434_CHIP_ID_EXPECTED)
        return -20;
    if (scope_spi_read(dev, 0x2U, AD9434_REG_CHIP_ID, &id2) != 0 || id2 != AD9434_CHIP_ID_EXPECTED)
        return -21;

    /* Configure Offset Binary output format (0x14 = 0x00) on both ADCs */
    scope_spi_write(dev, 0x3U, AD9434_REG_OUTPUT_MODE, 0x00U, 1);

    /* 4. Calibrate 24 LVDS lanes at 250 MSPS (also validates CH1 D5 inversion via Checkerboard+PN9) */
    if (scope_calibrate_channel(dev, 0, cal_ch1) != 0) return -30;
    if (scope_calibrate_channel(dev, 1, cal_ch2) != 0) return -31;

    /* 5. Optionally switch CDCM61002 CLK_OD0 = 0 (500 MSPS), pulse SERDES_RST, and re-calibrate */
    if (enable_500msps) {
        scope_wr(dev, REG_GLOBAL_CTRL, GCTRL_SERDES_RST | GCTRL_CH1_EN | GCTRL_CH2_EN);
        scope_delay_us(500);
        scope_wr(dev, REG_GLOBAL_CTRL, GCTRL_CH1_EN | GCTRL_CH2_EN);
        dev->sample_rate_hz = 500000000U;
        scope_delay_us(500);

        if (scope_calibrate_channel(dev, 0, cal_ch1) != 0) return -40;
        if (scope_calibrate_channel(dev, 1, cal_ch2) != 0) return -41;
    }

    return 0;
}

int scope_configure_acq(scope_dev_t *dev, const scope_acq_cfg_t *cfg) {
    uint32_t gctrl = scope_rd(dev, REG_GLOBAL_CTRL);
    gctrl = (gctrl & ~(GCTRL_CH1_EN | GCTRL_CH2_EN)) |
            ((cfg->ch_mask & 0x1U) ? GCTRL_CH1_EN : 0U) |
            ((cfg->ch_mask & 0x2U) ? GCTRL_CH2_EN : 0U);
    scope_wr(dev, REG_GLOBAL_CTRL, gctrl);

    uint32_t decim = (cfg->decim_ratio & 0x1FFFFU) | (((uint32_t)(cfg->decim_mode & 0x3U)) << 18);
    scope_wr(dev, REG_DECIM_CTRL, decim);

    uint32_t tctrl = (cfg->trig_src & 0x3U) | (((uint32_t)(cfg->trig_edge & 0x3U)) << 2);
    scope_wr(dev, REG_TRIG_CTRL, tctrl);
    scope_wr(dev, REG_TRIG_LEVEL, ((uint32_t)cfg->trig_hyst << 16) | cfg->trig_level);
    scope_wr(dev, REG_ACQ_PRE_BEATS, cfg->pre_beats & 0x3FFU);
    scope_wr(dev, REG_ACQ_POST_BEATS, cfg->post_beats & 0xFFFFFFU);
    scope_wr(dev, REG_CH1_BASE_ADDR, dev->ch1_phys);
    scope_wr(dev, REG_CH2_BASE_ADDR, dev->ch2_phys);
    return 0;
}

int scope_capture_blocking(scope_dev_t *dev, int force_trig, uint32_t timeout_ms,
                           uint8_t *trig_sub_offset_out, uint32_t *status_out) {
    /* Clear IRQ status and arm */
    scope_wr(dev, REG_IRQ_STAT, IRQ_ACQ_DONE | IRQ_FIFO_OVF);
    uint32_t tctrl = scope_rd(dev, REG_TRIG_CTRL) & 0xFU;
    scope_wr(dev, REG_TRIG_CTRL, tctrl | TRIG_ACQ_ARM);

    if (force_trig) {
        scope_delay_us(50);
        scope_wr(dev, REG_TRIG_CTRL, tctrl | TRIG_FORCE);
    }

    for (uint32_t ms = 0; ms < timeout_ms; ++ms) {
        uint32_t irq = scope_rd(dev, REG_IRQ_STAT);
        if (irq & IRQ_ACQ_DONE) {
            uint32_t st = scope_rd(dev, REG_GLOBAL_STAT);
            if (trig_sub_offset_out)
                *trig_sub_offset_out = (uint8_t)((st & GSTAT_TRIG_SUB_MASK) >> GSTAT_TRIG_SUB_SHIFT);
            if (status_out) *status_out = st;
#if !defined(__linux__)
            Xil_DCacheInvalidateRange((INTPTR)dev->ch1_phys, dev->buf_bytes);
            Xil_DCacheInvalidateRange((INTPTR)dev->ch2_phys, dev->buf_bytes);
#endif
            return 0;
        }
        scope_delay_us(1000);
    }
    scope_wr(dev, REG_TRIG_CTRL, tctrl | TRIG_ACQ_ABORT);
    return -1;
}
