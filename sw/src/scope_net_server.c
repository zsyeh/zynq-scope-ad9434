/*==============================================================================
 * scope_net_server.c
 * Lightweight Gigabit Ethernet TCP waveform streaming & control server.
 * Supports Linux POSIX sockets (and compiles cleanly with --sim loopback mode
 * for host testing without hardware).
 *
 * Binary Frame Header (32 bytes, little-endian):
 *   [0..3]   magic           = 0x53435045 ("SCPE")
 *   [4]      ch_mask         (bit0=CH1, bit1=CH2)
 *   [5]      trig_sub_offset (0..3)
 *   [6]      decim_mode      (0=Normal, 1=Boxcar, 2=Peak-Detect)
 *   [7]      flags           (bit0=signed_fmt, bit1=ch1_clip, bit2=ch2_clip, bit3=ovf)
 *   [8..11]  sample_rate_hz  (250000000 or 500000000)
 *   [12..15] decim_ratio     (1..65536)
 *   [16..19] samples_per_ch  (total 16-bit samples per enabled channel)
 *   [20..23] trig_freq_hz    (measured trigger frequency)
 *   [24..27] seq_num         (incrementing frame counter)
 *   [28..31] reserved        (0)
 * Followed by:
 *   - If ch_mask & 1: samples_per_ch * uint16_t (CH1)
 *   - If ch_mask & 2: samples_per_ch * uint16_t (CH2)
 *============================================================================*/

#include "scope_driver.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <math.h>
#include <unistd.h>
#include <arpa/inet.h>
#include <sys/socket.h>

#define SCOPE_FRAME_MAGIC 0x53435045U

typedef struct __attribute__((packed)) {
    uint32_t magic;
    uint8_t  ch_mask;
    uint8_t  trig_sub_offset;
    uint8_t  decim_mode;
    uint8_t  flags;
    uint32_t sample_rate_hz;
    uint32_t decim_ratio;
    uint32_t samples_per_ch;
    uint32_t trig_freq_hz;
    uint32_t seq_num;
    uint32_t reserved;
} scope_frame_hdr_t;

static int send_all(int fd, const void *buf, size_t len) {
    const uint8_t *p = (const uint8_t *)buf;
    while (len > 0) {
        ssize_t n = send(fd, p, len, 0);
        if (n <= 0) return -1;
        p   += (size_t)n;
        len -= (size_t)n;
    }
    return 0;
}

