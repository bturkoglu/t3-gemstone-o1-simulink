/* uses: o1_serial.c linux
 * serial_check.c - Linux test of toolbox/src/o1_serial.c with a pseudo-terminal pair, no hardware needed.
 * Build and run on any Linux computer or on the O1:
 *   gcc -std=gnu11 -Wall -Wextra -I ../../toolbox/src serial_check.c ../../toolbox/src/o1_serial.c -o serial_check
 *   ./serial_check
 * The driver opens the slave end of the pair as its serial port; the test writes into and reads from the master end.
 * Checks: settings accepted (115200 8N1, 100000 8E2), all 256 byte values pass unchanged both ways, frames without a
 * header (newest and in order), frames with a header found again after garbage, a split header and a lost byte, the
 * frame left unchanged when nothing arrives, reads that never block, the Read/Write sharing of one port, -EBUSY for
 * other settings, a large write that does not block, error codes, and close.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <fcntl.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#include "o1_serial.h"

static int failures = 0;

#define CHECK(cond, ...)                                                                                              \
    do {                                                                                                              \
        if (cond) {                                                                                                   \
            printf("ok    ");                                                                                         \
        } else {                                                                                                      \
            printf("FAIL  ");                                                                                         \
            failures++;                                                                                               \
        }                                                                                                             \
        printf(__VA_ARGS__);                                                                                          \
        printf("\n");                                                                                                 \
    } while (0)

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

/* bytes written into the master reach the slave through the line discipline a little later */
static void settle(void)
{
    struct timespec t = {0, 30000000L};
    nanosleep(&t, NULL);
}

static void put(int master, const uint8_t *b, size_t n)
{
    if (write(master, b, n) != (ssize_t)n) {
        printf("FAIL  write to master\n");
        failures++;
    }
    settle();
}

