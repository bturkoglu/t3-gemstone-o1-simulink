/*
 * o1_display.c - images on a display through DRM/KMS for the O1 Simulink block o1.VideoDisplay (see o1_display.h).
 *
 * Open (outside the real-time loop): find a card with mode setting and a connected connector, pick the mode, a
 * CRTC the connector's encoders can drive, create two 32-bit XRGB8888 dumb buffers in the mode's size, map them,
 * clear them to black and set the mode with buffer 0 (DRM_IOCTL_MODE_SETCRTC). The device is opened with O_NONBLOCK.
 * Show: read the page-flip events waiting (non-blocking read); if the last flip has not completed, drop the image
 * (return 0); else draw the image into the other buffer and queue a flip to it (DRM_IOCTL_MODE_PAGE_FLIP with
 * DRM_MODE_PAGE_FLIP_EVENT), which returns at once. A flip without an event for 1 s (display switched off) is
 * forgotten, so showing goes on. The screen around the image stays black; only the image rectangle is written each
 * time, row by row from a row built in normal memory (dumb buffers are often write-combined: never read back).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_display.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__)

#include <drm/drm.h>
#include <drm/drm_mode.h>
#include <fcntl.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

/* tests replace the system calls and the clock (all of them, or none) */
#ifndef O1_DISP_OPEN
#define O1_DISP_OPEN open
#define O1_DISP_CLOSE close
#define O1_DISP_IOCTL ioctl
#define O1_DISP_MMAP mmap
#define O1_DISP_MUNMAP munmap
#define O1_DISP_READ read
#define O1_DISP_NOW_NS o1_disp_now_ns

static long long o1_disp_now_ns(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (long long)t.tv_sec * 1000000000LL + (long long)t.tv_nsec;
}
#endif

#define O1_DISP_MAX 2
#define O1_DISP_CARDS 16
#define O1_DISP_CONNECTED 1                  /* drm_mode_get_connector.connection: 1 connected, 2 not, 3 unknown */
#define O1_DISP_FLIP_TIMEOUT_NS 1000000000LL

typedef struct {
    uint32_t handle, pitch, fb;
    uint64_t size;
    uint8_t *map;
} o1_dbuf_t;

typedef struct {
    int fd;                                  /* -1: slot free */
    uint32_t crtc, conn;
    struct drm_mode_modeinfo mode;
    o1_dbuf_t buf[2];
    int front, pending;
    long long flip_ns;
    int width, height, rgb;                  /* input image */
    int out_w, out_h, x0, y0;                /* image rectangle on the screen */
    int *xmap, *ymap;                        /* source column of each screen column, source row of each screen row */
    uint32_t *row;                           /* one screen row of the image */
} o1_disp_t;

typedef struct {
    struct drm_mode_get_connector c;
    struct drm_mode_modeinfo *modes;
    uint32_t *encoders;
} o1_dconn_t;

static o1_disp_t o1_disps[O1_DISP_MAX];
static int o1_disp_ready = 0;

/* connector type names as the kernel prints them (DRM_MODE_CONNECTOR_*) */
static const char *const o1_dtype[] = {"Unknown", "VGA",    "DVI-I", "DVI-D",   "DVI-A",     "Composite", "SVIDEO",
                                       "LVDS",    "Component", "DIN", "DP",     "HDMI-A",    "HDMI-B",    "TV",
                                       "eDP",     "Virtual", "DSI",   "DPI",     "Writeback", "SPI",       "USB"};

static int o1_dioctl(int fd, unsigned long req, void *arg)
{
    int r;
    do {
        r = O1_DISP_IOCTL(fd, req, arg);
    } while (r < 0 && (errno == EINTR || errno == EAGAIN));
    return r < 0 ? -errno : 0;
}

static o1_disp_t *o1_disp_get(int32_t h)
{
    return (h >= 0 && h < O1_DISP_MAX && o1_disp_ready && o1_disps[h].fd >= 0) ? &o1_disps[h] : NULL;
}