int main(int argc, char **argv) {
    int port = 5050;
    int sim_mode = 0;
    int rate_500m = 1;

    for (int i = 1; i < argc; ++i) {
        if (strcmp(argv[i], "--sim") == 0) sim_mode = 1;
        else if (strcmp(argv[i], "--250m") == 0) rate_500m = 0;
        else if (strcmp(argv[i], "--port") == 0 && i + 1 < argc) port = atoi(argv[++i]);
    }

    scope_dev_t dev;
    uint16_t *sim_ch1 = NULL, *sim_ch2 = NULL;
    const uint32_t samples = 4096;

    if (sim_mode) {
        sim_ch1 = (uint16_t *)malloc(samples * sizeof(uint16_t));
        sim_ch2 = (uint16_t *)malloc(samples * sizeof(uint16_t));
        printf("[scope_net_server] Running in --sim loopback mode on TCP port %d\n", port);
    } else {
        if (scope_open_linux(&dev, SCOPE_CTRL_BASE_ADDR,
                             SCOPE_CH1_DDR_DEFAULT, SCOPE_CH2_DDR_DEFAULT,
                             16 * 1024 * 1024) != 0) {
            fprintf(stderr, "Failed to open /dev/mem (run as root on Zynq Linux or use --sim)\n");
            return 1;
        }
        scope_eye_cal_t c1, c2;
        int rc = scope_init_hardware(&dev, rate_500m, &c1, &c2);
        if (rc != 0) {
            fprintf(stderr, "Hardware init failed: rc=%d\n", rc);
            scope_close(&dev);
            return 2;
        }
        printf("[scope_net_server] Hardware initialized at %u MSPS (CH1 tap=%u w=%u, CH2 tap=%u w=%u)\n",
               dev.sample_rate_hz / 1000000U,
               c1.best_tap[0], c1.window_width[0],
               c2.best_tap[0], c2.window_width[0]);
    }

    int srv = socket(AF_INET, SOCK_STREAM, 0);
    int opt = 1;
    setsockopt(srv, SOL_SOCKET, SO_REUSEADDR, &opt, sizeof(opt));

    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family      = AF_INET;
    addr.sin_addr.s_addr = INADDR_ANY;
    addr.sin_port        = htons((uint16_t)port);

    if (bind(srv, (struct sockaddr *)&addr, sizeof(addr)) < 0 || listen(srv, 4) < 0) {
        perror("bind/listen");
        return 3;
    }

    printf("[scope_net_server] Listening on 0.0.0.0:%d ...\n", port);
    uint32_t seq = 0;

    for (;;) {
        int cli = accept(srv, NULL, NULL);
        if (cli < 0) continue;
        printf("[scope_net_server] Client connected\n");

        while (1) {
            scope_frame_hdr_t hdr;
            memset(&hdr, 0, sizeof(hdr));
            hdr.magic          = SCOPE_FRAME_MAGIC;
            hdr.ch_mask        = 0x03;
            hdr.decim_mode     = DECIM_MODE_NORMAL;
            hdr.decim_ratio    = 1;
            hdr.samples_per_ch = samples;
            hdr.seq_num        = seq++;

            if (sim_mode) {
                hdr.sample_rate_hz  = rate_500m ? 500000000U : 250000000U;
                hdr.trig_sub_offset = (uint8_t)(seq & 0x3U);
                hdr.trig_freq_hz    = 1000000U;
                double phase = 0.05 * (double)seq;
                for (uint32_t i = 0; i < samples; ++i) {
                    double t = (double)i / (double)hdr.sample_rate_hz;
                    sim_ch1[i] = (uint16_t)(2048.0 + 1600.0 * sin(2.0 * 3.141592653589793 * 1e6 * t + phase));
                    sim_ch2[i] = (uint16_t)(2048.0 + 1400.0 * cos(2.0 * 3.141592653589793 * 2e6 * t + phase));
                }
                if (send_all(cli, &hdr, sizeof(hdr)) != 0 ||
                    send_all(cli, sim_ch1, samples * sizeof(uint16_t)) != 0 ||
                    send_all(cli, sim_ch2, samples * sizeof(uint16_t)) != 0)
                    break;
                usleep(50000);
            } else {
                scope_acq_cfg_t acq = {
                    .ch_mask     = 0x03,
                    .trig_src    = TRIG_SRC_CH1,
                    .trig_edge   = 0,
                    .decim_mode  = DECIM_MODE_NORMAL,
                    .decim_ratio = 1,
                    .trig_level  = 0x0800,
                    .trig_hyst   = 0x0020,
                    .pre_beats   = 256,
                    .post_beats  = 768
                };
                scope_configure_acq(&dev, &acq);
                uint8_t sub = 0;
                uint32_t st = 0;
                if (scope_capture_blocking(&dev, 0, 200, &sub, &st) != 0) {
                    scope_capture_blocking(&dev, 1, 200, &sub, &st);
                }
                hdr.sample_rate_hz  = dev.sample_rate_hz;
                hdr.trig_sub_offset = sub;
                hdr.trig_freq_hz    = scope_rd(&dev, REG_TRIG_FREQ);
                hdr.flags           = (uint8_t)(((st & GSTAT_CH1_CLIP) ? 2 : 0) |
                                                ((st & GSTAT_CH2_CLIP) ? 4 : 0));
                if (send_all(cli, &hdr, sizeof(hdr)) != 0 ||
                    send_all(cli, (const void *)dev.ch1_buf, samples * sizeof(uint16_t)) != 0 ||
                    send_all(cli, (const void *)dev.ch2_buf, samples * sizeof(uint16_t)) != 0)
                    break;
            }
        }
        close(cli);
        printf("[scope_net_server] Client disconnected\n");
    }

    free(sim_ch1);
    free(sim_ch2);
    return 0;
}
