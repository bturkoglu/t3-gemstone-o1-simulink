/*
 * o1_vstream.c - video stream from the O1 to a computer over UDP (see o1_vstream.h for the datagram layout).
 *
 * One frame at a time: the frame taken is kept until all its datagrams are in the socket. The socket is
 * non-blocking; when it is full (EAGAIN, ENOBUFS) the rest of the frame waits for the next call and new images are
 * skipped meanwhile, so the frame rate adapts to the link and nothing queues beyond one frame. Send buffer 4 MB
 * where the system allows it (Linux caps it at net.core.wmem_max).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_vstream.h"

#include "o1_jpeg.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/uio.h>
#include <time.h>
#include <unistd.h>

/* tests replace the socket call and the clock */
#ifndef O1_VS_SENDMSG
#define O1_VS_SENDMSG sendmsg
#endif
#ifndef O1_VS_NOW_NS
#define O1_VS_NOW_NS o1_vs_now_ns
#endif

#define O1_VS_MAX 4
#define O1_VS_GIVE_UP_NS 1000000000LL   /* a frame not out after 1 s is given up */
#define O1_VS_SNDBUF (4 << 20)

typedef struct {
    int fd;                      /* -1: slot free */
    struct sockaddr_in remote;
    int in_w, in_h, rgb, scale, w, h, quality;
    uint8_t format;
    size_t payload;              /* payload bytes per datagram */
    uint8_t *raw;                /* image to send, row-major, after downscaling */
    size_t raw_bytes;
    uint8_t *jpg;
    size_t jpg_cap;
    const uint8_t *frame;        /* frame being sent: raw or jpg */
    size_t frame_bytes;
    uint32_t session, next_id, id;
    uint32_t next_frag, nfrags;  /* nfrags 0: no frame being sent */
    long long taken_ns;
} o1_vs_t;

static o1_vs_t o1_vss[O1_VS_MAX];
static int o1_vs_ready = 0;

static long long o1_vs_now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000000LL + (long long)t.tv_nsec;
}

static o1_vs_t *o1_vs_get(int32_t h)
{
    return (h >= 0 && h < O1_VS_MAX && o1_vs_ready && o1_vss[h].fd >= 0) ? &o1_vss[h] : NULL;
}

static void o1_vs_free(o1_vs_t *s)
{
    if (s->fd >= 0) {
        close(s->fd);
    }
    free(s->raw);
    free(s->jpg);
    memset(s, 0, sizeof *s);
    s->fd = -1;
}

static void o1_vs_put16(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xFFu);
    p[1] = (uint8_t)((v >> 8) & 0xFFu);
}

static void o1_vs_put32(uint8_t *p, uint32_t v)
{
    o1_vs_put16(p, v & 0xFFFFu);
    o1_vs_put16(p + 2, v >> 16);
}

