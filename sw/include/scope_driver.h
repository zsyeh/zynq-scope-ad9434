#ifndef SCOPE_DRIVER_H
#define SCOPE_DRIVER_H

#include <stdint.h>
#include <stddef.h>
#include "scope_regs.h"

#ifdef __cplusplus
extern "C" {
#endif

typedef struct {
    volatile uint32_t *regs;      /* Mapped AXI4-Lite control registers */
    volatile uint16_t *ch1_buf;   /* Mapped DDR3 waveform buffer for CH1 */
    volatile uint16_t *ch2_buf;   /* Mapped DDR3 waveform buffer for CH2 */
    uint32_t           ch1_phys;  /* Physical DDR3 address for CH1 */
    uint32_t           ch2_phys;  /* Physical DDR3 address for CH2 */
    size_t             buf_bytes; /* Mapped size per channel */
    int                mem_fd;    /* /dev/mem fd on Linux (-1 on bare-metal) */
    uint32_t           sample_rate_hz; /* 250000000 or 500000000 */
} scope_dev_t;

typedef struct {
    uint8_t  best_tap[12];
    uint8_t  window_width[12];
    int      cal_ok;
} scope_eye_cal_t;

typedef struct {
    uint8_t  ch_mask;        /* bit0=CH1, bit1=CH2 */
    uint8_t  trig_src;       /* TRIG_SRC_* */
    uint8_t  trig_edge;      /* 0=Rise, 1=Fall, 2=Both */
    uint8_t  decim_mode;     /* DECIM_MODE_* */
    uint32_t decim_ratio;    /* 1..65536 */
    uint16_t trig_level;
    uint16_t trig_hyst;
    uint16_t pre_beats;      /* 0..1023 (x4 samples) */
    uint32_t post_beats;     /* 1..4M   (x4 samples) */
} scope_acq_cfg_t;

/* Lifecycle */
int  scope_open_linux(scope_dev_t *dev, uint32_t ctrl_phys,
                      uint32_t ch1_phys, uint32_t ch2_phys, size_t buf_bytes);
int  scope_open_baremetal(scope_dev_t *dev, uintptr_t ctrl_base,
                          uintptr_t ch1_base, uintptr_t ch2_base, size_t buf_bytes);
void scope_close(scope_dev_t *dev);

/* Low-level MMIO */
static inline uint32_t scope_rd(const scope_dev_t *dev, uint32_t off) {
    return dev->regs[off >> 2];
}
static inline void scope_wr(scope_dev_t *dev, uint32_t off, uint32_t val) {
    dev->regs[off >> 2] = val;
}

/* AD9434 3-wire SPI */
int  scope_spi_write(scope_dev_t *dev, uint8_t cs_mask, uint16_t addr, uint8_t val, int auto_xfer);
int  scope_spi_read(scope_dev_t *dev, uint8_t cs_mask, uint16_t addr, uint8_t *val_out);

/* IDELAYE2 & Automated Eye Calibration */
void scope_set_idelay(scope_dev_t *dev, int ch, int bit_idx, uint8_t tap);
void scope_set_idelay_all(scope_dev_t *dev, int ch, uint8_t tap);
int  scope_calibrate_channel(scope_dev_t *dev, int ch, scope_eye_cal_t *res);

/* Full Bring-Up Sequence (FMC_PRSNT -> 250M -> ChipID -> EyeCal -> D5 Check -> 500M) */
int  scope_init_hardware(scope_dev_t *dev, int enable_500msps,
                         scope_eye_cal_t *cal_ch1, scope_eye_cal_t *cal_ch2);

/* Acquisition */
int  scope_configure_acq(scope_dev_t *dev, const scope_acq_cfg_t *cfg);
int  scope_capture_blocking(scope_dev_t *dev, int force_trig, uint32_t timeout_ms,
                            uint8_t *trig_sub_offset_out, uint32_t *status_out);

#ifdef __cplusplus
}
#endif

#endif /* SCOPE_DRIVER_H */
