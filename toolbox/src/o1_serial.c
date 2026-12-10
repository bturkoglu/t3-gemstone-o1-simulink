/*
 * o1_serial.c - serial ports of the T3 Gemstone O1 for the Simulink blocks (see o1_serial.h).
 *
 * Linux: termios2 through ioctl (TCGETS2/TCSETS2 with BOTHER) so that any baud rate can be set; raw mode, no flow
 * control, O_NONBLOCK, VMIN = VTIME = 0. Each port keeps a 4 KiB buffer in which the byte stream is cut into frames.
 * Other systems: stubs, so host test builds of a model with these blocks still link.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_serial.h"

#include <string.h>

#if defined(__linux__)

#include <asm/termbits.h> /* struct termios2, BOTHER; glibc's <termios.h> has neither, so it is not included */
#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

#define O1_SERIAL_MAX 8
#define O1_SERIAL_BUF 4096
#define O1_SERIAL_MAX_FRAME 1024 /* at most a quarter of the buffer: a parse always leaves room to read more */
#define O1_SERIAL_MAX_HEADER 8

typedef struct {
    int fd;
    int users;
    char dev[64];
    int32_t baud, data_bits, parity, stop_bits;
    uint32_t n;       /* bytes in buf */
    uint32_t skipped; /* bytes skipped while looking for a header */
    uint8_t buf[O1_SERIAL_BUF];
} o1_serial_t;

static o1_serial_t o1_serials[O1_SERIAL_MAX];
static int o1_serial_ready = 0;

static o1_serial_t *o1_serial_get(int32_t h)
{
    return (h >= 0 && h < O1_SERIAL_MAX && o1_serial_ready && o1_serials[h].fd >= 0) ? &o1_serials[h] : NULL;
}

int32_t o1_serial_open(const char *dev, int32_t baud, int32_t data_bits, int32_t parity, int32_t stop_bits)
{
    static const tcflag_t csize[4] = {CS5, CS6, CS7, CS8};
    struct termios2 t;
    o1_serial_t *s;
    int h, fd, rc;
    double ratio;

    if (!o1_serial_ready) {
        for (h = 0; h < O1_SERIAL_MAX; h++) {
            o1_serials[h].fd = -1;
        }
        o1_serial_ready = 1;
    }
    if (dev == NULL || strlen(dev) >= sizeof o1_serials[0].dev || baud <= 0 || data_bits < 5 || data_bits > 8 ||
        parity < 0 || parity > 2 || stop_bits < 1 || stop_bits > 2) {
        fprintf(stderr, "o1_serial: invalid settings\n");
        return -EINVAL;
    }
    /* the Read and the Write block of one port share the open file */
    for (h = 0; h < O1_SERIAL_MAX; h++) {
        s = &o1_serials[h];
        if (s->fd >= 0 && strcmp(s->dev, dev) == 0) {
            if (s->baud != baud || s->data_bits != data_bits || s->parity != parity || s->stop_bits != stop_bits) {
                fprintf(stderr, "o1_serial: %s is already open with other settings\n", dev);
                return -EBUSY;
            }
            s->users++;
            return h;
        }
    }
    for (h = 0; h < O1_SERIAL_MAX && o1_serials[h].fd >= 0; h++) {
    }
    if (h == O1_SERIAL_MAX) {
        return -ENOSPC;
    }
    s = &o1_serials[h];

    fd = open(dev, O_RDWR | O_NOCTTY | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_serial: cannot open %s (%s)\n", dev, strerror(errno));
        return rc;
    }
    (void)ioctl(fd, TIOCEXCL); /* no second program on the port (root still can) */
    if (ioctl(fd, TCGETS2, &t) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_serial: %s is not a serial port (%s)\n", dev, strerror(errno));
        close(fd);
        return rc;
    }
    t.c_iflag &= ~(tcflag_t)(IGNBRK | BRKINT | PARMRK | ISTRIP | INLCR | IGNCR | ICRNL | IXON | IXOFF | IXANY |
                             INPCK | IGNPAR);
    if (parity != 0) {
        t.c_iflag |= INPCK | IGNPAR; /* bytes with a parity or framing error are dropped */
    }
    t.c_oflag &= ~(tcflag_t)OPOST;
    t.c_lflag &= ~(tcflag_t)(ECHO | ECHONL | ICANON | ISIG | IEXTEN);
    t.c_cflag &= ~(tcflag_t)(CSIZE | PARENB | PARODD | CSTOPB | CRTSCTS | CBAUD | (CBAUD << IBSHIFT));
    t.c_cflag |= CLOCAL | CREAD | BOTHER | (BOTHER << IBSHIFT) | csize[data_bits - 5];
    if (parity != 0) {
        t.c_cflag |= PARENB | (parity == 1 ? PARODD : 0);
    }
    if (stop_bits == 2) {
        t.c_cflag |= CSTOPB;
    }
    t.c_ispeed = (speed_t)baud;
    t.c_ospeed = (speed_t)baud;
    t.c_cc[VMIN] = 0;
    t.c_cc[VTIME] = 0;
    if (ioctl(fd, TCSETS2, &t) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_serial: cannot set %s to %d baud (%s)\n", dev, (int)baud, strerror(errno));
        close(fd);
        return rc;
    }
    if (ioctl(fd, TCGETS2, &t) == 0) {
        ratio = (double)t.c_ospeed / (double)baud;
        if (ratio < 0.97 || ratio > 1.03) {
            fprintf(stderr, "o1_serial: %s runs at %u baud, not %d\n", dev, (unsigned)t.c_ospeed, (int)baud);
        }
    }
    (void)ioctl(fd, TCFLSH, TCIFLUSH);

    memset(s, 0, sizeof *s);
    s->fd = fd;
    s->users = 1;
    strcpy(s->dev, dev);
    s->baud = baud;
    s->data_bits = data_bits;
    s->parity = parity;
    s->stop_bits = stop_bits;
    return h;
}

