/*
 * o1_icm20948.c - ICM-20948 accelerometer, gyroscope and temperature over Linux spidev (T3 Gemstone O1 IMU).
 *
 * Written from scratch from the ICM-20948 register map (addresses and bit fields cross-checked against two public
 * register descriptions, see docs/design-notes.md). Polled register reads, no FIFO, no magnetometer.
 * SPI mode 3, MSB of the address byte = 1 for a read. Registers live in four banks selected through REG_BANK_SEL
 * (0x7F, bank number in bits 5:4); after configuration the driver stays in bank 0, where the data registers are.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#include "o1_icm20948.h"

#include <string.h>

#if defined(__linux__)

#include <errno.h>
#include <fcntl.h>
#include <linux/spi/spidev.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

/* bank 0 */
#define REG_WHO_AM_I 0x00
#define REG_USER_CTRL 0x03
#define REG_PWR_MGMT_1 0x06
#define REG_PWR_MGMT_2 0x07
#define REG_ACCEL_XOUT_H 0x2D /* 14 bytes: accel x, y, z, gyro x, y, z, temperature; big endian */
/* bank 2 */
#define REG_GYRO_SMPLRT_DIV 0x00
#define REG_GYRO_CONFIG_1 0x01
#define REG_ODR_ALIGN_EN 0x09
#define REG_ACCEL_SMPLRT_DIV_1 0x10
#define REG_ACCEL_SMPLRT_DIV_2 0x11
#define REG_ACCEL_CONFIG 0x14
/* all banks */
#define REG_BANK_SEL 0x7F

#define WHO_AM_I_VALUE 0xEA
#define PWR_DEVICE_RESET 0x80
#define PWR_CLKSEL_AUTO 0x01
#define USER_I2C_IF_DIS 0x10

#define O1_IMU_MAX 4
#define G0 9.80665
#define DEG2RAD 0.017453292519943295

typedef struct {
    int fd;
    uint32_t hz;
    double acc_scale;  /* m/s^2 per LSB */
    double gyro_scale; /* rad/s per LSB */
} o1_imu_t;

static o1_imu_t o1_imus[O1_IMU_MAX];
static int o1_imus_ready = 0;

static void o1_imu_sleep_ms(long ms)
{
    struct timespec t;
    t.tv_sec = ms / 1000;
    t.tv_nsec = (ms % 1000) * 1000000L;
    while (nanosleep(&t, &t) != 0 && errno == EINTR) {
    }
}

static int o1_imu_xfer(const o1_imu_t *s, const uint8_t *tx, uint8_t *rx, unsigned len)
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

static int o1_imu_write(const o1_imu_t *s, uint8_t reg, uint8_t value)
{
    uint8_t tx[2], rx[2];
    tx[0] = (uint8_t)(reg & 0x7F);
    tx[1] = value;
    return o1_imu_xfer(s, tx, rx, 2);
}

static int o1_imu_readregs(const o1_imu_t *s, uint8_t reg, uint8_t *out, unsigned n)
{
    uint8_t tx[16], rx[16];
    int rc;
    if (n > 15) {
        return -EINVAL;
    }
    memset(tx, 0, sizeof tx);
    tx[0] = (uint8_t)(0x80 | reg);
    rc = o1_imu_xfer(s, tx, rx, n + 1);
    if (rc == 0) {
        memcpy(out, rx + 1, n);
    }
    return rc;
}

static int o1_imu_bank(const o1_imu_t *s, int bank)
{
    return o1_imu_write(s, REG_BANK_SEL, (uint8_t)((bank & 3) << 4));
}

/* write a bank-2 configuration register and read it back */
static int o1_imu_write_check(const o1_imu_t *s, uint8_t reg, uint8_t value)
{
    uint8_t back = 0;
    int rc = o1_imu_write(s, reg, value);
    if (rc == 0) {
        rc = o1_imu_readregs(s, reg, &back, 1);
    }
    if (rc == 0 && back != value) {
        fprintf(stderr, "o1_imu: register 0x%02X reads 0x%02X after writing 0x%02X\n", reg, back, value);
        rc = -EIO;
    }
    return rc;
}

static uint8_t o1_imu_cfg(int32_t dlpf, int32_t fs_sel)
{
    if (dlpf < 0) {
        return (uint8_t)((fs_sel & 3) << 1); /* FCHOICE = 0: low-pass filter bypassed */
    }
    return (uint8_t)(((dlpf & 7) << 3) | ((fs_sel & 3) << 1) | 1);
}

