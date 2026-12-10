/* uses: o1_lps22df.c o1_spi.c o1_i2c.c linux arg=errors
 * periph_check.c - board test of toolbox/src/o1_lps22df.c, o1_spi.c and o1_i2c.c without Simulink (T3 Gemstone O1).
 * Build and run on the O1 (user in group i2c, board at rest, nothing on the header needed):
 *   gcc -std=gnu11 -O2 -Wall -Wextra -I ../../toolbox/src periph_check.c ../../toolbox/src/o1_lps22df.c \
 *       ../../toolbox/src/o1_spi.c ../../toolbox/src/o1_i2c.c -o periph_check && ./periph_check
 *   ./periph_check errors     only the error paths (any Linux computer, no devices touched)
 * 1. LPS22DF on /dev/spidev0.1 (50 Hz, averaging 16): 200 reads at 100 Hz; pressure 50..110 kPa (up to about 5000 m), temperature
 *    0..85 C, about half of the reads with a new sample, values that change, read time.
 * 2. SPI driver: WHO_AM_I of the LPS22DF (0xB4) with 8-bit words and with one 16-bit word.
 * 3. I2C driver on bus 2 (on-board devices): scan by 1-byte reads at 0x08..0x77 (as i2cdetect -r); AT24C512 EEPROM
 *    at 0x51: 16 bytes at word address 0x0000 with a 2-byte register address, compared with the kernel's eeprom file
 *    when it is readable (root). HDC2010 where the kernel's hdc2010 driver found it (/sys/bus/i2c/drivers/hdc2010;
 *    bus 3, 0x41 on image v2026.3; found through sysfs): ID registers 0xFC..0xFF =
 *    49 54 D0 07, as uint16 little and big endian; write, read back and restore TEMP_THR_L (0x0A, an interrupt
 *    threshold the driver does not use).
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <time.h>

#include "o1_i2c.h"
#include "o1_lps22df.h"
#include "o1_spi.h"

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

static void errors_only(void)
{
    uint8_t b[4] = {0, 0, 0, 0};
    double p, t;
    CHECK(o1_i2c_open(-1) == -EINVAL, "I2C bus -1 -> -EINVAL");
    CHECK(o1_i2c_open(250) == -ENOENT, "I2C bus 250 (no such device) -> -ENOENT");
    CHECK(o1_i2c_read(-2, 0x40, 0, 1, b, 1, 1, 0) == -2 && o1_i2c_read(5, 0x40, 0, 1, b, 1, 1, 0) == -EBADF,
          "I2C read on a failed or unknown handle -> its code / -EBADF");
    CHECK(o1_spi_open("/dev/null", 0, 1000000, 8) == -ENOTTY, "SPI on /dev/null -> -ENOTTY");
    CHECK(o1_spi_open("/dev/null", 4, 1000000, 8) == -EINVAL && o1_spi_open("/dev/null", 0, 1000000, 12) == -EINVAL,
          "SPI mode 4 or 12 bits per word -> -EINVAL");
    CHECK(o1_spi_transfer(3, b, b, 2) == -EBADF, "SPI transfer on an unknown handle -> -EBADF");
    CHECK(o1_lps22df_open("/dev/null", 7000000, 8, 7, 0) == -EINVAL, "LPS22DF 200 Hz with averaging 512 -> -EINVAL");
    CHECK(o1_lps22df_open("/dev/null", 20000000, 5, 2, 0) == -EINVAL, "LPS22DF SPI clock 20 MHz -> -EINVAL");
    CHECK(o1_lps22df_open("/dev/o1-none", 7000000, 5, 2, 0) == -ENOENT, "LPS22DF on a missing device -> -ENOENT");
    CHECK(o1_lps22df_read(-19, &p, &t) == -19 && p == 0.0 && t == 0.0, "LPS22DF read after a failed open -> its code");
}

static void barometer(void)
{
    double p, t, pmin = 1e9, pmax = -1e9, tmin = 1e9, tmax = -1e9, maxread = 0, t0, dt;
    int h, i, rc, fresh = 0, stale = 0, bad = 0;
    struct timespec due;
    h = o1_lps22df_open("/dev/spidev0.1", 7000000, 5, 2, 0);
    CHECK(h >= 0, "LPS22DF open on /dev/spidev0.1 (50 Hz, averaging 16) -> %d", h);
    if (h < 0) {
        return;
    }
    clock_gettime(CLOCK_MONOTONIC, &due);
    for (i = 0; i < 200; i++) {
        due.tv_nsec += 10000000L;
        if (due.tv_nsec >= 1000000000L) {
            due.tv_nsec -= 1000000000L;
            due.tv_sec++;
        }
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &due, NULL);
        t0 = now_s();
        rc = o1_lps22df_read(h, &p, &t);
        dt = now_s() - t0;
        maxread = dt > maxread ? dt : maxread;
        if (rc == 0) {
            fresh++;
        } else if (rc == 1) {
            stale++;
        } else {
            bad++;
            continue;
        }
        pmin = p < pmin ? p : pmin;
        pmax = p > pmax ? p : pmax;
        tmin = t < tmin ? t : tmin;
        tmax = t > tmax ? t : tmax;
    }
    o1_lps22df_close(h);
    printf("      pressure %.1f..%.1f Pa, temperature %.2f..%.2f C, new %d, repeated %d, errors %d, read <= %.0f us\n",
           pmin, pmax, tmin, tmax, fresh, stale, bad, maxread * 1e6);
    CHECK(bad == 0, "no read errors");
    CHECK(pmin > 50000 && pmax < 110000, "pressure within 50..110 kPa");
    CHECK(tmin > 0 && tmax < 85, "temperature within 0..85 C");
    CHECK(fresh >= 80 && fresh <= 120, "about one new sample every second read at 100 Hz (%d of 200)", fresh);
    CHECK(pmax > pmin, "pressure changes between samples (not stuck)");
}

static void spi(void)
{
    uint8_t tx[2] = {0x8F, 0x00}, rx[2] = {0, 0}, tx16[2] = {0x00, 0x8F};
    int h = o1_spi_open("/dev/spidev0.1", 3, 1000000, 8), rc;
    CHECK(h >= 0, "SPI open /dev/spidev0.1, mode 3, 1 MHz, 8 bits -> %d", h);
    if (h >= 0) {
        rc = o1_spi_transfer(h, tx, rx, 2);
        CHECK(rc == 0 && rx[1] == 0xB4, "LPS22DF WHO_AM_I through the SPI driver: 0x%02X", rx[1]);
        CHECK(o1_spi_transfer(h, tx, rx, 5000) == -EINVAL, "5000 bytes (over spidev's 4096) -> -EINVAL");
        o1_spi_close(h);
    }
    /* one 16-bit word 0x8F00, sent most significant bit first: the answer is in its low byte = rx[0] */
    h = o1_spi_open("/dev/spidev0.1", 3, 1000000, 16);
    if (h < 0) {
        printf("      16-bit words refused by the controller (%d); not checked\n", h);
        return;
    }
    rx[0] = rx[1] = 0;
    rc = o1_spi_transfer(h, tx16, rx, 2);
    CHECK(rc == 0 && rx[0] == 0xB4, "WHO_AM_I as one 16-bit word: low byte 0x%02X", rx[0]);
    CHECK(o1_spi_transfer(h, tx16, rx, 3) == -EINVAL, "3 bytes with 16-bit words -> -EINVAL");
    o1_spi_close(h);
}

