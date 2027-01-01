#ifndef SCOPE_REGS_H
#define SCOPE_REGS_H

#include <stdint.h>

/* Default AXI4-Lite base address on Zynq PS M_AXI_GP0 */
#define SCOPE_CTRL_BASE_ADDR      0x43C00000UL
#define SCOPE_CTRL_MAP_SIZE       0x00010000UL

/* Default DDR3 waveform buffer addresses (must match reserved Linux/bare-metal RAM) */
#define SCOPE_CH1_DDR_DEFAULT     0x10000000UL
#define SCOPE_CH2_DDR_DEFAULT     0x14000000UL

/* Register Byte Offsets */
#define REG_VERSION               0x000U  /* RO: 0x53430100 ("SC" v1.0.0) */
#define REG_BUILD_TS              0x004U  /* RO: Build timestamp */
#define REG_GLOBAL_CTRL           0x008U  /* RW: Global control */
#define REG_GLOBAL_STAT           0x00CU  /* RO: Global status */
#define REG_IRQ_EN                0x010U  /* RW: Interrupt enable */
#define REG_IRQ_STAT              0x014U  /* RW1C: Interrupt status */

#define REG_SPI_CTRL              0x020U  /* RW/W1P: AD9434 3-wire SPI control */
#define REG_SPI_STAT              0x024U  /* RO: AD9434 SPI status & read data */

#define REG_IDELAY_CTRL           0x030U  /* RW/W1P: IDELAYE2 tap control */
#define REG_IDELAY_STAT           0x034U  /* RO: IDELAYE2 tap readback */
#define REG_PAT_CTRL              0x038U  /* RW: Test pattern checker mode */
#define REG_CH1_PAT_ERR           0x03CU  /* RO: CH1 test pattern error count */
#define REG_CH2_PAT_ERR           0x040U  /* RO: CH2 test pattern error count */

#define REG_DECIM_CTRL            0x050U  /* RW: Decimation ratio & mode */
#define REG_TRIG_CTRL             0x054U  /* RW/W1P: Trigger source/edge/arm/abort/force */
#define REG_TRIG_LEVEL            0x058U  /* RW: [15:0] level, [31:16] hysteresis */
#define REG_ACQ_PRE_BEATS         0x05CU  /* RW: [9:0] pre-trigger beats (x4 samples) */
#define REG_ACQ_POST_BEATS        0x060U  /* RW: [23:0] post-trigger beats (x4 samples) */
#define REG_CH1_BASE_ADDR         0x064U  /* RW: CH1 DDR3 base address */
#define REG_CH2_BASE_ADDR         0x068U  /* RW: CH2 DDR3 base address */
#define REG_FREQ_GATE             0x06CU  /* RW: Frequency counter gate cycles (0=125M) */
#define REG_TRIG_FREQ             0x070U  /* RO: Measured trigger frequency (Hz) */
#define REG_CH1_STAT_MM           0x074U  /* RO: [15:0] min, [31:16] max */
#define REG_CH1_STAT_AVG          0x078U  /* RO: [15:0] avg */
#define REG_CH2_STAT_MM           0x07CU  /* RO: [15:0] min, [31:16] max */
#define REG_CH2_STAT_AVG          0x080U  /* RO: [15:0] avg */
#define REG_DMA1_BEATS            0x084U  /* RO: [23:0] CH1 DMA beats written */
#define REG_DMA2_BEATS            0x088U  /* RO: [23:0] CH2 DMA beats written */

/* REG_GLOBAL_CTRL bits */
#define GCTRL_SOFT_RST            (1U << 0)
#define GCTRL_CLK_OD0_250M        (1U << 1)  /* 1 = 250 MSPS (/2), 0 = 500 MSPS (/1) */
#define GCTRL_SERDES_RST          (1U << 2)
#define GCTRL_SIGNED_FMT          (1U << 3)  /* 0 = offset binary, 1 = signed 2's comp */
#define GCTRL_CH1_EN              (1U << 4)
#define GCTRL_CH2_EN              (1U << 5)
#define GCTRL_RF4_TRIG_SYNC       (1U << 6)  /* 0 = 1kHz cal sqwave, 1 = trig sync out */
#define GCTRL_STAT_CLR            (1U << 7)

