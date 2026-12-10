/*
 * o1_lps22df.c - LPS22DF barometer over Linux spidev (see o1_lps22df.h).
 *
 * Written from the register description in ST's LPS22DF datasheet (DS13316 Rev 3): SPI mode 3 (clock idle high,
 * data captured on the rising edge), bit 7 of the address byte = 1 for a read, register address auto-increment on
 * (CTRL_REG3.IF_ADD_INC). Pressure: 24-bit two's complement, 4096 LSB/hPa; temperature: 16-bit two's complement,
 * 100 LSB/degC. Block data update (CTRL_REG2.BDU) is on, and the datasheet asks that PRESS_OUT_H be the last register
 * read, so one step reads TEMP_OUT_L..H first and then STATUS..PRESS_OUT_H, as two transfers in one ioctl.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "o1_lps22df.h"

#include <string.h>

#if defined(__linux__)

#include <errno.h>
#include <fcntl.h>
#include <linux/spi/spidev.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define REG_WHO_AM_I 0x0F
#define REG_CTRL_REG1 0x10   /* ODR[3:0] in bits 6:3, AVG[2:0] in bits 2:0 */
#define REG_CTRL_REG2 0x11
#define REG_CTRL_REG3 0x12
#define REG_STATUS 0x27      /* followed by PRESS_OUT_XL 0x28, PRESS_OUT_L 0x29, PRESS_OUT_H 0x2A */
#define REG_TEMP_OUT_L 0x2B  /* followed by TEMP_OUT_H 0x2C */

#define WHO_AM_I_VALUE 0xB4
#define CTRL2_LFPF_CFG 0x20  /* low-pass bandwidth: 0 = ODR/4, 1 = ODR/9 */
#define CTRL2_EN_LPFP 0x10
#define CTRL2_BDU 0x08
#define CTRL2_SWRESET 0x04
#define CTRL3_IF_ADD_INC 0x01
#define STATUS_P_DA 0x01

#define O1_LPS22DF_MAX 2

typedef struct {
    int fd;
    uint32_t hz;
} o1_lps22df_t;

static o1_lps22df_t o1_baros[O1_LPS22DF_MAX];
static int o1_baros_ready = 0;

static void o1_lps22df_sleep_ms(long ms)
{
    struct timespec t;
    t.tv_sec = ms / 1000;
    t.tv_nsec = (ms % 1000) * 1000000L;
    while (nanosleep(&t, &t) != 0 && errno == EINTR) {
    }
}

static int o1_lps22df_xfer(const o1_lps22df_t *s, const uint8_t *tx, uint8_t *rx, unsigned len)
{
    struct spi_ioc_transfer t;
    memset(&t, 0, sizeof t);
    t.tx_buf = (uintptr_t)tx;
    t.rx_buf = (uintptr_t)rx;
    t.len = len;
    t.speed_hz = s->hz;
    t.bits_per_word = 8;
    return ioctl(s->fd, SPI_IOC_MESSAGE(1), &t) < 0 ? -errno : 0;
}

static int o1_lps22df_write(const o1_lps22df_t *s, uint8_t reg, uint8_t value)
{
    uint8_t tx[2], rx[2];
    tx[0] = (uint8_t)(reg & 0x7F);
    tx[1] = value;
    return o1_lps22df_xfer(s, tx, rx, 2);
}

static int o1_lps22df_readreg(const o1_lps22df_t *s, uint8_t reg, uint8_t *value)
{
    uint8_t tx[2] = {0, 0}, rx[2] = {0, 0};
    int rc;
    tx[0] = (uint8_t)(0x80 | reg);
    rc = o1_lps22df_xfer(s, tx, rx, 2);
    if (rc == 0) {
        *value = rx[1];
    }
    return rc;
}

