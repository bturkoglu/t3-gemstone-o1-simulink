/*
 * o1_v4l2.c - V4L2 video capture for the O1 Simulink blocks (see o1_v4l2.h).
 *
 * Single-planar capture (V4L2_BUF_TYPE_VIDEO_CAPTURE: UVC cameras, the AM67A CSI-2 receiver), memory-mapped
 * buffers, device opened with O_NONBLOCK so VIDIOC_DQBUF returns at once when no frame is ready. Streaming starts
 * in o1_v4l2_open (outside the real-time loop: starting a USB camera can take a few hundred ms).
 *
 * Conversion into the MATLAB layout (column-major, element (r, c, k) at r + H*c + H*W*k):
 *   YUYV / UYVY -> RGB: ITU-R BT.601 with limited range (Y 16..235), integer form
 *     C = Y - 16, D = U - 128, E = V - 128
 *     R = (298 C + 409 E + 128) / 256, G = (298 C - 100 D - 208 E + 128) / 256, B = (298 C + 516 D + 128) / 256,
 *     each clipped to 0..255; gray = Y.
 *   GREY -> gray as is; RGB = the gray value in all three planes.
 *   RGGB (raw Bayer) -> each 2 x 2 cell R G / G B gives R, the mean of its two G and B to all four of its pixels
 *     (no interpolation across cells, no white balance, no gamma: raw sensor colors); gray = mean of the four.
 * The converted image is kept, so the block outputs the newest image every step.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_v4l2.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__)

#include <fcntl.h>
#include <linux/videodev2.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <unistd.h>

#define O1_V4L2_MAX 4
#define O1_V4L2_BUFS 4

typedef struct {
    int fd;                      /* -1: slot free */
    int width, height, format, rgb;
    size_t bpl;                  /* bytes per line in the device's image */
    size_t need;                 /* bytes a complete frame fills */
    unsigned int nbufs;
    void *mem[O1_V4L2_BUFS];
    size_t len[O1_V4L2_BUFS];
    uint8_t *last;               /* newest converted image */
    size_t out_bytes;
    int first;                   /* no read yet */
} o1_cam_t;

static o1_cam_t o1_cams[O1_V4L2_MAX];
static int o1_cam_ready = 0;

static o1_cam_t *o1_cam_get(int32_t h)
{
    return (h >= 0 && h < O1_V4L2_MAX && o1_cams[h].fd >= 0) ? &o1_cams[h] : NULL;
}

static int o1_xioctl(int fd, unsigned long req, void *arg)
{
    int r;
    do {
        r = ioctl(fd, req, arg);
    } while (r < 0 && errno == EINTR);
    return r < 0 ? -errno : 0;
}

static int o1_cam_queue(o1_cam_t *c, unsigned int index)
{
    struct v4l2_buffer b;
    memset(&b, 0, sizeof b);
    b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    b.memory = V4L2_MEMORY_MMAP;
    b.index = index;
    return o1_xioctl(c->fd, VIDIOC_QBUF, &b);
}

static void o1_cam_release(o1_cam_t *c)
{
    unsigned int i;
    if (c->fd >= 0) {
        enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        o1_xioctl(c->fd, VIDIOC_STREAMOFF, &type);
    }
    for (i = 0; i < O1_V4L2_BUFS; i++) {
        if (c->mem[i] != NULL) {
            munmap(c->mem[i], c->len[i]);
        }
    }
    if (c->fd >= 0) {
        close(c->fd);
    }
    free(c->last);
    memset(c, 0, sizeof *c);
    c->fd = -1;
}

static uint8_t o1_clip(int v)
{
    return (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v));
}