/* REG_GLOBAL_STAT bits */
#define GSTAT_FMC_PRSNT_L         (1U << 0)  /* 0 = FMC card present */
#define GSTAT_IDELAYCTRL_RDY      (1U << 1)
#define GSTAT_CH1_CLIP            (1U << 2)
#define GSTAT_CH2_CLIP            (1U << 3)
#define GSTAT_CH1_FIFO_OVF        (1U << 4)
#define GSTAT_CH2_FIFO_OVF        (1U << 5)
#define GSTAT_DMA1_FIFO_OVF       (1U << 6)
#define GSTAT_DMA2_FIFO_OVF       (1U << 7)
#define GSTAT_CH1_PAT_LOCKED      (1U << 8)
#define GSTAT_CH2_PAT_LOCKED      (1U << 9)
#define GSTAT_ACQ_STATE_MASK      (0x7U << 10)
#define GSTAT_ACQ_STATE_SHIFT     10U
#define GSTAT_ACQ_TRIGGERED       (1U << 13)
#define GSTAT_TRIG_SUB_MASK       (0x3U << 14)
#define GSTAT_TRIG_SUB_SHIFT      14U
#define GSTAT_DMA1_BUSY           (1U << 16)
#define GSTAT_DMA2_BUSY           (1U << 17)

/* REG_IRQ_EN / REG_IRQ_STAT bits */
#define IRQ_ACQ_DONE              (1U << 0)
#define IRQ_FIFO_OVF              (1U << 1)

/* REG_SPI_CTRL bits */
#define SPI_CS_CH1                (1U << 13)
#define SPI_CS_CH2                (2U << 13)
#define SPI_CS_BOTH               (3U << 13)
#define SPI_RW_READ               (1U << 15)
#define SPI_AUTO_XFER             (1U << 24)
#define SPI_START                 (1U << 31)

/* REG_SPI_STAT bits */
#define SPI_STAT_RDATA_MASK       0xFFU
#define SPI_STAT_BUSY             (1U << 8)
#define SPI_STAT_DONE             (1U << 9)

/* REG_IDELAY_CTRL bits */
#define IDELAY_CH2_SEL            (1U << 12)
#define IDELAY_LOAD_ALL           (1U << 13)
#define IDELAY_LOAD               (1U << 31)

/* Pattern checker modes (REG_PAT_CTRL) */
#define PAT_MODE_OFF              0U
#define PAT_MODE_CHECKERBOARD     1U
#define PAT_MODE_PN9              2U
#define PAT_MODE_MIDSCALE         3U

/* Decimation modes (REG_DECIM_CTRL [19:18]) */
#define DECIM_MODE_NORMAL         0U
#define DECIM_MODE_BOXCAR         1U
#define DECIM_MODE_PEAK_DETECT    2U

/* Trigger control (REG_TRIG_CTRL) */
#define TRIG_SRC_CH1              0U
#define TRIG_SRC_CH2              1U
#define TRIG_SRC_EXT_RF3          2U
#define TRIG_SRC_AUTO             3U

#define TRIG_EDGE_RISING          (0U << 2)
#define TRIG_EDGE_FALLING         (1U << 2)
#define TRIG_EDGE_BOTH            (2U << 2)

#define TRIG_ACQ_ARM              (1U << 8)
#define TRIG_ACQ_ABORT            (1U << 9)
#define TRIG_FORCE                (1U << 10)

/* AD9434 SPI Register Addresses */
#define AD9434_REG_CHIP_PORT_CFG  0x0000U
#define AD9434_REG_CHIP_ID        0x0001U  /* Expected: 0x6A */
#define AD9434_REG_CHIP_GRADE     0x0002U
#define AD9434_REG_MODES          0x0008U
#define AD9434_REG_TEST_MODE      0x000DU  /* 0x00=Off, 0x01=Midscale, 0x04=Checkerboard, 0x06=PN9 */
#define AD9434_REG_OUTPUT_MODE    0x0014U  /* bit[1:0]: 00=Offset Binary, 01=Two's Complement */
#define AD9434_REG_OUTPUT_DELAY   0x0017U  /* DCO/Data output delay 0..31 (~81 ps/step) */
#define AD9434_REG_TRANSFER       0x00FFU  /* Write 0x01 to commit shadow registers */

#define AD9434_CHIP_ID_EXPECTED   0x6AU

#endif /* SCOPE_REGS_H */