static void o1_dconn_name(const struct drm_mode_get_connector *c, char *name, size_t n)
{
    const char *t = c->connector_type < sizeof o1_dtype / sizeof o1_dtype[0] ? o1_dtype[c->connector_type] : "Unknown";
    snprintf(name, n, "%s-%u", t, (unsigned)c->connector_type_id);
}

static void o1_dconn_free(o1_dconn_t *k)
{
    free(k->modes);
    free(k->encoders);
    memset(k, 0, sizeof *k);
}

/* Connector id with its modes and encoders. The first call (no modes asked) makes the kernel probe the display. */
static int o1_dconn_get(int fd, uint32_t id, o1_dconn_t *k)
{
    int tries, rc;
    memset(k, 0, sizeof *k);
    for (tries = 0; tries < 5; tries++) {
        struct drm_mode_get_connector c;
        uint32_t nm, ne;
        memset(&c, 0, sizeof c);
        c.connector_id = id;
        if ((rc = o1_dioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c)) != 0) {
            o1_dconn_free(k);
            return rc;
        }
        nm = c.count_modes;
        ne = c.count_encoders;
        free(k->modes);
        free(k->encoders);
        k->modes = (struct drm_mode_modeinfo *)calloc(nm ? nm : 1, sizeof *k->modes);
        k->encoders = (uint32_t *)calloc(ne ? ne : 1, sizeof *k->encoders);
        if (k->modes == NULL || k->encoders == NULL) {
            o1_dconn_free(k);
            return -ENOMEM;
        }
        c.modes_ptr = (uint64_t)(uintptr_t)k->modes;
        c.encoders_ptr = (uint64_t)(uintptr_t)k->encoders;
        c.count_props = 0;
        c.props_ptr = 0;
        c.prop_values_ptr = 0;
        if ((rc = o1_dioctl(fd, DRM_IOCTL_MODE_GETCONNECTOR, &c)) != 0) {
            o1_dconn_free(k);
            return rc;
        }
        if (c.count_modes <= nm && c.count_encoders <= ne) {
            k->c = c;
            return 0;
        }                                    /* the display changed between the two calls: ask again */
    }
    o1_dconn_free(k);
    return -EAGAIN;
}

/* CRTC and connector ids of the card */
static int o1_dresources(int fd, uint32_t **crtcs, uint32_t *ncrtc, uint32_t **conns, uint32_t *nconn)
{
    int tries, rc;
    *crtcs = *conns = NULL;
    for (tries = 0; tries < 5; tries++) {
        struct drm_mode_card_res r;
        uint32_t nc, nk;
        memset(&r, 0, sizeof r);
        if ((rc = o1_dioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &r)) != 0) {
            return rc;                       /* -EOPNOTSUPP or -EINVAL: no mode setting (e.g. a GPU-only card) */
        }
        nc = r.count_crtcs;
        nk = r.count_connectors;
        free(*crtcs);
        free(*conns);
        *crtcs = (uint32_t *)calloc(nc ? nc : 1, sizeof **crtcs);
        *conns = (uint32_t *)calloc(nk ? nk : 1, sizeof **conns);
        if (*crtcs == NULL || *conns == NULL) {
            rc = -ENOMEM;
            break;
        }
        memset(&r, 0, sizeof r);
        r.crtc_id_ptr = (uint64_t)(uintptr_t)*crtcs;
        r.count_crtcs = nc;
        r.connector_id_ptr = (uint64_t)(uintptr_t)*conns;
        r.count_connectors = nk;
        if ((rc = o1_dioctl(fd, DRM_IOCTL_MODE_GETRESOURCES, &r)) != 0) {
            break;
        }
        if (r.count_crtcs <= nc && r.count_connectors <= nk) {
            *ncrtc = r.count_crtcs;
            *nconn = r.count_connectors;
            return 0;
        }
    }
    free(*crtcs);
    free(*conns);
    *crtcs = *conns = NULL;
    return tries == 5 ? -EAGAIN : rc;
}

