/*
 * o1_i2c.c - I2C controller transfers for the O1 Simulink blocks (see o1_i2c.h).
 *
 * Linux: one I2C_RDWR ioctl per block step. The address travels in each message, so blocks on one bus share the open
 * file and the kernel holds the bus for the whole register-write + read sequence (repeated start, no stop between).
 * Other systems: stubs, so host test builds of a model with these blocks still link.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_i2c.h"

#include <string.h>

#if defined(__linux__)

#include <errno.h>
#include <fcntl.h>
#include <linux/i2c-dev.h>
#include <linux/i2c.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <unistd.h>

#define O1_I2C_MAX 8
#define O1_I2C_MAX_BYTES 1024

typedef struct {
    int fd;
    int bus;
    int users;
} o1_i2c_t;

static o1_i2c_t o1_i2cs[O1_I2C_MAX];
static int o1_i2c_ready = 0;

static o1_i2c_t *o1_i2c_get(int32_t h)
{
    return (h >= 0 && h < O1_I2C_MAX && o1_i2c_ready && o1_i2cs[h].fd >= 0) ? &o1_i2cs[h] : NULL;
}

int32_t o1_i2c_open(int32_t bus)
{
    char dev[32];
    unsigned long funcs = 0;
    int h, fd, rc;
    if (!o1_i2c_ready) {
        for (h = 0; h < O1_I2C_MAX; h++) {
            o1_i2cs[h].fd = -1;
        }
        o1_i2c_ready = 1;
    }
    if (bus < 0 || bus > 255) {
        return -EINVAL;
    }
    for (h = 0; h < O1_I2C_MAX; h++) {
        if (o1_i2cs[h].fd >= 0 && o1_i2cs[h].bus == bus) {
            o1_i2cs[h].users++;
            return h;
        }
    }
    for (h = 0; h < O1_I2C_MAX && o1_i2cs[h].fd >= 0; h++) {
    }
    if (h == O1_I2C_MAX) {
        return -ENOSPC;
    }
    snprintf(dev, sizeof dev, "/dev/i2c-%d", (int)bus);
    fd = open(dev, O_RDWR | O_CLOEXEC);
    if (fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_i2c: cannot open %s (%s)%s\n", dev, strerror(errno),
                errno == EACCES ? "; is the user in group i2c?" : "");
        return rc;
    }
    if (ioctl(fd, I2C_FUNCS, &funcs) != 0 || !(funcs & I2C_FUNC_I2C)) {
        fprintf(stderr, "o1_i2c: %s does not support plain I2C transfers\n", dev);
        close(fd);
        return -EOPNOTSUPP;
    }
    o1_i2cs[h].fd = fd;
    o1_i2cs[h].bus = bus;
    o1_i2cs[h].users = 1;
    return h;
}

/* reverses the bytes of every element (big endian <-> little endian) */
static void o1_i2c_swap(uint8_t *b, uint32_t nbytes, uint32_t elem_bytes)
{
    uint32_t i, k;
    uint8_t t;
    if (elem_bytes < 2) {
        return;
    }
    for (i = 0; i + elem_bytes <= nbytes; i += elem_bytes) {
        for (k = 0; k < elem_bytes / 2; k++) {
            t = b[i + k];
            b[i + k] = b[i + elem_bytes - 1 - k];
            b[i + elem_bytes - 1 - k] = t;
        }
    }
}

static int o1_i2c_check(int32_t address, int32_t reg, int32_t reg_bytes, uint32_t nbytes)
{
    if (address < 0 || address > 0x7F || reg_bytes < 0 || reg_bytes > 2 || nbytes > O1_I2C_MAX_BYTES ||
        (reg_bytes > 0 && (reg < 0 || reg >= (1 << (8 * reg_bytes))))) {
        return -EINVAL;
    }
    return 0;
}