static void o1_cam_convert(o1_cam_t *c, const uint8_t *src)
{
    const size_t H = (size_t)c->height, W = (size_t)c->width, plane = H * W;
    uint8_t *o = c->last;
    size_t r, x;

    if (c->format == O1_V4L2_YUYV || c->format == O1_V4L2_UYVY) {
        const int yuyv = c->format == O1_V4L2_YUYV;
        const int iy0 = yuyv ? 0 : 1, iu = yuyv ? 1 : 0, iy1 = yuyv ? 2 : 3, iv = yuyv ? 3 : 2;
        for (r = 0; r < H; r++) {
            const uint8_t *p = src + r * c->bpl;
            for (x = 0; x < W; x += 2, p += 4) {
                const size_t k0 = r + H * x, k1 = k0 + H;
                if (!c->rgb) {
                    o[k0] = p[iy0];
                    o[k1] = p[iy1];
                } else {
                    const int d = (int)p[iu] - 128, e = (int)p[iv] - 128;
                    const int cr = 409 * e + 128, cg = -100 * d - 208 * e + 128, cb = 516 * d + 128;
                    const int c0 = 298 * ((int)p[iy0] - 16), c1 = 298 * ((int)p[iy1] - 16);
                    o[k0] = o1_clip((c0 + cr) >> 8);
                    o[k0 + plane] = o1_clip((c0 + cg) >> 8);
                    o[k0 + 2 * plane] = o1_clip((c0 + cb) >> 8);
                    o[k1] = o1_clip((c1 + cr) >> 8);
                    o[k1 + plane] = o1_clip((c1 + cg) >> 8);
                    o[k1 + 2 * plane] = o1_clip((c1 + cb) >> 8);
                }
            }
        }
    } else if (c->format == O1_V4L2_GREY) {
        for (r = 0; r < H; r++) {
            const uint8_t *p = src + r * c->bpl;
            for (x = 0; x < W; x++) {
                o[r + H * x] = p[x];
            }
        }
        if (c->rgb) {
            memcpy(o + plane, o, plane);
            memcpy(o + 2 * plane, o, plane);
        }
    } else { /* RGGB */
        for (r = 0; r < H; r += 2) {
            const uint8_t *p0 = src + r * c->bpl, *p1 = p0 + c->bpl;
            for (x = 0; x < W; x += 2) {
                const size_t k = r + H * x;
                const unsigned int R = p0[x], G1 = p0[x + 1], G2 = p1[x], B = p1[x + 1];
                if (c->rgb) {
                    const uint8_t g = (uint8_t)((G1 + G2 + 1) >> 1);
                    o[k] = o[k + 1] = o[k + H] = o[k + H + 1] = (uint8_t)R;
                    o[k + plane] = o[k + 1 + plane] = o[k + H + plane] = o[k + H + 1 + plane] = g;
                    o[k + 2 * plane] = o[k + 1 + 2 * plane] = o[k + H + 2 * plane] = o[k + H + 1 + 2 * plane] =
                        (uint8_t)B;
                } else {
                    o[k] = o[k + 1] = o[k + H] = o[k + H + 1] = (uint8_t)((R + G1 + G2 + B + 2) >> 2);
                }
            }
        }
    }
}