static int o1_lps22df_write_check(const o1_lps22df_t *s, uint8_t reg, uint8_t value)
{
    uint8_t back = 0;
    int rc = o1_lps22df_write(s, reg, value);
    if (rc == 0) {
        rc = o1_lps22df_readreg(s, reg, &back);
    }
    if (rc == 0 && back != value) {
        fprintf(stderr, "o1_lps22df: register 0x%02X reads 0x%02X after writing 0x%02X\n", reg, back, value);
        rc = -EIO;
    }
    return rc;
}

int32_t o1_lps22df_open(const char *dev, uint32_t spi_hz, int32_t odr, int32_t avg, int32_t lowpass)
{
    static const int odr_hz[9] = {0, 1, 4, 10, 25, 50, 75, 100, 200};
    uint8_t mode = SPI_MODE_3, bits = 8, v = 0, ctrl2;
    o1_lps22df_t *s;
    int h, i, rc, wait_ms;

    if (!o1_baros_ready) {
        for (h = 0; h < O1_LPS22DF_MAX; h++) {
            o1_baros[h].fd = -1;
        }
        o1_baros_ready = 1;
    }
    if (dev == NULL || spi_hz == 0 || spi_hz > 10000000u || odr < 1 || odr > 8 || avg < 0 || avg > 7 || avg == 6 ||
        lowpass < 0 || lowpass > 2 || (avg == 7 && odr > 4) || (avg == 5 && odr > 6) || (avg == 4 && odr > 7)) {
        fprintf(stderr, "o1_lps22df: invalid settings (ODR, averaging or SPI clock)\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_LPS22DF_MAX && o1_baros[h].fd >= 0; h++) {
    }
    if (h == O1_LPS22DF_MAX) {
        return -ENOSPC;
    }
    s = &o1_baros[h];
    s->hz = spi_hz;
    s->fd = open(dev, O_RDWR | O_CLOEXEC);
    if (s->fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_lps22df: cannot open %s (%s)\n", dev, strerror(errno));
        return rc;
    }
    if (ioctl(s->fd, SPI_IOC_WR_MODE, &mode) < 0 || ioctl(s->fd, SPI_IOC_WR_BITS_PER_WORD, &bits) < 0 ||
        ioctl(s->fd, SPI_IOC_WR_MAX_SPEED_HZ, &spi_hz) < 0) {
        rc = -errno;
        goto fail;
    }
    if ((rc = o1_lps22df_readreg(s, REG_WHO_AM_I, &v)) != 0) {
        goto fail;
    }
    if (v != WHO_AM_I_VALUE) {
        fprintf(stderr, "o1_lps22df: %s answers WHO_AM_I 0x%02X, not 0x%02X (no LPS22DF?)\n", dev, v, WHO_AM_I_VALUE);
        rc = -ENODEV;
        goto fail;
    }
    /* power-down, software reset (the bit clears itself), then the settings, each read back */
    if ((rc = o1_lps22df_write(s, REG_CTRL_REG1, 0x00)) != 0 ||
        (rc = o1_lps22df_write(s, REG_CTRL_REG2, CTRL2_SWRESET)) != 0) {
        goto fail;
    }
    for (i = 0; i < 50; i++) {
        o1_lps22df_sleep_ms(1);
        if ((rc = o1_lps22df_readreg(s, REG_CTRL_REG2, &v)) != 0) {
            goto fail;
        }
        if (!(v & CTRL2_SWRESET)) {
            break;
        }
    }
    if (v & CTRL2_SWRESET) {
        rc = -ETIMEDOUT;
        goto fail;
    }
    ctrl2 = CTRL2_BDU | (lowpass > 0 ? CTRL2_EN_LPFP : 0) | (lowpass == 2 ? CTRL2_LFPF_CFG : 0);
    if ((rc = o1_lps22df_write_check(s, REG_CTRL_REG3, CTRL3_IF_ADD_INC)) != 0 ||
        (rc = o1_lps22df_write_check(s, REG_CTRL_REG2, ctrl2)) != 0 ||
        (rc = o1_lps22df_write_check(s, REG_CTRL_REG1, (uint8_t)((odr << 3) | avg))) != 0) {
        goto fail;
    }
    /* wait for the first sample, so the block never outputs the registers' reset value */
    wait_ms = 2000 / odr_hz[odr] + 20;
    for (i = 0; i < wait_ms; i++) {
        if ((rc = o1_lps22df_readreg(s, REG_STATUS, &v)) != 0) {
            goto fail;
        }
        if (v & STATUS_P_DA) {
            break;
        }
        o1_lps22df_sleep_ms(1);
    }
    if (!(v & STATUS_P_DA)) {
        fprintf(stderr, "o1_lps22df: no sample within %d ms\n", wait_ms);
    }
    return h;

fail:
    fprintf(stderr, "o1_lps22df: setting up %s failed (%s)\n", dev, strerror(-rc));
    close(s->fd);
    s->fd = -1;
    return rc;
}

int32_t o1_lps22df_read(int32_t handle, double *pressure_pa, double *temp_c)
{
    uint8_t tx_t[3] = {0x80 | REG_TEMP_OUT_L, 0, 0}, rx_t[3] = {0, 0, 0};
    uint8_t tx_p[5] = {0x80 | REG_STATUS, 0, 0, 0, 0}, rx_p[5] = {0, 0, 0, 0, 0};
    struct spi_ioc_transfer t[2];
    const o1_lps22df_t *s;
    int32_t raw_p;
    int16_t raw_t;

    *pressure_pa = 0.0;
    *temp_c = 0.0;
    if (handle < 0 || handle >= O1_LPS22DF_MAX || !o1_baros_ready || o1_baros[handle].fd < 0) {
        return handle < 0 ? handle : -EBADF; /* a failed open passes its error code on */
    }
    s = &o1_baros[handle];
    memset(t, 0, sizeof t);
    t[0].tx_buf = (uintptr_t)tx_t;
    t[0].rx_buf = (uintptr_t)rx_t;
    t[0].len = 3;
    t[0].speed_hz = s->hz;
    t[0].bits_per_word = 8;
    t[0].cs_change = 1; /* chip select goes high between the two reads */
    t[1].tx_buf = (uintptr_t)tx_p;
    t[1].rx_buf = (uintptr_t)rx_p;
    t[1].len = 5;
    t[1].speed_hz = s->hz;
    t[1].bits_per_word = 8;
    if (ioctl(s->fd, SPI_IOC_MESSAGE(2), t) < 0) {
        return -errno;
    }
    raw_t = (int16_t)(((uint16_t)rx_t[2] << 8) | rx_t[1]);
    raw_p = (int32_t)((uint32_t)rx_p[2] | ((uint32_t)rx_p[3] << 8) | ((uint32_t)rx_p[4] << 16));
    if (raw_p & 0x800000) {
        raw_p -= 0x1000000;
    }
    *pressure_pa = (double)raw_p * (100.0 / 4096.0);
    *temp_c = (double)raw_t / 100.0;
    return (rx_p[1] & STATUS_P_DA) ? 0 : 1;
}

void o1_lps22df_close(int32_t handle)
{
    if (handle >= 0 && handle < O1_LPS22DF_MAX && o1_baros_ready && o1_baros[handle].fd >= 0) {
        (void)o1_lps22df_write(&o1_baros[handle], REG_CTRL_REG1, 0x00); /* power-down */
        close(o1_baros[handle].fd);
        o1_baros[handle].fd = -1;
    }
}

#else /* not Linux: lets host test builds link; there is no sensor */

int32_t o1_lps22df_open(const char *dev, uint32_t spi_hz, int32_t odr, int32_t avg, int32_t lowpass)
{
    (void)dev; (void)spi_hz; (void)odr; (void)avg; (void)lowpass;
    return -1;
}

int32_t o1_lps22df_read(int32_t handle, double *pressure_pa, double *temp_c)
{
    *pressure_pa = 0.0;
    *temp_c = 0.0;
    return handle < 0 ? handle : -1;
}

void o1_lps22df_close(int32_t handle)
{
    (void)handle;
}

#endif