/* Finds the connector to use on an open card. 0 and *k filled; -ENODEV none connected (or the named one is not);
 * -ENOENT no connector of that name; other negative codes from the kernel (no mode setting on this card). When no
 * connector fits, the card's connectors are printed. */
static int o1_dfind_connector(int fd, const char *path, const char *want, o1_dconn_t *k, uint32_t **crtcs,
                              uint32_t *ncrtc)
{
    uint32_t *conns = NULL, nconn = 0, i;
    int rc, found = 0, any = !want[0] || strcmp(want, "auto") == 0;
    char name[48];
    if ((rc = o1_dresources(fd, crtcs, ncrtc, &conns, &nconn)) != 0) {
        return rc;
    }
    rc = -ENODEV;
    for (i = 0; i < nconn; i++) {
        if (o1_dconn_get(fd, conns[i], k) != 0) {
            continue;
        }
        o1_dconn_name(&k->c, name, sizeof name);
        if (!any && strcmp(name, want) != 0) {
            o1_dconn_free(k);
            continue;
        }
        found = 1;
        if (k->c.connection == O1_DISP_CONNECTED && k->c.count_modes > 0) {
            free(conns);
            return 0;
        }
        o1_dconn_free(k);
    }
    if (!any && !found) {
        rc = -ENOENT;
    }
    fprintf(stderr, "o1_display: %s: %s; its connectors:\n", path,
            rc == -ENOENT ? "no connector of that name" : "no display connected");
    for (i = 0; i < nconn; i++) {
        if (o1_dconn_get(fd, conns[i], k) == 0) {
            o1_dconn_name(&k->c, name, sizeof name);
            fprintf(stderr, "  %s %s\n", name, k->c.connection == O1_DISP_CONNECTED ? "connected" : "not connected");
            o1_dconn_free(k);
        }
    }
    free(conns);
    free(*crtcs);
    *crtcs = NULL;
    return rc;
}

static void o1_drelease(o1_disp_t *d)
{
    int b;
    for (b = 0; b < 2; b++) {
        o1_dbuf_t *u = &d->buf[b];
        if (u->map != NULL) {
            O1_DISP_MUNMAP(u->map, (size_t)u->size);
        }
        if (u->fb != 0) {
            o1_dioctl(d->fd, DRM_IOCTL_MODE_RMFB, &u->fb);
        }
        if (u->handle != 0) {
            struct drm_mode_destroy_dumb x;
            memset(&x, 0, sizeof x);
            x.handle = u->handle;
            o1_dioctl(d->fd, DRM_IOCTL_MODE_DESTROY_DUMB, &x);
        }
    }
    if (d->fd >= 0) {
        O1_DISP_CLOSE(d->fd);
    }
    free(d->xmap);
    free(d->ymap);
    free(d->row);
    memset(d, 0, sizeof *d);
    d->fd = -1;
}

static int o1_dpick_mode(const o1_dconn_t *k, int mode_w, int mode_h, struct drm_mode_modeinfo *m)
{
    uint32_t i;
    int best = -1;
    if (mode_w == 0 && mode_h == 0) {
        for (i = 0; i < k->c.count_modes; i++) {
            if (k->modes[i].type & DRM_MODE_TYPE_PREFERRED) {
                break;
            }
        }
        *m = k->modes[i < k->c.count_modes ? i : 0];
        return 0;
    }
    for (i = 0; i < k->c.count_modes; i++) {
        const struct drm_mode_modeinfo *x = &k->modes[i];
        if (x->hdisplay == mode_w && x->vdisplay == mode_h && !(x->flags & DRM_MODE_FLAG_INTERLACE) &&
            (best < 0 || x->vrefresh > k->modes[best].vrefresh)) {
            best = (int)i;
        }
    }
    if (best < 0) {
        fprintf(stderr, "o1_display: the display does not offer %d x %d; it offers:\n", mode_w, mode_h);
        for (i = 0; i < k->c.count_modes; i++) {
            fprintf(stderr, "  %u x %u, %u Hz%s%s\n", k->modes[i].hdisplay, k->modes[i].vdisplay,
                    k->modes[i].vrefresh, (k->modes[i].flags & DRM_MODE_FLAG_INTERLACE) ? " interlaced" : "",
                    (k->modes[i].type & DRM_MODE_TYPE_PREFERRED) ? " (preferred)" : "");
        }
        return -EINVAL;
    }
    *m = k->modes[best];
    return 0;
}