int32_t o1_vstream_open(const char *remote_ip, int32_t remote_port, int32_t local_port, int32_t width,
                        int32_t height, int32_t rgb, int32_t downscale, int32_t quality, int32_t max_datagram)
{
    struct sockaddr_in a;
    struct timespec t;
    o1_vs_t *s;
    uint32_t x;
    int h, fd, one = 1, buf = O1_VS_SNDBUF, rc;
    if (!o1_vs_ready) {
        for (h = 0; h < O1_VS_MAX; h++) {
            o1_vss[h].fd = -1;
        }
        o1_vs_ready = 1;
    }
    if (remote_ip == NULL || remote_port < 1 || remote_port > 65535 || local_port < 0 || local_port > 65535 ||
        width < 1 || width > 8192 || height < 1 || height > 8192 || downscale < 1 || downscale > 8 ||
        width / downscale < 1 || height / downscale < 1 || quality < 0 || quality > 100 ||
        max_datagram < O1_VSTREAM_HEADER + 64 || max_datagram > 65507) {
        fprintf(stderr, "o1_vstream: invalid settings\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_VS_MAX && o1_vss[h].fd >= 0; h++) {
    }
    if (h == O1_VS_MAX) {
        return -ENOSPC;
    }
    s = &o1_vss[h];
    memset(s, 0, sizeof *s);
    s->fd = -1;
    s->remote.sin_family = AF_INET;
    s->remote.sin_port = htons((uint16_t)remote_port);
    if (inet_pton(AF_INET, remote_ip, &s->remote.sin_addr) != 1) {
        fprintf(stderr, "o1_vstream: \"%s\" is not an IPv4 address\n", remote_ip);
        return -EINVAL;
    }
    s->in_w = width;
    s->in_h = height;
    s->rgb = rgb != 0;
    s->scale = downscale;
    s->w = width / downscale;
    s->h = height / downscale;
    s->quality = quality;
    s->format = (uint8_t)((quality > 0 ? 2 : 0) + s->rgb);
    s->payload = (size_t)max_datagram - O1_VSTREAM_HEADER;
    s->raw_bytes = (size_t)s->w * (size_t)s->h * (s->rgb ? 3u : 1u);
    if (quality == 0 && (s->raw_bytes + s->payload - 1) / s->payload > 65535u) {
        fprintf(stderr, "o1_vstream: a %d x %d frame needs more than 65535 datagrams; use larger datagrams\n",
                s->w, s->h);
        return -EINVAL;
    }
    s->raw = (uint8_t *)malloc(s->raw_bytes);
    if (quality > 0) {
        s->jpg_cap = o1_jpeg_bound(s->w, s->h, s->rgb ? 3 : 1);
        s->jpg = (uint8_t *)malloc(s->jpg_cap);
    }
    if (s->raw == NULL || (quality > 0 && s->jpg == NULL)) {
        o1_vs_free(s);
        return -ENOMEM;
    }
    fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        rc = -errno;
        o1_vs_free(s);
        return rc;
    }
    s->fd = fd;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != 0) {
        rc = -errno;
        o1_vs_free(s);
        return rc;
    }
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    setsockopt(fd, SOL_SOCKET, SO_SNDBUF, &buf, sizeof buf);   /* best effort */
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    a.sin_port = htons((uint16_t)local_port);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_vstream: cannot bind UDP port %d (%s)\n", (int)local_port, strerror(errno));
        o1_vs_free(s);
        return rc;
    }
    clock_gettime(CLOCK_REALTIME, &t);
    x = (uint32_t)t.tv_nsec ^ ((uint32_t)t.tv_sec << 7) ^ ((uint32_t)getpid() << 16) ^ ((uint32_t)h * 0x9E3779B9u);
    x ^= x >> 16;
    x *= 0x7FEB352Du;
    x ^= x >> 15;
    x *= 0x846CA68Bu;
    x ^= x >> 16;
    s->session = x;
    return h;
}

/* MATLAB layout (column-major planes) to row-major interleaved, with k x k block means when downscaling */
static void o1_vs_convert(o1_vs_t *s, const uint8_t *img)
{
    const size_t H = (size_t)s->in_h, plane = H * (size_t)s->in_w, C = s->rgb ? 3u : 1u;
    const size_t k = (size_t)s->scale, kk = k * k, oh = (size_t)s->h, ow = (size_t)s->w;
    size_t ch, r, r0, c, i, j;
    for (ch = 0; ch < C; ch++) {
        const uint8_t *src = img + ch * plane;
        uint8_t *dst = s->raw + ch;
        if (k == 1) {
            for (r0 = 0; r0 < oh; r0 += 16) {          /* 16-row strips keep source and destination in cache */
                const size_t r1 = r0 + 16 < oh ? r0 + 16 : oh;
                for (c = 0; c < ow; c++) {
                    const uint8_t *col = src + H * c;
                    for (r = r0; r < r1; r++) {
                        dst[(r * ow + c) * C] = col[r];
                    }
                }
            }
        } else {
            for (c = 0; c < ow; c++) {
                for (r = 0; r < oh; r++) {
                    unsigned sum = 0;
                    for (j = 0; j < k; j++) {
                        const uint8_t *col = src + H * (c * k + j) + r * k;
                        for (i = 0; i < k; i++) {
                            sum += col[i];
                        }
                    }
                    dst[(r * ow + c) * C] = (uint8_t)((sum + kk / 2) / kk);
                }
            }
        }
    }
}

