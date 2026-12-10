/*
 * o1_spi.c - full-duplex SPI transfers for the O1 Simulink block (see o1_spi.h).
 * Linux: one SPI_IOC_MESSAGE(1) ioctl per block step. Other systems: stubs for host test builds.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_spi.h"

#include <string.h>

#if defined(__linux__)

#include <errno.h>
#include <fcntl.h>
#include <linux/spi/spidev.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define O1_SPI_MAX 8
#define O1_SPI_MAX_BYTES 4096 /* spidev's default buffer size (module parameter bufsiz) */

typedef struct {
    int fd;
    uint32_t hz;
    uint8_t bits;
    uint8_t rx[O1_SPI_MAX_BYTES]; /* per handle: blocks in different rate threads never share it */
} o1_spi_t;

static o1_spi_t o1_spis[O1_SPI_MAX];
static int o1_spi_ready = 0;

static o1_spi_t *o1_spi_get(int32_t h)
{
    return (h >= 0 && h < O1_SPI_MAX && o1_spi_ready && o1_spis[h].fd >= 0) ? &o1_spis[h] : NULL;
}

int32_t o1_spi_open(const char *dev, int32_t mode, uint32_t speed_hz, int32_t bits_per_word)
{
    static const uint8_t modes[4] = {SPI_MODE_0, SPI_MODE_1, SPI_MODE_2, SPI_MODE_3};
    uint8_t m, bits;
    uint32_t hz = speed_hz;
    int h, fd, rc;
    if (!o1_spi_ready) {
        for (h = 0; h < O1_SPI_MAX; h++) {
            o1_spis[h].fd = -1;
        }
        o1_spi_ready = 1;
    }
    if (dev == NULL || mode < 0 || mode > 3 || speed_hz == 0 ||
        (bits_per_word != 8 && bits_per_word != 16 && bits_per_word != 32)) {
        fprintf(stderr, "o1_spi: invalid settings\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_SPI_MAX && o1_spis[h].fd >= 0; h++) {
    }
    if (h == O1_SPI_MAX) {
        return -ENOSPC;
    }
    m = modes[mode];
    bits = (uint8_t)bits_per_word;
    fd = open(dev, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_spi: cannot open %s (%s)\n", dev, strerror(errno));
        return rc;
    }
    if (ioctl(fd, SPI_IOC_WR_MODE, &m) < 0 || ioctl(fd, SPI_IOC_WR_BITS_PER_WORD, &bits) < 0 ||
        ioctl(fd, SPI_IOC_WR_MAX_SPEED_HZ, &hz) < 0) {
        rc = -errno;
        fprintf(stderr, "o1_spi: %s refuses mode %d, %d bits per word or %u Hz (%s)\n", dev, (int)mode,
                (int)bits_per_word, (unsigned)speed_hz, strerror(errno));
        close(fd);
        return rc;
    }
    o1_spis[h].fd = fd;
    o1_spis[h].hz = speed_hz;
    o1_spis[h].bits = bits;
    return h;
}

int32_t o1_spi_transfer(int32_t handle, const uint8_t *tx, uint8_t *rx, uint32_t n)
{
    o1_spi_t *s = o1_spi_get(handle);
    struct spi_ioc_transfer t;
    if (s == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (n == 0 || n > O1_SPI_MAX_BYTES || n % (uint32_t)(s->bits / 8) != 0) {
        return -EINVAL;
    }
    memset(&t, 0, sizeof t);
    t.tx_buf = (uintptr_t)tx;
    t.rx_buf = (uintptr_t)s->rx;
    t.len = n;
    t.speed_hz = s->hz;
    t.bits_per_word = s->bits;
    if (ioctl(s->fd, SPI_IOC_MESSAGE(1), &t) < 0) {
        return -errno;
    }
    memcpy(rx, s->rx, n);
    return 0;
}

void o1_spi_close(int32_t handle)
{
    o1_spi_t *s = o1_spi_get(handle);
    if (s != NULL) {
        close(s->fd);
        s->fd = -1;
    }
}

#else /* not Linux: host test builds only */

int32_t o1_spi_open(const char *dev, int32_t mode, uint32_t speed_hz, int32_t bits_per_word)
{
    (void)dev; (void)mode; (void)speed_hz; (void)bits_per_word;
    return -1;
}

int32_t o1_spi_transfer(int32_t handle, const uint8_t *tx, uint8_t *rx, uint32_t n)
{
    (void)tx; (void)rx; (void)n;
    return handle < 0 ? handle : -1;
}

void o1_spi_close(int32_t handle)
{
    (void)handle;
}

#endif