static uint32_t o1_dpick_crtc(int fd, const o1_dconn_t *k, const uint32_t *crtcs, uint32_t ncrtc)
{
    struct drm_mode_get_encoder e;
    uint32_t i, j;
    if (k->c.encoder_id != 0) {
        memset(&e, 0, sizeof e);
        e.encoder_id = k->c.encoder_id;
        if (o1_dioctl(fd, DRM_IOCTL_MODE_GETENCODER, &e) == 0 && e.crtc_id != 0) {
            return e.crtc_id;
        }
    }
    for (i = 0; i < k->c.count_encoders; i++) {
        memset(&e, 0, sizeof e);
        e.encoder_id = k->encoders[i];
        if (o1_dioctl(fd, DRM_IOCTL_MODE_GETENCODER, &e) != 0) {
            continue;
        }
        for (j = 0; j < ncrtc && j < 32; j++) {
            if (e.possible_crtcs & (1u << j)) {
                return crtcs[j];
            }
        }
    }
    return 0;
}

static int o1_dbuffers(o1_disp_t *d)
{
    int b, rc;
    for (b = 0; b < 2; b++) {
        o1_dbuf_t *u = &d->buf[b];
        struct drm_mode_create_dumb c;
        struct drm_mode_fb_cmd f;
        struct drm_mode_map_dumb m;
        void *p;
        memset(&c, 0, sizeof c);
        c.width = d->mode.hdisplay;
        c.height = d->mode.vdisplay;
        c.bpp = 32;
        if ((rc = o1_dioctl(d->fd, DRM_IOCTL_MODE_CREATE_DUMB, &c)) != 0) {
            return rc;
        }
        u->handle = c.handle;
        u->pitch = c.pitch;
        u->size = c.size;
        memset(&f, 0, sizeof f);
        f.width = c.width;
        f.height = c.height;
        f.pitch = c.pitch;
        f.bpp = 32;
        f.depth = 24;
        f.handle = c.handle;
        if ((rc = o1_dioctl(d->fd, DRM_IOCTL_MODE_ADDFB, &f)) != 0) {
            return rc;
        }
        u->fb = f.fb_id;
        memset(&m, 0, sizeof m);
        m.handle = c.handle;
        if ((rc = o1_dioctl(d->fd, DRM_IOCTL_MODE_MAP_DUMB, &m)) != 0) {
            return rc;
        }
        p = O1_DISP_MMAP(NULL, (size_t)c.size, PROT_READ | PROT_WRITE, MAP_SHARED, d->fd, (off_t)m.offset);
        if (p == MAP_FAILED) {
            return -errno;
        }
        u->map = (uint8_t *)p;
        memset(u->map, 0, (size_t)c.size);
    }
    return 0;
}

