/* uses: o1_jpeg.c
 * vstream_check.c - checks toolbox/src/o1_vstream.c on any computer (Linux or macOS), no board:
 *   - image conversion from the MATLAB layout: row-major interleaved RGB and gray, downscaling by 2 and 3 (rounded
 *     block means), against a reference computed here;
 *   - datagram headers (magic, version, format, session, frame id, size, offset, width, height, index, count) and
 *     payloads that join up to the frame; JPEG payloads from SOI to EOI;
 *   - a full socket: with the socket call replaced to refuse datagrams after a budget, the frame goes out over
 *     several calls, new images are skipped meanwhile (status 0), no frame id is skipped, every frame arrives whole
 *     and is the image taken; a frame not out after 1 s is given up (fake clock);
 *   - errors: bad settings, wrong image size, a network error (frame given up, next image taken), bad handles;
 *   - real UDP over the loopback interface: 30 raw RGB frames in 512-byte datagrams and 30 JPEG frames, every
 *     datagram read back and joined.
 * It includes o1_vstream.c to replace the socket call and the clock.
 *   cc -std=gnu11 -Wall -Wextra -I ../../toolbox/src vstream_check.c ../../toolbox/src/o1_jpeg.c -o vstream_check
 *   ./vstream_check
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <errno.h>
#include <stddef.h>
#include <sys/socket.h>
#include <sys/types.h>

static ssize_t fake_sendmsg(int fd, const struct msghdr *m, int flags);
static long long fake_now(void);
#define O1_VS_SENDMSG fake_sendmsg
#define O1_VS_NOW_NS fake_now
#include "../../toolbox/src/o1_vstream.c"

#include <poll.h>

static int fails = 0;
#define CHECK(cond, ...)                                                                                              \
    do {                                                                                                              \
        if (!(cond)) {                                                                                                \
            fails++;                                                                                                  \
            printf("  FAIL (line %d): ", __LINE__);                                                                   \
            printf(__VA_ARGS__);                                                                                      \
            printf("\n");                                                                                             \
        }                                                                                                             \
    } while (0)

/* ---------------- fake socket and clock ---------------- */

#define LOG_MAX (8u << 20)
static int fk_real = 0;            /* 1: pass to the real sendmsg */
static long fk_budget = -1;        /* datagrams accepted before EAGAIN (-1: no limit) */
static int fk_error = 0;           /* errno to return for the next datagram, then 0 */
static long long fk_clock = 0;
static uint8_t *fk_log;            /* every accepted datagram, each preceded by its 4-byte length */
static size_t fk_log_len;
static long fk_sent;

static ssize_t fake_sendmsg(int fd, const struct msghdr *m, int flags)
{
    size_t n = 0, i;
    if (fk_real) {
        return sendmsg(fd, m, flags);
    }
    if (fk_error) {
        errno = fk_error;
        fk_error = 0;
        return -1;
    }
    if (fk_budget == 0) {
        errno = EAGAIN;
        return -1;
    }
    if (fk_budget > 0) {
        fk_budget--;
    }
    for (i = 0; i < (size_t)m->msg_iovlen; i++) {
        n += m->msg_iov[i].iov_len;
    }
    if (fk_log_len + 4 + n <= LOG_MAX) {
        memcpy(fk_log + fk_log_len, &n, 4);
        fk_log_len += 4;
        for (i = 0; i < (size_t)m->msg_iovlen; i++) {
            memcpy(fk_log + fk_log_len, m->msg_iov[i].iov_base, m->msg_iov[i].iov_len);
            fk_log_len += m->msg_iov[i].iov_len;
        }
    }
    fk_sent++;
    return (ssize_t)n;
}

static long long fake_now(void)
{
    return fk_real ? o1_vs_now_ns() : fk_clock;
}

/* ---------------- receiver side, written from the header layout in o1_vstream.h ---------------- */

static uint32_t rd16(const uint8_t *p) { return (uint32_t)p[0] | ((uint32_t)p[1] << 8); }
static uint32_t rd32(const uint8_t *p) { return rd16(p) | (rd16(p + 2) << 16); }

typedef struct {
    uint32_t id, size, w, h, format, count, session;
    uint8_t *data;
    uint8_t *got;
    uint32_t ngot;
    int complete;
} rframe_t;