int32_t o1_v4l2_open(const char *device, int32_t width, int32_t height, int32_t format, int32_t rgb)
{
    static const uint32_t fourcc[4] = {V4L2_PIX_FMT_YUYV, V4L2_PIX_FMT_UYVY, V4L2_PIX_FMT_GREY, V4L2_PIX_FMT_SRGGB8};
    static const char *const names[4] = {"YUYV", "UYVY", "GREY", "RGGB"};
    static const size_t bpp[4] = {2, 2, 1, 1};
    struct v4l2_capability cap;
    struct v4l2_format f;
    struct v4l2_requestbuffers req;
    enum v4l2_buf_type type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    o1_cam_t *c;
    uint32_t caps;
    unsigned int i;
    int h, rc;

    if (!o1_cam_ready) {
        for (h = 0; h < O1_V4L2_MAX; h++) {
            o1_cams[h].fd = -1;
        }
        o1_cam_ready = 1;
    }
    if (device == NULL || device[0] == 0 || width < 2 || height < 2 || format < 0 || format > 3) {
        return -EINVAL;
    }
    if ((format != O1_V4L2_GREY && width % 2 != 0) || (format == O1_V4L2_RGGB && height % 2 != 0)) {
        fprintf(stderr, "o1_v4l2: %s needs an even width%s\n", names[format],
                format == O1_V4L2_RGGB ? " and height" : "");
        return -EINVAL;
    }
    for (h = 0; h < O1_V4L2_MAX && o1_cams[h].fd >= 0; h++) {
    }
    if (h == O1_V4L2_MAX) {
        return -ENOSPC;
    }
    c = &o1_cams[h];
    memset(c, 0, sizeof *c);
    c->fd = open(device, O_RDWR | O_NONBLOCK | O_CLOEXEC);
    if (c->fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_v4l2: cannot open %s (%s)\n", device, strerror(errno));
        c->fd = -1;
        return rc;
    }
    c->width = width;
    c->height = height;
    c->format = format;
    c->rgb = rgb != 0;

    memset(&cap, 0, sizeof cap);
    if ((rc = o1_xioctl(c->fd, VIDIOC_QUERYCAP, &cap)) < 0) {
        fprintf(stderr, "o1_v4l2: %s is not a V4L2 device\n", device);
        goto fail;
    }
    caps = (cap.capabilities & V4L2_CAP_DEVICE_CAPS) ? cap.device_caps : cap.capabilities;
    if (!(caps & V4L2_CAP_VIDEO_CAPTURE) || !(caps & V4L2_CAP_STREAMING)) {
        fprintf(stderr, "o1_v4l2: %s (%s) is not a single-planar streaming capture device%s\n", device,
                (const char *)cap.card,
                (caps & V4L2_CAP_VIDEO_CAPTURE_MPLANE) ? " (multi-planar devices are not supported)" : "");
        rc = -ENOTSUP;
        goto fail;
    }

    memset(&f, 0, sizeof f);
    f.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    f.fmt.pix.width = (uint32_t)width;
    f.fmt.pix.height = (uint32_t)height;
    f.fmt.pix.pixelformat = fourcc[format];
    f.fmt.pix.field = V4L2_FIELD_NONE;
    if ((rc = o1_xioctl(c->fd, VIDIOC_S_FMT, &f)) < 0) {
        fprintf(stderr, "o1_v4l2: %s refused %dx%d %s (%s)\n", device, width, height, names[format], strerror(-rc));
        goto fail;
    }
    if (f.fmt.pix.width != (uint32_t)width || f.fmt.pix.height != (uint32_t)height ||
        f.fmt.pix.pixelformat != fourcc[format]) {
        const uint32_t pf = f.fmt.pix.pixelformat;
        fprintf(stderr, "o1_v4l2: %s offers %ux%u %c%c%c%c instead of %dx%d %s (v4l2-ctl -d %s --list-formats-ext "
                "lists what it can do)\n", device, f.fmt.pix.width, f.fmt.pix.height, (char)(pf & 0xff),
                (char)((pf >> 8) & 0xff), (char)((pf >> 16) & 0xff), (char)((pf >> 24) & 0xff), width, height,
                names[format], device);
        rc = -EINVAL;
        goto fail;
    }
    c->bpl = f.fmt.pix.bytesperline;
    if (c->bpl < (size_t)width * bpp[format]) {
        c->bpl = (size_t)width * bpp[format];
    }
    c->need = c->bpl * (size_t)(height - 1) + (size_t)width * bpp[format];

    memset(&req, 0, sizeof req);
    req.count = O1_V4L2_BUFS;
    req.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
    req.memory = V4L2_MEMORY_MMAP;
    if ((rc = o1_xioctl(c->fd, VIDIOC_REQBUFS, &req)) < 0 || req.count < 2) {
        fprintf(stderr, "o1_v4l2: %s gave no streaming buffers\n", device);
        rc = rc < 0 ? rc : -ENOMEM;
        goto fail;
    }
    c->nbufs = req.count < O1_V4L2_BUFS ? req.count : O1_V4L2_BUFS;
    for (i = 0; i < c->nbufs; i++) {
        struct v4l2_buffer b;
        void *m;
        memset(&b, 0, sizeof b);
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        b.index = i;
        if ((rc = o1_xioctl(c->fd, VIDIOC_QUERYBUF, &b)) < 0) {
            goto fail;
        }
        if (b.length < c->need) {
            fprintf(stderr, "o1_v4l2: %s buffers hold %u bytes, a frame needs %lu\n", device, b.length,
                    (unsigned long)c->need);
            rc = -EINVAL;
            goto fail;
        }
        m = mmap(NULL, b.length, PROT_READ, MAP_SHARED, c->fd, (off_t)b.m.offset);
        if (m == MAP_FAILED) {
            rc = -errno;
            goto fail;
        }
        c->mem[i] = m;
        c->len[i] = b.length;
        if ((rc = o1_cam_queue(c, i)) < 0) {
            goto fail;
        }
    }
    c->out_bytes = (size_t)width * (size_t)height * (c->rgb ? 3u : 1u);
    c->last = (uint8_t *)calloc(c->out_bytes, 1);
    if (c->last == NULL) {
        rc = -ENOMEM;
        goto fail;
    }
    if ((rc = o1_xioctl(c->fd, VIDIOC_STREAMON, &type)) < 0) {
        fprintf(stderr, "o1_v4l2: %s does not start streaming (%s)%s\n", device, strerror(-rc),
                rc == -EPIPE ? "; a CSI camera needs its sensor set to the same size and format first (media-ctl)"
                             : "");
        goto fail;
    }
    c->first = 1;
    return h;

fail:
    o1_cam_release(c);
    return rc;
}