/* image rectangle on the screen and the source row and column of each of its pixels */
static int o1_dplace(o1_disp_t *d, int scaling)
{
    const int sw = d->mode.hdisplay, sh = d->mode.vdisplay, w = d->width, h = d->height;
    int x, y, sx0 = 0, sy0 = 0;
    if (scaling == O1_DISPLAY_FIT) {
        if ((long long)sw * h <= (long long)sh * w) {
            d->out_w = sw;
            d->out_h = (int)((long long)h * sw / w);
        } else {
            d->out_h = sh;
            d->out_w = (int)((long long)w * sh / h);
        }
        d->out_w = d->out_w < 1 ? 1 : d->out_w;
        d->out_h = d->out_h < 1 ? 1 : d->out_h;
    } else {
        d->out_w = w < sw ? w : sw;
        d->out_h = h < sh ? h : sh;
        sx0 = (w - d->out_w) / 2;
        sy0 = (h - d->out_h) / 2;
    }
    d->x0 = (sw - d->out_w) / 2;
    d->y0 = (sh - d->out_h) / 2;
    d->xmap = (int *)malloc(sizeof(int) * (size_t)d->out_w);
    d->ymap = (int *)malloc(sizeof(int) * (size_t)d->out_h);
    d->row = (uint32_t *)malloc(sizeof(uint32_t) * (size_t)d->out_w);
    if (d->xmap == NULL || d->ymap == NULL || d->row == NULL) {
        return -ENOMEM;
    }
    for (x = 0; x < d->out_w; x++) {              /* nearest neighbor, pixel centers */
        d->xmap[x] = scaling == O1_DISPLAY_FIT ? (int)(((2LL * x + 1) * w) / (2LL * d->out_w)) : sx0 + x;
    }
    for (y = 0; y < d->out_h; y++) {
        d->ymap[y] = scaling == O1_DISPLAY_FIT ? (int)(((2LL * y + 1) * h) / (2LL * d->out_h)) : sy0 + y;
    }
    return 0;
}

static void o1_ddraw(o1_disp_t *d, uint8_t *dst, uint32_t pitch, const uint8_t *img)
{
    const size_t H = (size_t)d->height, plane = H * (size_t)d->width;
    int x, y;
    for (y = 0; y < d->out_h; y++) {
        const size_t sy = (size_t)d->ymap[y];
        if (y == 0 || d->ymap[y] != d->ymap[y - 1]) {
            for (x = 0; x < d->out_w; x++) {
                const uint8_t *p = img + sy + H * (size_t)d->xmap[x];
                const uint32_t r = p[0], g = d->rgb ? p[plane] : r, b = d->rgb ? p[2 * plane] : r;
                d->row[x] = (r << 16) | (g << 8) | b;
            }
        }
        memcpy(dst + (size_t)(d->y0 + y) * pitch + (size_t)d->x0 * 4u, d->row, (size_t)d->out_w * 4u);
    }
}

/* everything after the connector is known; the card is d->fd */
static int o1_dsetup(o1_disp_t *d, const o1_dconn_t *k, const uint32_t *crtcs, uint32_t ncrtc, int mode_w,
                     int mode_h, int scaling, const char *path)
{
    struct drm_mode_crtc s;
    struct drm_get_cap cap;
    char name[48];
    int rc;
    o1_dconn_name(&k->c, name, sizeof name);
    memset(&cap, 0, sizeof cap);
    cap.capability = DRM_CAP_DUMB_BUFFER;
    if (o1_dioctl(d->fd, DRM_IOCTL_GET_CAP, &cap) != 0 || cap.value == 0) {
        fprintf(stderr, "o1_display: %s has no dumb buffers\n", path);
        return -EOPNOTSUPP;
    }
    if ((rc = o1_dpick_mode(k, mode_w, mode_h, &d->mode)) != 0) {
        return rc;
    }
    d->conn = k->c.connector_id;
    d->crtc = o1_dpick_crtc(d->fd, k, crtcs, ncrtc);
    if (d->crtc == 0) {
        fprintf(stderr, "o1_display: no display controller can drive %s\n", name);
        return -ENODEV;
    }
    if ((rc = o1_dbuffers(d)) != 0) {
        fprintf(stderr, "o1_display: cannot make the screen buffers (%s)\n", strerror(-rc));
        return rc;
    }
    if ((rc = o1_dplace(d, scaling)) != 0) {
        return rc;
    }
    memset(&s, 0, sizeof s);
    s.crtc_id = d->crtc;
    s.fb_id = d->buf[0].fb;
    s.set_connectors_ptr = (uint64_t)(uintptr_t)&d->conn;
    s.count_connectors = 1;
    s.mode = d->mode;
    s.mode_valid = 1;
    if ((rc = o1_dioctl(d->fd, DRM_IOCTL_MODE_SETCRTC, &s)) != 0) {
        if (rc == -EACCES || rc == -EPERM) {
            fprintf(stderr, "o1_display: another program holds the display (a desktop session?); stop it, e.g. "
                            "sudo systemctl stop display-manager, or use the video stream to the computer\n");
            return -EACCES;
        }
        fprintf(stderr, "o1_display: cannot set %u x %u on %s (%s)\n", d->mode.hdisplay, d->mode.vdisplay, name,
                strerror(-rc));
        return rc;
    }
    d->front = 0;
    d->pending = 0;
    fprintf(stderr, "o1_display: %s on %s, %u x %u at %u Hz, image %d x %d shown as %d x %d\n", path, name,
            d->mode.hdisplay, d->mode.vdisplay, d->mode.vrefresh, d->width, d->height, d->out_w, d->out_h);
    return 0;
}