/* bus and address of the HDC2010 from the kernel's driver folder (an entry such as "3-0041"); 3, 0x41 if none */
static void hdc2010_location(int *bus, int *addr)
{
    DIR *d = opendir("/sys/bus/i2c/drivers/hdc2010");
    struct dirent *e;
    *bus = 3;
    *addr = 0x41;
    while (d != NULL && (e = readdir(d)) != NULL) {
        int b, a;
        if (sscanf(e->d_name, "%d-%x", &b, &a) == 2) {
            *bus = b;
            *addr = a;
            break;
        }
    }
    if (d != NULL) {
        closedir(d);
    }
}

static void i2c(void)
{
    static const uint8_t ids[4] = {0x49, 0x54, 0xD0, 0x07};
    uint8_t b[16], e[16], orig = 0, back = 0, v = 0x5A;
    uint16_t w[2];
    int h, hh, a, n = 0, rc, hbus, ha;
    FILE *f;
    h = o1_i2c_open(2);
    CHECK(h >= 0, "I2C bus 2 open -> %d", h);
    if (h < 0) {
        return;
    }
    CHECK(o1_i2c_open(2) == h, "second open of bus 2 shares the handle");
    o1_i2c_close(h);
    printf("      devices answering on bus 2:");
    for (a = 0x08; a <= 0x77; a++) {
        if (o1_i2c_read(h, a, 0, 0, b, 1, 1, 0) == 0) {
            printf(" 0x%02X", a);
            n++;
        }
    }
    printf("\n");
    CHECK(n > 0, "%d devices answer", n);
    hdc2010_location(&hbus, &ha);
    hh = o1_i2c_open(hbus);
    CHECK(hh >= 0, "I2C bus %d open (HDC2010 at 0x%02X) -> %d", hbus, ha, hh);
    rc = o1_i2c_read(hh, ha, 0xFC, 1, b, 4, 1, 0);
    CHECK(rc == 0 && memcmp(b, ids, 4) == 0, "HDC2010 ID registers 0xFC..0xFF: %02X %02X %02X %02X (rc %d)", b[0],
          b[1], b[2], b[3], rc);
    rc = o1_i2c_read(hh, ha, 0xFC, 1, w, 4, 2, 0);
    CHECK(rc == 0 && w[0] == 0x5449 && w[1] == 0x07D0, "as uint16 little endian: 0x%04X 0x%04X", w[0], w[1]);
    rc = o1_i2c_read(hh, ha, 0xFC, 1, w, 4, 2, 1);
    CHECK(rc == 0 && w[0] == 0x4954 && w[1] == 0xD007, "as uint16 big endian: 0x%04X 0x%04X", w[0], w[1]);
    if (o1_i2c_read(hh, ha, 0x0A, 1, &orig, 1, 1, 0) == 0) {
        rc = o1_i2c_write(hh, ha, 0x0A, 1, &v, 1, 1, 0);
        rc = rc != 0 ? rc : o1_i2c_read(hh, ha, 0x0A, 1, &back, 1, 1, 0);
        CHECK(rc == 0 && back == v, "HDC2010 TEMP_THR_L written 0x%02X, read back 0x%02X", v, back);
        rc = o1_i2c_write(hh, ha, 0x0A, 1, &orig, 1, 1, 0);
        rc = rc != 0 ? rc : o1_i2c_read(hh, ha, 0x0A, 1, &back, 1, 1, 0);
        CHECK(rc == 0 && back == orig, "TEMP_THR_L restored to 0x%02X", orig);
    }
    if (hh != h) {
        o1_i2c_close(hh);
    }
    rc = o1_i2c_read(h, 0x7F + 1, 0, 1, b, 1, 1, 0);
    CHECK(rc == -EINVAL, "address 0x80 -> -EINVAL");
    rc = o1_i2c_read(h, 0x41, 0x00, 1, b, 1, 1, 0);
    CHECK(rc < 0, "no device at 0x41 -> %d", rc);
    rc = o1_i2c_read(h, 0x51, 0x0000, 2, b, 16, 1, 0);
    CHECK(rc == 0, "EEPROM 0x51, 16 bytes at word address 0x0000 (2-byte register address) -> %d", rc);
    f = fopen("/sys/bus/i2c/drivers/at24/2-0051/eeprom", "rb");
    if (f != NULL && fread(e, 1, 16, f) == 16) {
        CHECK(memcmp(b, e, 16) == 0, "same 16 bytes as the kernel's eeprom file");
    } else {
        printf("      eeprom file not readable (not root): first bytes %02X %02X %02X %02X, not compared\n", b[0], b[1],
               b[2], b[3]);
    }
    if (f != NULL) {
        fclose(f);
    }
    o1_i2c_close(h);
    CHECK(o1_i2c_read(h, 0x51, 0, 2, b, 1, 1, 0) == -EBADF, "closed bus -> -EBADF");
}

int main(int argc, char **argv)
{
    errors_only();
    if (argc < 2 || strcmp(argv[1], "errors") != 0) {
        barometer();
        spi();
        i2c();
    }
    printf(failures == 0 ? "PERIPHERAL CHECK PASSED\n" : "PERIPHERAL CHECK FAILED (%d)\n", failures);
    return failures == 0 ? 0 : 1;
}