int32_t o1_i2c_read(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, void *data, uint32_t nbytes,
                    uint32_t elem_bytes, int32_t big_endian)
{
    o1_i2c_t *b = o1_i2c_get(handle);
    struct i2c_msg msg[2];
    struct i2c_rdwr_ioctl_data rdwr;
    uint8_t regbuf[2], in[O1_I2C_MAX_BYTES];
    int rc, m = 0;
    if (b == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if ((rc = o1_i2c_check(address, reg, reg_bytes, nbytes)) != 0 || nbytes == 0) {
        return rc != 0 ? rc : -EINVAL;
    }
    if (reg_bytes > 0) {
        regbuf[0] = (uint8_t)(reg_bytes == 2 ? (reg >> 8) & 0xFF : reg & 0xFF);
        regbuf[1] = (uint8_t)(reg & 0xFF);
        msg[m].addr = (uint16_t)address;
        msg[m].flags = 0;
        msg[m].len = (uint16_t)reg_bytes;
        msg[m].buf = regbuf;
        m++;
    }
    msg[m].addr = (uint16_t)address;
    msg[m].flags = I2C_M_RD;
    msg[m].len = (uint16_t)nbytes;
    msg[m].buf = in;
    m++;
    rdwr.msgs = msg;
    rdwr.nmsgs = (uint32_t)m;
    rc = ioctl(b->fd, I2C_RDWR, &rdwr);
    if (rc != m) {
        return rc < 0 ? -errno : -EIO;
    }
    if (big_endian) {
        o1_i2c_swap(in, nbytes, elem_bytes);
    }
    memcpy(data, in, nbytes);
    return 0;
}

int32_t o1_i2c_write(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, const void *data, uint32_t nbytes,
                     uint32_t elem_bytes, int32_t big_endian)
{
    o1_i2c_t *b = o1_i2c_get(handle);
    struct i2c_msg msg;
    struct i2c_rdwr_ioctl_data rdwr;
    uint8_t out[O1_I2C_MAX_BYTES + 2];
    int rc;
    uint32_t k = 0;
    if (b == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if ((rc = o1_i2c_check(address, reg, reg_bytes, nbytes)) != 0 || (nbytes == 0 && reg_bytes == 0)) {
        return rc != 0 ? rc : -EINVAL;
    }
    if (reg_bytes == 2) {
        out[k++] = (uint8_t)((reg >> 8) & 0xFF);
    }
    if (reg_bytes > 0) {
        out[k++] = (uint8_t)(reg & 0xFF);
    }
    memcpy(out + k, data, nbytes);
    if (big_endian) {
        o1_i2c_swap(out + k, nbytes, elem_bytes);
    }
    msg.addr = (uint16_t)address;
    msg.flags = 0;
    msg.len = (uint16_t)(k + nbytes);
    msg.buf = out;
    rdwr.msgs = &msg;
    rdwr.nmsgs = 1;
    rc = ioctl(b->fd, I2C_RDWR, &rdwr);
    if (rc != 1) {
        return rc < 0 ? -errno : -EIO;
    }
    return 0;
}

void o1_i2c_close(int32_t handle)
{
    o1_i2c_t *b = o1_i2c_get(handle);
    if (b != NULL && --b->users <= 0) {
        close(b->fd);
        b->fd = -1;
    }
}

#else /* not Linux: host test builds only */

int32_t o1_i2c_open(int32_t bus)
{
    (void)bus;
    return -1;
}

int32_t o1_i2c_read(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, void *data, uint32_t nbytes,
                    uint32_t elem_bytes, int32_t big_endian)
{
    (void)address; (void)reg; (void)reg_bytes; (void)data; (void)nbytes; (void)elem_bytes; (void)big_endian;
    return handle < 0 ? handle : -1;
}

int32_t o1_i2c_write(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, const void *data, uint32_t nbytes,
                     uint32_t elem_bytes, int32_t big_endian)
{
    (void)address; (void)reg; (void)reg_bytes; (void)data; (void)nbytes; (void)elem_bytes; (void)big_endian;
    return handle < 0 ? handle : -1;
}

void o1_i2c_close(int32_t handle)
{
    (void)handle;
}

#endif