int32_t o1_display_open(const char *device, const char *connector, int32_t mode_w, int32_t mode_h, int32_t width,
                        int32_t height, int32_t rgb, int32_t scaling)
{
    o1_disp_t *d;
    o1_dconn_t k;
    uint32_t *crtcs = NULL, ncrtc = 0;
    char path[64];
    int h, n, rc, kms = 0, other = 0, open_err = -ENOENT;
    const int any = device == NULL || !device[0] || strcmp(device, "auto") == 0;
    if (!o1_disp_ready) {
        for (h = 0; h < O1_DISP_MAX; h++) {
            o1_disps[h].fd = -1;
        }
        o1_disp_ready = 1;
    }
    if (width < 1 || width > 8192 || height < 1 || height > 8192 || mode_w < 0 || mode_h < 0 ||
        (scaling != O1_DISPLAY_FIT && scaling != O1_DISPLAY_NONE) || (!any && strlen(device) >= sizeof path)) {
        return -EINVAL;
    }
    if (connector == NULL) {
        connector = "";
    }
    for (h = 0; h < O1_DISP_MAX && o1_disps[h].fd >= 0; h++) {
    }
    if (h == O1_DISP_MAX) {
        return -ENOSPC;
    }
    d = &o1_disps[h];
    memset(d, 0, sizeof *d);
    d->width = width;
    d->height = height;
    d->rgb = rgb != 0;
    for (n = 0; n < (any ? O1_DISP_CARDS : 1); n++) {
        if (any) {
            snprintf(path, sizeof path, "/dev/dri/card%d", n);
        } else {
            snprintf(path, sizeof path, "%s", device);
        }
        d->fd = O1_DISP_OPEN(path, O_RDWR | O_CLOEXEC | O_NONBLOCK);
        if (d->fd < 0) {
            if (errno != ENOENT && open_err == -ENOENT) {
                open_err = -errno;               /* e.g. -EACCES: not in group video */
            }
            continue;
        }
        rc = o1_dfind_connector(d->fd, path, connector, &k, &crtcs, &ncrtc);
        if (rc == 0) {
            rc = o1_dsetup(d, &k, crtcs, ncrtc, mode_w, mode_h, scaling, path);
            o1_dconn_free(&k);
            free(crtcs);
            if (rc != 0) {
                o1_drelease(d);
                return rc;
            }
            return h;
        }
        if (rc == -ENODEV || rc == -ENOENT) {
            kms = kms ? kms : rc;                /* a card with mode setting, but without the display asked for */
        } else {
            other = other ? other : rc;          /* e.g. -EOPNOTSUPP: no mode setting (a GPU-only card) */
        }
        O1_DISP_CLOSE(d->fd);
    }
    d->fd = -1;
    if (kms != 0) {
        return kms;
    }
    if (other != 0) {
        if (any) {
            fprintf(stderr, "o1_display: no card with mode setting (%s)\n", strerror(-other));
        } else {
            fprintf(stderr, "o1_display: %s has no mode setting (%s)\n", device, strerror(-other));
        }
        return other;
    }
    if (open_err != -ENOENT) {
        fprintf(stderr, "o1_display: cannot open %s (%s); is the user in group video?\n", any ? "/dev/dri/card*" : device,
                strerror(-open_err));
        return open_err;
    }
    fprintf(stderr, "o1_display: no display device %s\n", any ? "(/dev/dri/card*)" : device);
    return -ENOENT;
}