#define RMAX 256
static rframe_t rf[RMAX];
static int nrf;
static int hdr_errors;

static void rx_reset(void)
{
    int i;
    for (i = 0; i < nrf; i++) {
        free(rf[i].data);
        free(rf[i].got);
    }
    memset(rf, 0, sizeof rf);
    nrf = 0;
    hdr_errors = 0;
}

static void rx_datagram(const uint8_t *d, size_t n, size_t max_datagram)
{
    uint32_t id, size, off, idx, cnt;
    rframe_t *f = NULL;
    int i;
    if (n < O1_VSTREAM_HEADER || n > max_datagram || memcmp(d, "O1VS", 4) != 0 || d[4] != 1 ||
        rd16(d + 6) != O1_VSTREAM_HEADER) {
        hdr_errors++;
        return;
    }
    id = rd32(d + 12);
    size = rd32(d + 16);
    off = rd32(d + 20);
    idx = rd16(d + 28);
    cnt = rd16(d + 30);
    for (i = 0; i < nrf; i++) {
        if (rf[i].id == id) {
            f = &rf[i];
        }
    }
    if (f == NULL) {
        if (nrf == RMAX) {
            hdr_errors++;
            return;
        }
        f = &rf[nrf++];
        f->id = id;
        f->size = size;
        f->format = d[5];
        f->session = rd32(d + 8);
        f->w = rd16(d + 24);
        f->h = rd16(d + 26);
        f->count = cnt;
        f->data = (uint8_t *)calloc(size ? size : 1, 1);
        f->got = (uint8_t *)calloc(cnt ? cnt : 1, 1);
    }
    /* every datagram of a frame must agree on the frame and fit it; offsets follow from the index */
    if (size != f->size || cnt != f->count || d[5] != f->format || rd32(d + 8) != f->session || idx >= cnt ||
        off != idx * (uint32_t)(max_datagram - O1_VSTREAM_HEADER) || off + (n - O1_VSTREAM_HEADER) > size ||
        (idx + 1 < cnt && n != max_datagram) || (idx + 1 == cnt && off + (n - O1_VSTREAM_HEADER) != size)) {
        hdr_errors++;
        return;
    }
    if (!f->got[idx]) {
        f->got[idx] = 1;
        f->ngot++;
        memcpy(f->data + off, d + O1_VSTREAM_HEADER, n - O1_VSTREAM_HEADER);
    }
    f->complete = f->ngot == f->count;
}

static void rx_log(size_t max_datagram)
{
    size_t p = 0;
    while (p + 4 <= fk_log_len) {
        size_t n = 0;
        memcpy(&n, fk_log + p, 4);
        rx_datagram(fk_log + p + 4, n, max_datagram);
        p += 4 + n;
    }
    fk_log_len = 0;
}

/* ---------------- images ---------------- */

/* MATLAB layout: element (r, c, k) at r + H c + H W k */
static void make_image(uint8_t *img, int w, int h, int rgb, int t)
{
    int r, c, k;
    for (k = 0; k < (rgb ? 3 : 1); k++) {
        for (c = 0; c < w; c++) {
            for (r = 0; r < h; r++) {
                img[r + (size_t)h * c + (size_t)h * w * k] = (uint8_t)((r * 7 + c * 13 + k * 50 + t * 11) & 0xFF);
            }
        }
    }
}

/* expected row-major interleaved image after downscaling by s */
static void expected(const uint8_t *img, int w, int h, int rgb, int s, uint8_t *out)
{
    const int C = rgb ? 3 : 1, ow = w / s, oh = h / s;
    int r, c, k, i, j;
    for (r = 0; r < oh; r++) {
        for (c = 0; c < ow; c++) {
            for (k = 0; k < C; k++) {
                unsigned sum = 0;
                for (i = 0; i < s; i++) {
                    for (j = 0; j < s; j++) {
                        sum += img[(r * s + i) + (size_t)h * (c * s + j) + (size_t)h * w * k];
                    }
                }
                out[((size_t)r * ow + c) * C + k] = (uint8_t)((sum + (unsigned)(s * s) / 2) / (unsigned)(s * s));
            }
        }
    }
}

/* ---------------- tests ---------------- */