/* Sends datagrams of the current frame until it is done or the socket is full. 0 or a negative error code (the
 * frame is then given up). */
static int o1_vs_pump(o1_vs_t *s)
{
    uint8_t hdr[O1_VSTREAM_HEADER];
    while (s->next_frag < s->nfrags) {
        const size_t off = (size_t)s->next_frag * s->payload;
        const size_t len = s->frame_bytes - off < s->payload ? s->frame_bytes - off : s->payload;
        struct iovec iov[2];
        struct msghdr m;
        ssize_t r;
        memcpy(hdr, "O1VS", 4);
        hdr[4] = 1;
        hdr[5] = s->format;
        o1_vs_put16(hdr + 6, O1_VSTREAM_HEADER);
        o1_vs_put32(hdr + 8, s->session);
        o1_vs_put32(hdr + 12, s->id);
        o1_vs_put32(hdr + 16, (uint32_t)s->frame_bytes);
        o1_vs_put32(hdr + 20, (uint32_t)off);
        o1_vs_put16(hdr + 24, (uint32_t)s->w);
        o1_vs_put16(hdr + 26, (uint32_t)s->h);
        o1_vs_put16(hdr + 28, s->next_frag);
        o1_vs_put16(hdr + 30, s->nfrags);
        iov[0].iov_base = hdr;
        iov[0].iov_len = sizeof hdr;
        iov[1].iov_base = (void *)(s->frame + off);
        iov[1].iov_len = len;
        memset(&m, 0, sizeof m);
        m.msg_name = &s->remote;
        m.msg_namelen = sizeof s->remote;
        m.msg_iov = iov;
        m.msg_iovlen = 2;
        r = O1_VS_SENDMSG(s->fd, &m, 0);
        if (r < 0) {
            const int err = errno;
            if (err == EINTR) {
                continue;
            }
            if (err == EAGAIN || err == EWOULDBLOCK || err == ENOBUFS) {
                return 0;                               /* socket full: the rest goes out in the next calls */
            }
            s->nfrags = 0;
            return -err;
        }
        s->next_frag++;
    }
    s->nfrags = 0;
    return 0;
}

int32_t o1_vstream_send(int32_t handle, const uint8_t *image, uint32_t nbytes, int32_t *frame_bytes)
{
    o1_vs_t *s = o1_vs_get(handle);
    long long now;
    size_t n;
    int rc;
    if (frame_bytes != NULL) {
        *frame_bytes = 0;
    }
    if (s == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (image == NULL || (size_t)nbytes != (size_t)s->in_w * (size_t)s->in_h * (s->rgb ? 3u : 1u)) {
        return -EINVAL;
    }
    now = O1_VS_NOW_NS();
    if (s->nfrags > 0) {
        if (now - s->taken_ns > O1_VS_GIVE_UP_NS) {
            s->nfrags = 0;
        } else {
            rc = o1_vs_pump(s);
            if (rc < 0) {
                return rc;
            }
            if (s->nfrags > 0) {
                return 0;
            }
        }
    }
    o1_vs_convert(s, image);
    if (s->quality > 0) {
        n = o1_jpeg_encode(s->raw, s->w, s->h, s->rgb ? 3 : 1, s->quality, s->jpg, s->jpg_cap);
        if (n == 0) {
            return -EIO;                                /* cannot happen: jpg_cap is the encoder's bound */
        }
        s->frame = s->jpg;
    } else {
        n = s->raw_bytes;
        s->frame = s->raw;
    }
    if ((n + s->payload - 1) / s->payload > 65535u) {
        return -EMSGSIZE;
    }
    s->frame_bytes = n;
    s->nfrags = (uint32_t)((n + s->payload - 1) / s->payload);
    s->next_frag = 0;
    s->id = s->next_id++;
    s->taken_ns = now;
    rc = o1_vs_pump(s);
    if (rc < 0) {
        return rc;
    }
    if (frame_bytes != NULL) {
        *frame_bytes = (int32_t)n;
    }
    return 1;
}

void o1_vstream_close(int32_t handle)
{
    o1_vs_t *s = o1_vs_get(handle);
    if (s != NULL) {
        o1_vs_free(s);
    }
}