/* reads the events waiting; a completed flip clears pending */
static void o1_ddrain(o1_disp_t *d)
{
    char buf[512];
    for (;;) {
        const ssize_t n = O1_DISP_READ(d->fd, buf, sizeof buf);
        size_t off = 0;
        if (n < 0 && errno == EINTR) {
            continue;
        }
        if (n <= 0) {
            return;                              /* EAGAIN: no event waiting */
        }
        while (off + sizeof(struct drm_event) <= (size_t)n) {
            struct drm_event ev;
            memcpy(&ev, buf + off, sizeof ev);
            if (ev.length < sizeof ev) {
                break;
            }
            if (ev.type == DRM_EVENT_FLIP_COMPLETE) {
                d->pending = 0;
            }
            off += ev.length;
        }
    }
}

int32_t o1_display_show(int32_t handle, const uint8_t *image, uint32_t nbytes)
{
    o1_disp_t *d = o1_disp_get(handle);
    struct drm_mode_crtc_page_flip f;
    long long now;
    int back, rc;
    if (d == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (image == NULL || (size_t)nbytes != (size_t)d->width * (size_t)d->height * (d->rgb ? 3u : 1u)) {
        return -EINVAL;
    }
    o1_ddrain(d);
    now = O1_DISP_NOW_NS();
    if (d->pending) {
        if (now - d->flip_ns < O1_DISP_FLIP_TIMEOUT_NS) {
            return 0;
        }
        d->pending = 0;                          /* no event for 1 s: the display is off or the event was lost */
    }
    back = 1 - d->front;
    o1_ddraw(d, d->buf[back].map, d->buf[back].pitch, image);
    memset(&f, 0, sizeof f);
    f.crtc_id = d->crtc;
    f.fb_id = d->buf[back].fb;
    f.flags = DRM_MODE_PAGE_FLIP_EVENT;
    f.user_data = (uint64_t)back;
    rc = o1_dioctl(d->fd, DRM_IOCTL_MODE_PAGE_FLIP, &f);
    if (rc == -EBUSY) {
        return 0;                                /* the kernel still has a flip queued */
    }
    if (rc != 0) {
        return rc;
    }
    d->front = back;
    d->pending = 1;
    d->flip_ns = now;
    return 1;
}

void o1_display_close(int32_t handle)
{
    o1_disp_t *d = o1_disp_get(handle);
    if (d != NULL) {
        o1_drelease(d);
    }
}

#else /* not Linux: host test builds only */

int32_t o1_display_open(const char *device, const char *connector, int32_t mode_w, int32_t mode_h, int32_t width,
                        int32_t height, int32_t rgb, int32_t scaling)
{
    (void)device; (void)connector; (void)mode_w; (void)mode_h; (void)width; (void)height; (void)rgb; (void)scaling;
    return -1;
}

int32_t o1_display_show(int32_t handle, const uint8_t *image, uint32_t nbytes)
{
    (void)image; (void)nbytes;
    return handle < 0 ? handle : -1;
}

void o1_display_close(int32_t handle)
{
    (void)handle;
}

#endif