static void test_layout(int w, int h, int rgb, int s, int maxd)
{
    const size_t in = (size_t)w * h * (rgb ? 3 : 1), out = (size_t)(w / s) * (h / s) * (rgb ? 3 : 1);
    uint8_t *img = (uint8_t *)malloc(in), *ref = (uint8_t *)malloc(out);
    int32_t hnd, st, bytes, t, bad = 0;
    uint32_t session = 0;
    rx_reset();
    fk_real = 0;
    fk_budget = -1;
    hnd = o1_vstream_open("10.1.2.3", 25300, 0, w, h, rgb, s, 0, maxd);
    CHECK(hnd >= 0, "open %dx%d rgb %d /%d: %d", w, h, rgb, s, hnd);
    for (t = 0; t < 5; t++) {
        make_image(img, w, h, rgb, t);
        st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
        CHECK(st == 1 && bytes == (int32_t)out, "frame %d: status %d, bytes %d (want 1, %zu)", t, st, bytes, out);
    }
    rx_log((size_t)maxd);
    CHECK(hdr_errors == 0 && nrf == 5, "%dx%d rgb %d /%d: %d header errors, %d frames", w, h, rgb, s, hdr_errors, nrf);
    for (t = 0; t < nrf; t++) {
        make_image(img, w, h, rgb, t);
        expected(img, w, h, rgb, s, ref);
        if (t == 0) {
            session = rf[0].session;
        }
        bad += !(rf[t].id == (uint32_t)t && rf[t].complete && rf[t].size == out && rf[t].w == (uint32_t)(w / s) &&
                 rf[t].h == (uint32_t)(h / s) && rf[t].format == (uint32_t)rgb && rf[t].session == session &&
                 memcmp(rf[t].data, ref, out) == 0);
    }
    CHECK(bad == 0, "%dx%d rgb %d /%d: %d frames differ from the expected image or header", w, h, rgb, s, bad);
    printf("  %dx%d %s, downscale %d, %d-byte datagrams: %d frames of %zu bytes in %u datagrams each, %s\n", w, h,
           rgb ? "RGB" : "gray", s, maxd, nrf, out, nrf ? rf[0].count : 0, bad == 0 && hdr_errors == 0 ? "exact" : "WRONG");
    o1_vstream_close(hnd);
    free(img);
    free(ref);
}

static void test_busy(void)
{
    const int w = 64, h = 48, maxd = 288;            /* 9216 bytes in 256-byte payloads: 36 datagrams */
    const size_t in = (size_t)w * h * 3;
    uint8_t *img = (uint8_t *)malloc(in), *ref = (uint8_t *)malloc(in);
    int32_t hnd, st, bytes, step, taken[64], ntaken = 0, skipped = 0, i, bad = 0;
    int f0;
    rx_reset();
    fk_real = 0;
    fk_clock = 0;
    hnd = o1_vstream_open("10.1.2.3", 25300, 0, w, h, 1, 1, 0, maxd);
    /* the socket takes 10 datagrams per step: a frame needs 4 steps */
    for (step = 0; step < 40; step++) {
        fk_budget = 10;
        fk_clock += 50000000LL;
        make_image(img, w, h, 1, step);
        st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
        if (st == 1) {
            taken[ntaken++] = step;
            bad += bytes != (int32_t)in;
        } else if (st == 0) {
            skipped++;
            bad += bytes != 0;
        } else {
            bad++;
        }
    }
    fk_budget = -1;
    rx_log((size_t)maxd);
    for (i = 0; i < nrf; i++) {
        bad += rf[i].id != (uint32_t)i;
        if (i < nrf - 1) {                               /* the last one is still being sent */
            make_image(img, w, h, 1, taken[rf[i].id]);
            expected(img, w, h, 1, 1, ref);
            bad += !rf[i].complete || memcmp(rf[i].data, ref, in) != 0;
        }
    }
    printf("  socket taking 10 datagrams per step, 36 per frame: %d steps, %d images taken, %d skipped; "
           "%d frames received, ids 0..%d without gaps, all but the last whole: %s\n",
           40, ntaken, skipped, nrf, nrf - 1, bad == 0 && hdr_errors == 0 ? "yes" : "NO");
    CHECK(bad == 0 && hdr_errors == 0, "busy socket: %d errors, %d header errors", bad, hdr_errors);
    /* frame k goes into the socket during step ceil(36 k / 10) - 1, when the one before it is out */
    CHECK(ntaken == 12 && nrf == 12 && skipped == 28, "busy socket: taken %d, frames %d, skipped %d", ntaken, nrf,
          skipped);
    for (i = 1; i < ntaken; i++) {
        CHECK(taken[i] == (36 * i + 9) / 10 - 1, "busy socket: frame %d taken at step %d, want %d", i, taken[i],
              (36 * i + 9) / 10 - 1);
    }

    /* a frame not out after 1 s is given up */
    f0 = fails;
    rx_reset();
    fk_budget = 5;
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);  /* finishes the last frame of the loop, may take this */
    fk_budget = 0;
    fk_clock += 1000;
    make_image(img, w, h, 1, 100);
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
    CHECK(st == 0, "socket full: status %d, want 0", st);
    fk_clock += 900000000LL;
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
    CHECK(st == 0, "0.9 s later: status %d, want 0 (frame still being sent)", st);
    fk_clock += 200000000LL;
    fk_budget = -1;
    make_image(img, w, h, 1, 101);
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
    CHECK(st == 1, "1.1 s later: status %d, want 1 (old frame given up, new one taken)", st);
    rx_log((size_t)maxd);
    expected(img, w, h, 1, 1, ref);
    CHECK(nrf >= 1 && rf[nrf - 1].complete && memcmp(rf[nrf - 1].data, ref, in) == 0 && nrf >= 2 &&
              !rf[nrf - 2].complete && rf[nrf - 1].id == rf[nrf - 2].id + 1,
          "give-up: the new frame must follow the unfinished one");
    printf("  frame stuck for 1.1 s: given up, next image taken with the next id: %s\n", fails == f0 ? "yes" : "NO");

    /* a network error gives the frame up; the next image is taken */
    rx_reset();
    fk_error = ENETUNREACH;
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
    CHECK(st == -ENETUNREACH && bytes == 0, "network error: status %d bytes %d", st, bytes);
    st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
    CHECK(st == 1, "after a network error: status %d", st);
    o1_vstream_close(hnd);
    free(img);
    free(ref);
}