int32_t o1_v4l2_read(int32_t handle, uint8_t *image, uint32_t nbytes)
{
    o1_cam_t *c = o1_cam_get(handle);
    struct v4l2_buffer b, newest;
    int32_t status = 0;
    int have = 0, rc;
    unsigned int k;

    if (c == NULL || nbytes != c->out_bytes) {
        memset(image, 0, nbytes);
        return c == NULL ? (handle < 0 ? handle : -EBADF) : -EINVAL;
    }
    memset(&newest, 0, sizeof newest);
    for (k = 0; k < 2 * c->nbufs; k++) { /* bounded: a driver cannot finish frames faster than this loop */
        memset(&b, 0, sizeof b);
        b.type = V4L2_BUF_TYPE_VIDEO_CAPTURE;
        b.memory = V4L2_MEMORY_MMAP;
        rc = o1_xioctl(c->fd, VIDIOC_DQBUF, &b);
        if (rc == -EAGAIN) {
            break;
        }
        if (rc < 0) {
            status = rc;
            break;
        }
        if (c->first || (b.flags & V4L2_BUF_FLAG_ERROR) || b.index >= c->nbufs ||
            (b.bytesused != 0 && b.bytesused < c->need)) {
            o1_cam_queue(c, b.index); /* stale, damaged or short frame */
            continue;
        }
        if (have) {
            o1_cam_queue(c, newest.index);
        }
        newest = b;
        have = 1;
    }
    c->first = 0;
    if (have) {
        o1_cam_convert(c, (const uint8_t *)c->mem[newest.index]);
        o1_cam_queue(c, newest.index);
        if (status == 0) {
            status = 1;
        }
    }
    memcpy(image, c->last, nbytes);
    return status;
}

void o1_v4l2_close(int32_t handle)
{
    o1_cam_t *c = o1_cam_get(handle);
    if (c != NULL) {
        o1_cam_release(c);
    }
}

#else /* not Linux: host test builds only */

int32_t o1_v4l2_open(const char *device, int32_t width, int32_t height, int32_t format, int32_t rgb)
{
    (void)device; (void)width; (void)height; (void)format; (void)rgb;
    return -1;
}

int32_t o1_v4l2_read(int32_t handle, uint8_t *image, uint32_t nbytes)
{
    memset(image, 0, nbytes);
    return handle < 0 ? handle : -1;
}

void o1_v4l2_close(int32_t handle)
{
    (void)handle;
}

#endif