int32_t o1_imu_open(const char *dev, uint32_t spi_hz, int32_t accel_fs_sel, int32_t gyro_fs_sel,
                    int32_t accel_dlpf, int32_t gyro_dlpf, int32_t rate_div)
{
    static const double acc_lsb_per_g[4] = {16384.0, 8192.0, 4096.0, 2048.0};
    static const double gyro_lsb_per_dps[4] = {131.0, 65.5, 32.8, 16.4};
    uint8_t mode = SPI_MODE_3, bits = 8, who = 0;
    o1_imu_t *s = NULL;
    int h, rc = 0;

    if (!o1_imus_ready) {
        for (h = 0; h < O1_IMU_MAX; h++) {
            o1_imus[h].fd = -1;
        }
        o1_imus_ready = 1;
    }
    if (accel_fs_sel < 0 || accel_fs_sel > 3 || gyro_fs_sel < 0 || gyro_fs_sel > 3 || accel_dlpf > 7 ||
        gyro_dlpf > 7 || rate_div < 0 || rate_div > 255) {
        fprintf(stderr, "o1_imu: invalid settings\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_IMU_MAX && o1_imus[h].fd >= 0; h++) {
    }
    if (h == O1_IMU_MAX) {
        return -ENOSPC;
    }
    s = &o1_imus[h];
    s->hz = spi_hz;
    s->fd = open(dev, O_RDWR | O_CLOEXEC);
    if (s->fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_imu: cannot open %s (%s)\n", dev, strerror(errno));
        return rc;
    }
    if (ioctl(s->fd, SPI_IOC_WR_MODE, &mode) < 0 || ioctl(s->fd, SPI_IOC_WR_BITS_PER_WORD, &bits) < 0 ||
        ioctl(s->fd, SPI_IOC_WR_MAX_SPEED_HZ, &spi_hz) < 0) {
        rc = -errno;
        goto fail;
    }

    if ((rc = o1_imu_bank(s, 0)) != 0 || (rc = o1_imu_readregs(s, REG_WHO_AM_I, &who, 1)) != 0) {
        goto fail;
    }
    if (who != WHO_AM_I_VALUE) {
        fprintf(stderr, "o1_imu: %s answers WHO_AM_I 0x%02X, not 0x%02X (no ICM-20948?)\n", dev, who, WHO_AM_I_VALUE);
        rc = -ENODEV;
        goto fail;
    }
    /* reset, then SPI only, wake up with the best available clock, all axes on */
    if ((rc = o1_imu_write(s, REG_PWR_MGMT_1, PWR_DEVICE_RESET)) != 0) {
        goto fail;
    }
    o1_imu_sleep_ms(100);
    if ((rc = o1_imu_bank(s, 0)) != 0 || (rc = o1_imu_write(s, REG_USER_CTRL, USER_I2C_IF_DIS)) != 0 ||
        (rc = o1_imu_write(s, REG_PWR_MGMT_1, PWR_CLKSEL_AUTO)) != 0) {
        goto fail;
    }
    o1_imu_sleep_ms(20);
    if ((rc = o1_imu_write(s, REG_PWR_MGMT_2, 0x00)) != 0) {
        goto fail;
    }
    /* rates, ranges and filters (bank 2), each read back */
    if ((rc = o1_imu_bank(s, 2)) != 0 ||
        (rc = o1_imu_write_check(s, REG_GYRO_SMPLRT_DIV, (uint8_t)rate_div)) != 0 ||
        (rc = o1_imu_write_check(s, REG_GYRO_CONFIG_1, o1_imu_cfg(gyro_dlpf, gyro_fs_sel))) != 0 ||
        (rc = o1_imu_write_check(s, REG_ACCEL_SMPLRT_DIV_1, 0)) != 0 ||
        (rc = o1_imu_write_check(s, REG_ACCEL_SMPLRT_DIV_2, (uint8_t)rate_div)) != 0 ||
        (rc = o1_imu_write_check(s, REG_ACCEL_CONFIG, o1_imu_cfg(accel_dlpf, accel_fs_sel))) != 0 ||
        (rc = o1_imu_write(s, REG_ODR_ALIGN_EN, 0x01)) != 0 || (rc = o1_imu_bank(s, 0)) != 0) {
        goto fail;
    }
    o1_imu_sleep_ms(50); /* let the filters settle */

    s->acc_scale = G0 / acc_lsb_per_g[accel_fs_sel];
    s->gyro_scale = DEG2RAD / gyro_lsb_per_dps[gyro_fs_sel];
    return h;

fail:
    fprintf(stderr, "o1_imu: setting up %s failed (%s)\n", dev, strerror(-rc));
    close(s->fd);
    s->fd = -1;
    return rc;
}

int32_t o1_imu_read(int32_t handle, double acc[3], double gyro[3], double *temp_c)
{
    uint8_t b[14];
    int i, rc;
    const o1_imu_t *s;

    for (i = 0; i < 3; i++) {
        acc[i] = 0.0;
        gyro[i] = 0.0;
    }
    *temp_c = 0.0;
    if (handle < 0 || handle >= O1_IMU_MAX || !o1_imus_ready || o1_imus[handle].fd < 0) {
        return handle < 0 ? handle : -EBADF; /* a failed open passes its error code on */
    }
    s = &o1_imus[handle];
    rc = o1_imu_readregs(s, REG_ACCEL_XOUT_H, b, 14);
    if (rc != 0) {
        return rc;
    }
    for (i = 0; i < 3; i++) {
        acc[i] = (double)(int16_t)((b[2 * i] << 8) | b[2 * i + 1]) * s->acc_scale;
        gyro[i] = (double)(int16_t)((b[6 + 2 * i] << 8) | b[6 + 2 * i + 1]) * s->gyro_scale;
    }
    *temp_c = (double)(int16_t)((b[12] << 8) | b[13]) / 333.87 + 21.0;
    return 0;
}

void o1_imu_close(int32_t handle)
{
    if (handle >= 0 && handle < O1_IMU_MAX && o1_imus_ready && o1_imus[handle].fd >= 0) {
        close(o1_imus[handle].fd);
        o1_imus[handle].fd = -1;
    }
}

/* data-ready support for recorders (added 8 Dec for prop-health): INT_ENABLE_1 (bank 0, 0x11) bit 0 enables the
 * raw-data-ready interrupt; INT_STATUS_1 (bank 0, 0x1A) bit 0 is set when every sensor has a new sample and is cleared
 * by reading it (INT_ANYRD_2CLEAR left at 0). */
#define REG_INT_ENABLE_1 0x11
#define REG_INT_STATUS_1 0x1A

int32_t o1_imu_enable_drdy(int32_t handle)
{
    if (handle < 0 || handle >= O1_IMU_MAX || !o1_imus_ready || o1_imus[handle].fd < 0) {
        return -EBADF;
    }
    return o1_imu_write(&o1_imus[handle], REG_INT_ENABLE_1, 0x01);
}

int32_t o1_imu_read_raw_if_ready(int32_t handle, int16_t raw[7])
{
    uint8_t st = 0, b[14];
    int i, rc;
    const o1_imu_t *s;
    if (handle < 0 || handle >= O1_IMU_MAX || !o1_imus_ready || o1_imus[handle].fd < 0) {
        return -EBADF;
    }
    s = &o1_imus[handle];
    if ((rc = o1_imu_readregs(s, REG_INT_STATUS_1, &st, 1)) != 0) {
        return rc;
    }
    if (!(st & 0x01)) {
        return 0;
    }
    if ((rc = o1_imu_readregs(s, REG_ACCEL_XOUT_H, b, 14)) != 0) {
        return rc;
    }
    for (i = 0; i < 7; i++) {
        raw[i] = (int16_t)((b[2 * i] << 8) | b[2 * i + 1]);
    }
    return 1;
}

double o1_imu_acc_scale(int32_t handle)
{
    return (handle >= 0 && handle < O1_IMU_MAX && o1_imus_ready) ? o1_imus[handle].acc_scale : 0.0;
}

double o1_imu_gyro_scale(int32_t handle)
{
    return (handle >= 0 && handle < O1_IMU_MAX && o1_imus_ready) ? o1_imus[handle].gyro_scale : 0.0;
}

#else /* not Linux: lets host test builds link; there is no sensor */

int32_t o1_imu_enable_drdy(int32_t handle)
{
    (void)handle;
    return -1;
}

int32_t o1_imu_read_raw_if_ready(int32_t handle, int16_t raw[7])
{
    memset(raw, 0, 7 * sizeof(int16_t));
    return handle < 0 ? handle : -1;
}

double o1_imu_acc_scale(int32_t handle)
{
    (void)handle;
    return 0.0;
}

double o1_imu_gyro_scale(int32_t handle)
{
    (void)handle;
    return 0.0;
}

int32_t o1_imu_open(const char *dev, uint32_t spi_hz, int32_t accel_fs_sel, int32_t gyro_fs_sel,
                    int32_t accel_dlpf, int32_t gyro_dlpf, int32_t rate_div)
{
    (void)dev; (void)spi_hz; (void)accel_fs_sel; (void)gyro_fs_sel; (void)accel_dlpf; (void)gyro_dlpf; (void)rate_div;
    return -1;
}

int32_t o1_imu_read(int32_t handle, double acc[3], double gyro[3], double *temp_c)
{
    memset(acc, 0, 3 * sizeof(double));
    memset(gyro, 0, 3 * sizeof(double));
    *temp_c = 0.0;
    return handle < 0 ? handle : -1;
}

void o1_imu_close(int32_t handle)
{
    (void)handle;
}

#endif