static void test_errors(void)
{
    uint8_t img[12] = {0};
    int32_t h, bytes = 7;
    const int f0 = fails;
    fk_real = 0;
    fk_budget = -1;
    CHECK(o1_vstream_open("10.1.2.3", 0, 0, 2, 2, 1, 1, 0, 1472) == -EINVAL, "port 0 accepted");
    CHECK(o1_vstream_open("10.1.2.3", 25300, 0, 2, 2, 1, 3, 0, 1472) == -EINVAL, "downscale larger than the image");
    CHECK(o1_vstream_open("10.1.2.3", 25300, 0, 2, 2, 1, 1, 101, 1472) == -EINVAL, "quality 101 accepted");
    CHECK(o1_vstream_open("10.1.2.3", 25300, 0, 2, 2, 1, 1, 0, 95) == -EINVAL, "95-byte datagrams accepted");
    CHECK(o1_vstream_open("10.1.2.3", 25300, 0, 2, 2, 1, 1, 0, 65508) == -EINVAL, "65508-byte datagrams accepted");
    CHECK(o1_vstream_open("10.1.2", 25300, 0, 2, 2, 1, 1, 0, 1472) == -EINVAL, "bad address accepted");
    CHECK(o1_vstream_open("10.1.2.3", 25300, 0, 8192, 8192, 1, 1, 0, 96) == -EINVAL,
          "raw frame of more than 65535 datagrams accepted");
    h = o1_vstream_open("10.1.2.3", 25300, 0, 2, 2, 1, 1, 0, 1472);
    CHECK(h >= 0, "open: %d", h);
    CHECK(o1_vstream_send(h, img, 11, &bytes) == -EINVAL && bytes == 0, "wrong image size accepted");
    CHECK(o1_vstream_send(h, img, 12, NULL) == 1, "frame_bytes NULL refused");
    o1_vstream_close(h);
    CHECK(o1_vstream_send(h, img, 12, &bytes) == -EBADF, "closed handle accepted");
    CHECK(o1_vstream_send(-5, img, 12, &bytes) == -5, "negative handle not passed through");
    CHECK(o1_vstream_send(O1_VS_MAX, img, 12, &bytes) == -EBADF, "handle out of range accepted");
    printf("  bad settings, wrong image size and bad handles refused: %s\n", fails == f0 ? "yes" : "NO");
}