int main(void)
{
    static const uint8_t hdr[2] = {0xAA, 0x55};
    uint8_t all[256], frame[256], buf[512], f8[8];
    char slave[128];
    int master, h, h2, i, n, r;
    double t0, dt;

    for (i = 0; i < 256; i++) {
        all[i] = (uint8_t)i;
    }
    master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master < 0 || grantpt(master) != 0 || unlockpt(master) != 0 || ptsname_r(master, slave, sizeof slave) != 0) {
        printf("FAIL  no pseudo-terminal (%s)\n", strerror(errno));
        return 1;
    }
    fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);
    printf("pseudo-terminal pair: master fd %d, slave %s\n", master, slave);

    /* settings */
    CHECK(o1_serial_open(slave, 115200, 9, 0, 1) == -EINVAL, "9 data bits refused (-EINVAL)");
    CHECK(o1_serial_open("/dev/o1-no-such-port", 115200, 8, 0, 1) == -ENOENT, "missing device gives -ENOENT");
    CHECK(o1_serial_open("/dev/null", 115200, 8, 0, 1) == -ENOTTY, "a device that is not a tty gives -ENOTTY");
    h = o1_serial_open(slave, 115200, 8, 0, 1);
    CHECK(h >= 0, "open %s at 115200 8N1 -> handle %d", slave, h);
    if (h < 0) {
        return 1;
    }

    /* nothing waiting: returns at once, frame unchanged */
    memset(frame, 0xEE, sizeof frame);
    t0 = now_s();
    r = o1_serial_read_frame(h, frame, 8, NULL, 0, 0);
    dt = now_s() - t0;
    CHECK(r == 0 && frame[0] == 0xEE && frame[7] == 0xEE, "no bytes: returns 0, frame unchanged");
    CHECK(dt < 0.001, "read without data took %.1f us (does not block)", dt * 1e6);

    /* all byte values pass unchanged into the driver */
    put(master, all, 256);
    r = o1_serial_read_frame(h, frame, 256, NULL, 0, 0);
    CHECK(r == 1 && memcmp(frame, all, 256) == 0, "256 byte values 0..255 read unchanged (raw mode)");

    /* no header, newest: 3.5 frames -> 3, the third; the half frame waits for the rest */
    put(master, all, 28);
    r = o1_serial_read_frame(h, f8, 8, NULL, 0, 0);
    CHECK(r == 3 && memcmp(f8, all + 16, 8) == 0, "no header, newest: 28 bytes -> 3 frames, newest = bytes 16..23");
    put(master, all + 28, 4);
    r = o1_serial_read_frame(h, f8, 8, NULL, 0, 0);
    CHECK(r == 1 && memcmp(f8, all + 24, 8) == 0, "half frame completed by the next bytes -> bytes 24..31");

    /* no header, in order: one frame per call */
    put(master, all + 100, 24);
    for (i = 0; i < 3; i++) {
        r = o1_serial_read_frame(h, f8, 8, NULL, 0, 1);
        CHECK(r == 1 && memcmp(f8, all + 100 + 8 * i, 8) == 0, "no header, in order: call %d -> frame %d", i + 1,
              i + 1);
    }
    r = o1_serial_read_frame(h, f8, 8, NULL, 0, 1);
    CHECK(r == 0 && memcmp(f8, all + 116, 8) == 0, "in order: 4th call -> 0, frame unchanged");

    /* header AA 55, length 6, newest */
    {
        static const uint8_t garbage_f1_f2[] = {1, 2, 3, 0xAA, 0xAA, 0x55, 0x10, 0x11, 0x12, 0x13,
                                                0xAA, 0x55, 0x20, 0x21, 0x22, 0x23};
        static const uint8_t f2[] = {0xAA, 0x55, 0x20, 0x21, 0x22, 0x23};
        static const uint8_t lost_f4_f5[] = {0xAA, 0x55, 0x30, 0x31, 0x32, /* one byte lost */
                                             0xAA, 0x55, 0x40, 0x41, 0x42, 0x43, 0xAA, 0x55, 0x50, 0x51, 0x52, 0x53};
        static const uint8_t f5[] = {0xAA, 0x55, 0x50, 0x51, 0x52, 0x53};
        static const uint8_t f6[] = {0xAA, 0x55, 0x60, 0x61, 0x62, 0x63};
        uint32_t skipped0 = o1_serial_skipped(h);
        put(master, garbage_f1_f2, sizeof garbage_f1_f2);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r == 2 && memcmp(frame, f2, 6) == 0, "header: garbage + 2 frames -> 2, newest = frame 2");
        CHECK(o1_serial_skipped(h) - skipped0 == 4, "header: 4 garbage bytes counted as skipped (%u)",
              (unsigned)(o1_serial_skipped(h) - skipped0));
        put(master, lost_f4_f5, sizeof lost_f4_f5);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r >= 1 && memcmp(frame, f5, 6) == 0, "header: after a lost byte the newest frame is right again (%d)",
              r);
        put(master, f6, 3);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r == 0 && memcmp(frame, f5, 6) == 0, "header: first half of a frame -> 0, frame unchanged");
        put(master, f6 + 3, 3);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r == 1 && memcmp(frame, f6, 6) == 0, "header: second half -> 1, the whole frame");
        put(master, f6, 1);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r == 0, "header split after its first byte -> 0");
        put(master, f5 + 1, 5);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 0);
        CHECK(r == 1 && memcmp(frame, f5, 6) == 0, "rest of the split header and payload -> 1, right frame");

        /* in order with a header */
        put(master, garbage_f1_f2 + 4, 12);
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 1);
        CHECK(r == 1 && frame[2] == 0x10, "header, in order: first call -> frame 1");
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 1);
        CHECK(r == 1 && frame[2] == 0x20, "header, in order: second call -> frame 2");
        r = o1_serial_read_frame(h, frame, 6, hdr, 2, 1);
        CHECK(r == 0 && frame[2] == 0x20, "header, in order: third call -> 0");
    }
    CHECK(o1_serial_read_frame(h, frame, 2, hdr, 2, 0) == -EINVAL, "header as long as the frame -> -EINVAL");

    /* many frames at once, more bytes than the driver's 4 KiB buffer: the newest frame is the last one written */
    {
        int written = 0, total = 0, calls = 0, most = 0;
        for (i = 0; i < 1000; i++) {
            uint8_t fr[8] = {0xAA, 0x55, (uint8_t)(i & 0xFF), (uint8_t)(i >> 8), 1, 2, 3, 4};
            if (write(master, fr, 8) != 8) {
                break;
            }
            written++;
        }
        settle();
        do {
            r = o1_serial_read_frame(h, f8, 8, hdr, 2, 0);
            if (r > 0) {
                total += r;
                most = r > most ? r : most;
            }
            calls++;
            settle();
        } while (r > 0 && calls < 100);
        CHECK(written * 8 > 4096 && total == written && f8[2] == ((written - 1) & 0xFF) &&
                  f8[3] == ((written - 1) >> 8),
              "%d frames (%d bytes) written at once: %d read in %d calls (%d in the largest), newest = last", written,
              written * 8, total, calls - 1, most);
    }

    /* write path: all byte values, no output processing */
    CHECK(o1_serial_write(h, all, 256) == 0, "write 256 bytes -> 0");
    settle();
    n = (int)read(master, buf, sizeof buf);
    CHECK(n == 256 && memcmp(buf, all, 256) == 0, "master received the 256 bytes unchanged (%d)", n);

    /* the Write block of the same port shares the handle; other settings are refused */
    h2 = o1_serial_open(slave, 115200, 8, 0, 1);
    CHECK(h2 == h, "second open with the same settings shares handle %d", h2);
    CHECK(o1_serial_open(slave, 9600, 8, 0, 1) == -EBUSY, "second open with other settings -> -EBUSY");
    o1_serial_close(h2);
    CHECK(o1_serial_write(h, "x", 1) == 0, "port still open after one of two users closed");
    settle();
    n = (int)read(master, buf, sizeof buf);
    CHECK(n == 1 && buf[0] == 'x', "byte arrived");

    /* a large write does not block: the rest is dropped with -EAGAIN */
    {
        static uint8_t big[1 << 16];
        int rc = 0, k;
        t0 = now_s();
        for (k = 0; k < 8 && rc == 0; k++) {
            rc = o1_serial_write(h, big, sizeof big);
        }
        dt = now_s() - t0;
        CHECK(rc == -EAGAIN && dt < 0.1, "writing up to 512 KiB unread -> -EAGAIN after %d calls, %.1f ms", k,
              dt * 1e3);
        while (read(master, buf, sizeof buf) > 0) {
        }
    }

    /* error codes */
    CHECK(o1_serial_read_frame(h + 1, frame, 8, NULL, 0, 0) == -EBADF, "unknown handle -> -EBADF");
    CHECK(o1_serial_read_frame(-13, frame, 8, NULL, 0, 0) == -13, "failed open's code passed on (-13)");
    close(master);
    r = o1_serial_read_frame(h, frame, 8, NULL, 0, 0);
    CHECK(r == -EIO, "other end gone -> %d (-EIO expected)", r);
    t0 = now_s();
    o1_serial_close(h);
    dt = now_s() - t0;
    CHECK(dt < 0.2 && o1_serial_write(h, "x", 1) == -EBADF, "close took %.1f ms; handle invalid afterwards",
          dt * 1e3);

    /* SBUS-like settings on a fresh pair: 100000 baud, even parity, 2 stop bits */
    master = posix_openpt(O_RDWR | O_NOCTTY);
    if (master >= 0 && grantpt(master) == 0 && unlockpt(master) == 0 && ptsname_r(master, slave, sizeof slave) == 0) {
        fcntl(master, F_SETFL, fcntl(master, F_GETFL) | O_NONBLOCK);
        h = o1_serial_open(slave, 100000, 8, 2, 2);
        CHECK(h >= 0, "open at 100000 baud 8E2 -> handle %d", h);
        put(master, all, 25);
        r = o1_serial_read_frame(h, frame, 25, all, 1, 0);
        CHECK(r == 1 && memcmp(frame, all, 25) == 0, "25-byte frame with 1-byte header read at 8E2");
        o1_serial_close(h);
        close(master);
    }

    printf(failures == 0 ? "SERIAL CHECK PASSED\n" : "SERIAL CHECK FAILED (%d)\n", failures);
    return failures == 0 ? 0 : 1;
}