int32_t o1_serial_write(int32_t handle, const void *data, uint32_t n)
{
    o1_serial_t *s = o1_serial_get(handle);
    const uint8_t *p = (const uint8_t *)data;
    uint32_t done = 0;
    ssize_t r;
    if (s == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    while (done < n) {
        r = write(s->fd, p + done, n - done);
        if (r > 0) {
            done += (uint32_t)r;
        } else if (r < 0 && errno == EINTR) {
            continue;
        } else if (r < 0 && errno != EAGAIN && errno != EWOULDBLOCK) {
            return -errno;
        } else {
            return -EAGAIN; /* output buffer full: the rest is dropped */
        }
    }
    return 0;
}

/* Reads what fits into the buffer. Returns 1 when the buffer filled up (more may be waiting), 0 when the device had
 * nothing more, or a negative error code. */
static int o1_serial_fill(o1_serial_t *s)
{
    struct pollfd p;
    ssize_t r;
    while (s->n < O1_SERIAL_BUF) {
        r = read(s->fd, s->buf + s->n, O1_SERIAL_BUF - s->n);
        if (r > 0) {
            s->n += (uint32_t)r;
        } else if (r == 0) {
            /* with VMIN = VTIME = 0 an idle port and a hung-up one (USB adapter unplugged, other end of a pty
             * closed) both read 0 bytes: poll tells them apart */
            p.fd = s->fd;
            p.events = POLLIN;
            p.revents = 0;
            if (poll(&p, 1, 0) > 0 && (p.revents & (POLLHUP | POLLERR))) {
                return -EIO;
            }
            return 0;
        } else if (errno == EINTR) {
            continue;
        } else if (errno == EAGAIN || errno == EWOULDBLOCK) {
            return 0;
        } else {
            return -errno;
        }
    }
    return 1;
}

/* Finds the next complete frame at or after *pos. Returns its offset and sets *pos behind it, or returns -1 and sets
 * *pos to the first byte that must be kept (the start of an incomplete frame or of a partial header). */
static long o1_serial_next(o1_serial_t *s, uint32_t *pos, uint32_t len, const uint8_t *hdr, uint32_t hlen)
{
    uint32_t p = *pos, k, m;
    if (hlen == 0) {
        if (s->n - p >= len) {
            *pos = p + len;
            return (long)p;
        }
        return -1;
    }
    for (; p < s->n; p++) {
        m = s->n - p < hlen ? s->n - p : hlen; /* at the end of the data a partial header is kept */
        for (k = 0; k < m && s->buf[p + k] == hdr[k]; k++) {
        }
        if (k == m) {
            break;
        }
    }
    s->skipped += p - *pos;
    if (p < s->n && s->n - p >= len) {
        *pos = p + len;
        return (long)p;
    }
    *pos = p;
    return -1;
}

int32_t o1_serial_read_frame(int32_t handle, uint8_t *frame, uint32_t frame_len, const uint8_t *header,
                             uint32_t header_len, int32_t mode)
{
    o1_serial_t *s = o1_serial_get(handle);
    int32_t count = 0;
    uint32_t pos;
    long f, last;
    int more;
    if (s == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (frame_len < 1 || frame_len > O1_SERIAL_MAX_FRAME || header_len > O1_SERIAL_MAX_HEADER ||
        (header_len > 0 && header_len >= frame_len)) {
        return -EINVAL;
    }
    for (;;) {
        more = o1_serial_fill(s);
        if (more < 0) {
            return more;
        }
        pos = 0;
        last = -1;
        while ((f = o1_serial_next(s, &pos, frame_len, header, header_len)) >= 0) {
            count++;
            last = f;
            if (mode == 1) {
                break;
            }
        }
        if (last >= 0) {
            memcpy(frame, s->buf + last, frame_len);
        }
        memmove(s->buf, s->buf + pos, s->n - pos);
        s->n -= pos;
        /* newest: go on while the device still has bytes; in order: stop at the first frame */
        if (!more || (mode == 1 && count > 0)) {
            break;
        }
    }
    return count;
}

uint32_t o1_serial_skipped(int32_t handle)
{
    o1_serial_t *s = o1_serial_get(handle);
    return s ? s->skipped : 0;
}

void o1_serial_close(int32_t handle)
{
    o1_serial_t *s = o1_serial_get(handle);
    struct timespec ms = {0, 1000000L};
    int i, queued;
    if (s == NULL || --s->users > 0) {
        return;
    }
    /* a tty close waits for queued output (up to 30 s on serial ports): give it 100 ms, then discard the rest */
    for (i = 0; i < 100; i++) {
        if (ioctl(s->fd, TIOCOUTQ, &queued) != 0 || queued <= 0) {
            break;
        }
        nanosleep(&ms, NULL);
    }
    (void)ioctl(s->fd, TCFLSH, TCIOFLUSH);
    close(s->fd);
    s->fd = -1;
}

#else /* not Linux: host test builds only */

int32_t o1_serial_open(const char *dev, int32_t baud, int32_t data_bits, int32_t parity, int32_t stop_bits)
{
    (void)dev; (void)baud; (void)data_bits; (void)parity; (void)stop_bits;
    return -1;
}

int32_t o1_serial_write(int32_t handle, const void *data, uint32_t n)
{
    (void)data; (void)n;
    return handle < 0 ? handle : -1;
}

int32_t o1_serial_read_frame(int32_t handle, uint8_t *frame, uint32_t frame_len, const uint8_t *header,
                             uint32_t header_len, int32_t mode)
{
    (void)frame; (void)frame_len; (void)header; (void)header_len; (void)mode;
    return handle < 0 ? handle : -1;
}

uint32_t o1_serial_skipped(int32_t handle)
{
    (void)handle;
    return 0;
}

void o1_serial_close(int32_t handle)
{
    (void)handle;
}

#endif