static void test_loopback(int quality)
{
    const int w = 96, h = 72, frames = 30, maxd = 512;
    const size_t in = (size_t)w * h * 3;
    uint8_t *img = (uint8_t *)malloc(in), *ref = (uint8_t *)malloc(in), buf[65536];
    struct sockaddr_in a;
    socklen_t al = sizeof a;
    int rx, t, bad = 0, rcvbuf = 4 << 20, idle = 0;
    int32_t hnd, st, bytes;
    rx_reset();
    fk_real = 1;
    rx = socket(AF_INET, SOCK_DGRAM, 0);
    setsockopt(rx, SOL_SOCKET, SO_RCVBUF, &rcvbuf, sizeof rcvbuf);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (rx < 0 || bind(rx, (struct sockaddr *)&a, sizeof a) != 0 || getsockname(rx, (struct sockaddr *)&a, &al) != 0) {
        printf("  loopback: no UDP socket here, skipped\n");
        return;
    }
    hnd = o1_vstream_open("127.0.0.1", ntohs(a.sin_port), 0, w, h, 1, 1, quality, maxd);
    CHECK(hnd >= 0, "loopback open: %d", hnd);
    for (t = 0; t < frames; t++) {
        make_image(img, w, h, 1, t);
        do {
            st = o1_vstream_send(hnd, img, (uint32_t)in, &bytes);
            for (;;) {                                   /* read what arrived */
                struct pollfd p = {rx, POLLIN, 0};
                ssize_t n;
                if (poll(&p, 1, st == 1 ? 0 : 5) <= 0) {
                    break;
                }
                n = recv(rx, buf, sizeof buf, 0);
                if (n > 0) {
                    rx_datagram(buf, (size_t)n, (size_t)maxd);
                }
            }
        } while (st == 0);
        CHECK(st == 1, "loopback frame %d: status %d", t, st);
    }
    while (idle < 20) {                                  /* the rest, until 100 ms of silence */
        struct pollfd p = {rx, POLLIN, 0};
        ssize_t n;
        if (poll(&p, 1, 5) <= 0) {
            idle++;
            continue;
        }
        n = recv(rx, buf, sizeof buf, 0);
        if (n > 0) {
            rx_datagram(buf, (size_t)n, (size_t)maxd);
        }
        idle = 0;
    }
    for (t = 0; t < nrf; t++) {
        bad += !(rf[t].id == (uint32_t)t && rf[t].complete);
        if (quality == 0) {
            make_image(img, w, h, 1, t);
            expected(img, w, h, 1, 1, ref);
            bad += rf[t].format != 1 || memcmp(rf[t].data, ref, in) != 0;
        } else {
            bad += rf[t].format != 3 || rf[t].size < 4 || rf[t].data[0] != 0xFF || rf[t].data[1] != 0xD8 ||
                   rf[t].data[rf[t].size - 2] != 0xFF || rf[t].data[rf[t].size - 1] != 0xD9;
        }
    }
    printf("  loopback UDP, %s, %d-byte datagrams: %d of %d frames received whole (%u datagrams each), %s\n",
           quality ? "JPEG" : "raw RGB", maxd, nrf, frames, nrf ? rf[0].count : 0,
           bad == 0 && hdr_errors == 0 ? "all as sent" : "ERRORS");
    CHECK(nrf == frames && bad == 0 && hdr_errors == 0, "loopback: %d frames, %d bad, %d header errors", nrf, bad,
          hdr_errors);
    o1_vstream_close(hnd);
    close(rx);
    fk_real = 0;
    free(img);
    free(ref);
}

int main(void)
{
    fk_log = (uint8_t *)malloc(LOG_MAX);
    printf("vstream_check:\n");
    test_layout(37, 23, 1, 1, 1472);
    test_layout(37, 23, 0, 1, 128);
    test_layout(64, 48, 1, 2, 1472);
    test_layout(65, 49, 0, 3, 200);
    test_layout(320, 240, 1, 1, 8192);
    test_busy();
    test_errors();
    test_loopback(0);
    test_loopback(80);
    rx_reset();
    free(fk_log);
    if (fails == 0) {
        printf("VSTREAM CHECK PASSED\n");
        return 0;
    }
    printf("VSTREAM CHECK FAILED (%d)\n", fails);
    return 1;
}
