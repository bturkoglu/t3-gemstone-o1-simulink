/* uses: linux
 * display_check.c - checks toolbox/src/o1_display.c without a display: the system calls it makes (open, ioctl,
 * mmap, munmap, read, close) and its clock are replaced by a simulated DRM device defined here. The simulated
 * /dev/dri/card0 has no mode setting (like a GPU-only card); card1 has two CRTCs, a DSI connector without a display
 * and an HDMI connector with a display offering 1920x1080 (preferred), 1366x768, 1280x720, 640x480 and an interlaced
 * 720x480; its dumb buffers have rows padded to 64 bytes and start filled with 0xAB.
 * Checks: card, connector, mode and CRTC choice; screen cleared to black and the mode set; each image drawn into the
 * hidden buffer pixel by pixel as nearest-neighbor scaling to fit (RGB) or 1:1 centered and cropped (gray), the rest
 * black; a page flip with event per image; images dropped (status 0) while a flip waits for its vertical blank and
 * when the kernel answers EBUSY; a flip without event forgotten after 1 s; connectors that change between two
 * queries; error codes for every failure on the way (no device, no permission, no mode setting, no display, no such
 * connector, mode not offered, another program holding the display, bad arguments, bad handles); nothing left open,
 * mapped or allocated after close or after a failed open.
 * It includes o1_display.c, so it builds on Linux only, with the kernel's DRM headers (drm/drm.h, drm/drm_mode.h:
 * linux-libc-dev on Ubuntu; elsewhere give their folder with -I). Without them it is skipped.
 *   gcc -std=gnu11 -Wall -Wextra -I../../toolbox/src display_check.c -o display_check && ./display_check
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include <stdio.h>

#if defined(__has_include)
#if !__has_include(<drm/drm.h>)
#define NO_DRM_HEADERS
#endif
#endif

#ifdef NO_DRM_HEADERS
int main(void)
{
    printf("display_check: no drm/drm.h here (linux-libc-dev on Ubuntu has it); skipped\n");
    return 77;
}
#else

#include <errno.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/types.h>

static int fake_open(const char *path, int flags, ...);
static int fake_close(int fd);
static int fake_ioctl(int fd, unsigned long req, void *arg);
static void *fake_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off);
static int fake_munmap(void *addr, size_t len);
static ssize_t fake_read(int fd, void *buf, size_t n);
static long long fake_now(void);
#define O1_DISP_OPEN fake_open
#define O1_DISP_CLOSE fake_close
#define O1_DISP_IOCTL fake_ioctl
#define O1_DISP_MMAP fake_mmap
#define O1_DISP_MUNMAP fake_munmap
#define O1_DISP_READ fake_read
#define O1_DISP_NOW_NS fake_now
#include "../../toolbox/src/o1_display.c"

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

/* ---------------- simulated DRM device ---------------- */

#define FD_CARD0 100
#define FD_CARD1 101
#define NBUF 8
#define CRTC_A 31
#define CRTC_B 32
#define CONN_DSI 40
#define CONN_HDMI 41
#define ENC_DSI 50
#define ENC_HDMI 51

typedef struct {
    int used, mapped, fb;
    uint32_t w, h, pitch;
    uint64_t size;
    uint8_t *mem;
} fbuf_t;

static struct {
    int card0_exists, card1_exists, open_errno; /* open_errno: errno for opening any card (0 = allowed) */
    int open0, open1;                           /* currently open */
    int master;                                 /* 1: allowed to set modes and flip */
    int hdmi_connected, dsi_connected;
    int grow_modes_once;                        /* add a mode between the two GETCONNECTOR calls, once */
    int extra_mode;
    int force_ebusy, drop_events;
    fbuf_t buf[NBUF];
    int next_fb;
    uint32_t scan_crtc, scan_fb, scan_conn;     /* what SETCRTC set */
    struct drm_mode_modeinfo scan_mode;
    int flip_pending;
    uint32_t flip_fb;
    uint64_t flip_data;
    uint8_t events[1024];
    size_t nevents;
    int setcrtc_calls, flip_calls, getconn_calls;
    long long now;
} fk;

static struct drm_mode_modeinfo mk_mode(int w, int h, int hz, int pref, int interlace)
{
    struct drm_mode_modeinfo m;
    memset(&m, 0, sizeof m);
    m.hdisplay = (uint16_t)w;
    m.vdisplay = (uint16_t)h;
    m.vrefresh = (uint32_t)hz;
    m.type = pref ? DRM_MODE_TYPE_PREFERRED : 0;
    m.flags = interlace ? DRM_MODE_FLAG_INTERLACE : 0;
    m.clock = (uint32_t)(w * h * hz / 1000);
    snprintf(m.name, sizeof m.name, "%dx%d%s", w, h, interlace ? "i" : "");
    return m;
}

static int hdmi_modes(struct drm_mode_modeinfo *m)
{
    int n = 0;
    m[n++] = mk_mode(1280, 720, 50, 0, 0);
    m[n++] = mk_mode(1920, 1080, 60, 1, 0);
    m[n++] = mk_mode(1920, 1080, 50, 0, 0);
    m[n++] = mk_mode(1366, 768, 60, 0, 0);
    m[n++] = mk_mode(1280, 720, 60, 0, 0);
    m[n++] = mk_mode(720, 480, 60, 0, 1);
    m[n++] = mk_mode(640, 480, 60, 0, 0);
    if (fk.extra_mode) {
        m[n++] = mk_mode(800, 600, 60, 0, 0);
    }
    return n;
}

static void fake_reset(void)
{
    int i;
    for (i = 0; i < NBUF; i++) {
        free(fk.buf[i].mem);
    }
    memset(&fk, 0, sizeof fk);
    fk.card0_exists = fk.card1_exists = 1;
    fk.master = 1;
    fk.hdmi_connected = 1;
    fk.next_fb = 200;
}

static int live_objects(void)
{
    int i, n = fk.open0 + fk.open1;
    for (i = 0; i < NBUF; i++) {
        n += fk.buf[i].used + fk.buf[i].mapped + (fk.buf[i].fb != 0);
    }
    return n;
}

static fbuf_t *buf_by_fb(uint32_t fb)
{
    int i;
    for (i = 0; i < NBUF; i++) {
        if (fk.buf[i].used && fk.buf[i].fb == (int)fb) {
            return &fk.buf[i];
        }
    }
    return NULL;
}

static void vblank(void)
{
    if (fk.flip_pending) {
        fk.scan_fb = fk.flip_fb;
        fk.flip_pending = 0;
        if (!fk.drop_events) {
            struct drm_event_vblank e;
            memset(&e, 0, sizeof e);
            e.base.type = DRM_EVENT_FLIP_COMPLETE;
            e.base.length = sizeof e;
            e.user_data = fk.flip_data;
            e.crtc_id = fk.scan_crtc;
            memcpy(fk.events + fk.nevents, &e, sizeof e);
            fk.nevents += sizeof e;
        }
    }
}

static int fail(int e)
{
    errno = e;
    return -1;
}

static int fake_open(const char *path, int flags, ...)
{
    if (!(flags & O_NONBLOCK) || !(flags & O_RDWR)) {
        return fail(EINVAL);
    }
    if (strcmp(path, "/dev/dri/card0") == 0 && fk.card0_exists) {
        if (fk.open_errno) {
            return fail(fk.open_errno);
        }
        fk.open0++;
        return FD_CARD0;
    }
    if (strcmp(path, "/dev/dri/card1") == 0 && fk.card1_exists) {
        if (fk.open_errno) {
            return fail(fk.open_errno);
        }
        fk.open1++;
        return FD_CARD1;
    }
    return fail(ENOENT);
}

static int fake_close(int fd)
{
    if (fd == FD_CARD0 && fk.open0 > 0) {
        fk.open0--;
        return 0;
    }
    if (fd == FD_CARD1 && fk.open1 > 0) {
        int i;
        fk.open1--;
        for (i = 0; i < NBUF; i++) {         /* the kernel frees what the file still holds */
            if (fk.buf[i].used && !fk.buf[i].mapped) {
                free(fk.buf[i].mem);
                memset(&fk.buf[i], 0, sizeof fk.buf[i]);
            }
        }
        return 0;
    }
    return fail(EBADF);
}

static int conn_ioctl(struct drm_mode_get_connector *c)
{
    struct drm_mode_modeinfo modes[16];
    int nm = 0, connected;
    uint32_t enc;
    fk.getconn_calls++;
    if (c->connector_id == CONN_HDMI) {
        connected = fk.hdmi_connected;
        enc = ENC_HDMI;
        c->connector_type = DRM_MODE_CONNECTOR_HDMIA;
    } else if (c->connector_id == CONN_DSI) {
        connected = fk.dsi_connected;
        enc = ENC_DSI;
        c->connector_type = DRM_MODE_CONNECTOR_DSI;
    } else {
        return fail(ENOENT);
    }
    if (connected && c->connector_id == CONN_HDMI) {
        nm = hdmi_modes(modes);
    } else if (connected) {
        modes[nm++] = mk_mode(800, 480, 60, 1, 0);
    }
    if (c->count_modes == 0 && fk.grow_modes_once && c->connector_id == CONN_HDMI) {
        fk.grow_modes_once = 0;              /* the next query will see one mode more */
        fk.extra_mode = 1;
    }
    c->connector_type_id = 1;
    c->connection = connected ? 1 : 2;
    c->encoder_id = 0;
    if (c->count_modes >= (uint32_t)nm && nm > 0) {
        memcpy((void *)(uintptr_t)c->modes_ptr, modes, sizeof modes[0] * (size_t)nm);
    }
    if (c->count_encoders >= 1) {
        memcpy((void *)(uintptr_t)c->encoders_ptr, &enc, sizeof enc);
    }
    if (c->count_props != 0) {
        return fail(EFAULT);                 /* the driver asks for no properties */
    }
    c->count_modes = (uint32_t)nm;
    c->count_encoders = 1;
    return 0;
}

static int fake_ioctl(int fd, unsigned long req, void *arg)
{
    if (fd != FD_CARD0 && fd != FD_CARD1) {
        return fail(EBADF);
    }
    if (fd == FD_CARD0) {                    /* a card without mode setting */
        if (req == DRM_IOCTL_GET_CAP) {
            ((struct drm_get_cap *)arg)->value = 0;
            return 0;
        }
        return fail(EOPNOTSUPP);
    }
    if (req == DRM_IOCTL_GET_CAP) {
        struct drm_get_cap *c = (struct drm_get_cap *)arg;
        c->value = c->capability == DRM_CAP_DUMB_BUFFER;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_GETRESOURCES) {
        struct drm_mode_card_res *r = (struct drm_mode_card_res *)arg;
        const uint32_t crtcs[2] = {CRTC_A, CRTC_B}, conns[2] = {CONN_DSI, CONN_HDMI};
        if (r->count_crtcs >= 2) {
            memcpy((void *)(uintptr_t)r->crtc_id_ptr, crtcs, sizeof crtcs);
        }
        if (r->count_connectors >= 2) {
            memcpy((void *)(uintptr_t)r->connector_id_ptr, conns, sizeof conns);
        }
        r->count_crtcs = 2;
        r->count_connectors = 2;
        r->count_encoders = 2;
        r->count_fbs = 0;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_GETCONNECTOR) {
        return conn_ioctl((struct drm_mode_get_connector *)arg);
    }
    if (req == DRM_IOCTL_MODE_GETENCODER) {
        struct drm_mode_get_encoder *e = (struct drm_mode_get_encoder *)arg;
        if (e->encoder_id == ENC_DSI) {
            e->possible_crtcs = 1u;          /* CRTC A */
        } else if (e->encoder_id == ENC_HDMI) {
            e->possible_crtcs = 2u;          /* CRTC B */
        } else {
            return fail(ENOENT);
        }
        e->crtc_id = 0;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_CREATE_DUMB) {
        struct drm_mode_create_dumb *c = (struct drm_mode_create_dumb *)arg;
        int i;
        if (c->bpp != 32 || c->width == 0 || c->height == 0 || c->flags != 0) {
            return fail(EINVAL);
        }
        for (i = 0; i < NBUF && fk.buf[i].used; i++) {
        }
        if (i == NBUF) {
            return fail(ENOMEM);
        }
        fk.buf[i].used = 1;
        fk.buf[i].w = c->width;
        fk.buf[i].h = c->height;
        fk.buf[i].pitch = (c->width * 4 + 63) & ~63u;
        fk.buf[i].size = (uint64_t)fk.buf[i].pitch * c->height;
        fk.buf[i].mem = (uint8_t *)malloc((size_t)fk.buf[i].size);
        memset(fk.buf[i].mem, 0xAB, (size_t)fk.buf[i].size);
        c->handle = (uint32_t)i + 1;
        c->pitch = fk.buf[i].pitch;
        c->size = fk.buf[i].size;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_ADDFB) {
        struct drm_mode_fb_cmd *f = (struct drm_mode_fb_cmd *)arg;
        fbuf_t *b = f->handle >= 1 && f->handle <= NBUF ? &fk.buf[f->handle - 1] : NULL;
        if (b == NULL || !b->used || b->fb || f->bpp != 32 || f->depth != 24 || f->pitch != b->pitch ||
            f->width != b->w || f->height != b->h) {
            return fail(EINVAL);
        }
        b->fb = fk.next_fb++;
        f->fb_id = (uint32_t)b->fb;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_MAP_DUMB) {
        struct drm_mode_map_dumb *m = (struct drm_mode_map_dumb *)arg;
        if (m->handle < 1 || m->handle > NBUF || !fk.buf[m->handle - 1].used) {
            return fail(ENOENT);
        }
        m->offset = (uint64_t)m->handle << 24;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_RMFB) {
        fbuf_t *b = buf_by_fb(*(uint32_t *)arg);
        if (b == NULL) {
            return fail(ENOENT);
        }
        if ((uint32_t)b->fb == fk.scan_fb || (fk.flip_pending && (uint32_t)b->fb == fk.flip_fb)) {
            fk.scan_fb = 0;                  /* removing a framebuffer in use turns the CRTC off */
            fk.flip_pending = 0;
        }
        b->fb = 0;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_DESTROY_DUMB) {
        struct drm_mode_destroy_dumb *x = (struct drm_mode_destroy_dumb *)arg;
        fbuf_t *b = x->handle >= 1 && x->handle <= NBUF ? &fk.buf[x->handle - 1] : NULL;
        if (b == NULL || !b->used) {
            return fail(ENOENT);
        }
        if (!b->mapped) {
            free(b->mem);
            memset(b, 0, sizeof *b);
        } else {
            b->used = 0;                     /* memory stays until munmap, as in the kernel */
        }
        return 0;
    }
    if (req == DRM_IOCTL_MODE_SETCRTC) {
        struct drm_mode_crtc *s = (struct drm_mode_crtc *)arg;
        fbuf_t *b = buf_by_fb(s->fb_id);
        fk.setcrtc_calls++;
        if (!fk.master) {
            return fail(EACCES);
        }
        if ((s->crtc_id != CRTC_A && s->crtc_id != CRTC_B) || b == NULL || s->count_connectors != 1 ||
            !s->mode_valid || b->w < s->mode.hdisplay || b->h < s->mode.vdisplay) {
            return fail(EINVAL);
        }
        fk.scan_crtc = s->crtc_id;
        fk.scan_fb = s->fb_id;
        fk.scan_conn = *(const uint32_t *)(uintptr_t)s->set_connectors_ptr;
        fk.scan_mode = s->mode;
        return 0;
    }
    if (req == DRM_IOCTL_MODE_PAGE_FLIP) {
        struct drm_mode_crtc_page_flip *f = (struct drm_mode_crtc_page_flip *)arg;
        fk.flip_calls++;
        if (!fk.master) {
            return fail(EACCES);
        }
        if (fk.flip_pending || fk.force_ebusy) {
            return fail(EBUSY);
        }
        if (f->crtc_id != fk.scan_crtc || buf_by_fb(f->fb_id) == NULL || !(f->flags & DRM_MODE_PAGE_FLIP_EVENT)) {
            return fail(EINVAL);
        }
        fk.flip_pending = 1;
        fk.flip_fb = f->fb_id;
        fk.flip_data = f->user_data;
        return 0;
    }
    return fail(ENOTTY);
}

static void *fake_mmap(void *addr, size_t len, int prot, int flags, int fd, off_t off)
{
    const uint64_t h = (uint64_t)off >> 24;
    (void)addr;
    if (fd != FD_CARD1 || !(prot & PROT_WRITE) || !(flags & MAP_SHARED) || h < 1 || h > NBUF ||
        !fk.buf[h - 1].used || len > fk.buf[h - 1].size) {
        errno = EINVAL;
        return MAP_FAILED;
    }
    fk.buf[h - 1].mapped = 1;
    return fk.buf[h - 1].mem;
}

static int fake_munmap(void *addr, size_t len)
{
    int i;
    (void)len;
    for (i = 0; i < NBUF; i++) {
        if (fk.buf[i].mapped && fk.buf[i].mem == addr) {
            fk.buf[i].mapped = 0;
            if (!fk.buf[i].used) {
                free(fk.buf[i].mem);
                memset(&fk.buf[i], 0, sizeof fk.buf[i]);
            }
            return 0;
        }
    }
    return fail(EINVAL);
}

static ssize_t fake_read(int fd, void *buf, size_t n)
{
    size_t k = 0;
    if (fd != FD_CARD1) {
        return fail(EBADF);
    }
    if (fk.nevents == 0) {
        return fail(EAGAIN);
    }
    while (k + sizeof(struct drm_event_vblank) <= fk.nevents && k + sizeof(struct drm_event_vblank) <= n) {
        k += sizeof(struct drm_event_vblank);
    }
    memcpy(buf, fk.events, k);
    memmove(fk.events, fk.events + k, fk.nevents - k);
    fk.nevents -= k;
    return (ssize_t)k;
}

static long long fake_now(void)
{
    return fk.now;
}

/* ---------------- helpers ---------------- */

static uint8_t *test_image(int w, int h, int rgb)
{
    uint8_t *p = (uint8_t *)malloc((size_t)w * h * (rgb ? 3 : 1));
    int r, c, k;
    for (k = 0; k < (rgb ? 3 : 1); k++) {
        for (c = 0; c < w; c++) {
            for (r = 0; r < h; r++) {
                p[r + (size_t)h * c + (size_t)h * w * k] = (uint8_t)((r * 3 + c * 5 + k * 70) & 0xFF);
            }
        }
    }
    return p;
}

/* checks the whole screen buffer: inside the rectangle the nearest source pixel, outside black */
static int check_screen(const fbuf_t *b, const uint8_t *img, int w, int h, int rgb, int fit, int *ox, int *oy,
                        int *ow, int *oh)
{
    const int sw = b ? (int)b->w : 0, sh = b ? (int)b->h : 0;
    int x, y, bad = 0, x0, y0, rw, rh, sx0 = 0, sy0 = 0;
    *ox = *oy = *ow = *oh = -1;
    if (b == NULL) {
        return -1;
    }
    if (fit) {
        if ((long long)sw * h <= (long long)sh * w) {
            rw = sw;
            rh = (int)((long long)h * sw / w);
        } else {
            rh = sh;
            rw = (int)((long long)w * sh / h);
        }
    } else {
        rw = w < sw ? w : sw;
        rh = h < sh ? h : sh;
        sx0 = (w - rw) / 2;
        sy0 = (h - rh) / 2;
    }
    x0 = (sw - rw) / 2;
    y0 = (sh - rh) / 2;
    for (y = 0; y < sh; y++) {
        for (x = 0; x < sw; x++) {
            uint32_t want = 0, got;
            memcpy(&got, b->mem + (size_t)y * b->pitch + (size_t)x * 4, 4);
            if (x >= x0 && x < x0 + rw && y >= y0 && y < y0 + rh) {
                /* source pixel whose center is nearest: floor((x - x0 + 0.5) * w / rw) */
                const int sx = fit ? (int)(((x - x0) + 0.5) * w / rw) : sx0 + x - x0;
                const int sy = fit ? (int)(((y - y0) + 0.5) * h / rh) : sy0 + y - y0;
                const size_t i = (size_t)sy + (size_t)h * sx, pl = (size_t)w * h;
                const uint32_t r = img[i], g = rgb ? img[i + pl] : r, bl = rgb ? img[i + 2 * pl] : r;
                want = (r << 16) | (g << 8) | bl;
            }
            bad += (got & 0xFFFFFFu) != want;
        }
    }
    *ox = x0;
    *oy = y0;
    *ow = rw;
    *oh = rh;
    return bad;
}

static int all_black(const fbuf_t *b)
{
    uint32_t y, x, bad = 0;
    for (y = 0; y < b->h; y++) {
        for (x = 0; x < b->w * 4; x++) {
            bad += b->mem[(size_t)y * b->pitch + x] != 0;
        }
    }
    return bad == 0;
}

/* ---------------- tests ---------------- */

static void test_fit_rgb(void)
{
    const int w = 640, h = 480;
    uint8_t *img = test_image(w, h, 1), *img2 = test_image(w, h, 1);
    fbuf_t *b;
    int hd, st, bad, x0, y0, rw, rh, flips;
    size_t i;
    for (i = 0; i < (size_t)w * h * 3; i++) {
        img2[i] = (uint8_t)(255 - img2[i]);
    }
    fake_reset();
    hd = o1_display_open("auto", "auto", 0, 0, w, h, 1, O1_DISPLAY_FIT);
    CHECK(hd >= 0, "open: %d", hd);
    if (hd < 0) {
        return;
    }
    CHECK(fk.open0 == 0 && fk.open1 == 1, "card0 (no mode setting) must be closed again, card1 open");
    CHECK(fk.scan_crtc == CRTC_B && fk.scan_conn == CONN_HDMI && fk.scan_mode.hdisplay == 1920 &&
              fk.scan_mode.vdisplay == 1080 && fk.scan_mode.vrefresh == 60,
          "mode set on CRTC %u, connector %u, %ux%u@%u; want CRTC %d, HDMI, 1920x1080@60 (preferred)", fk.scan_crtc,
          fk.scan_conn, fk.scan_mode.hdisplay, fk.scan_mode.vdisplay, fk.scan_mode.vrefresh, CRTC_B);
    b = buf_by_fb(fk.scan_fb);
    CHECK(b != NULL && all_black(b), "screen buffer after open is not black");
    CHECK(fk.buf[0].used && fk.buf[1].used && all_black(&fk.buf[0]) && all_black(&fk.buf[1]),
          "both buffers must be cleared");

    st = o1_display_show(hd, img, (uint32_t)(w * h * 3));
    CHECK(st == 1 && fk.flip_pending && fk.flip_calls == 1, "first image: status %d, flip pending %d", st,
          fk.flip_pending);
    b = buf_by_fb(fk.flip_fb);
    CHECK(b != NULL && (uint32_t)b->fb != fk.scan_fb, "flip must go to the other buffer");
    bad = check_screen(b, img, w, h, 1, 1, &x0, &y0, &rw, &rh);
    printf("  RGB 640x480 on 1920x1080 (fit): drawn at (%d, %d) as %dx%d, %d pixels differ from nearest neighbor "
           "or black border\n", x0, y0, rw, rh, bad);
    CHECK(bad == 0 && x0 == 240 && y0 == 0 && rw == 1440 && rh == 1080, "fit drawing wrong");

    flips = fk.flip_calls;
    st = o1_display_show(hd, img2, (uint32_t)(w * h * 3));
    CHECK(st == 0 && fk.flip_calls == flips, "image before the vertical blank: status %d, flips %d", st,
          fk.flip_calls - flips);
    vblank();
    st = o1_display_show(hd, img2, (uint32_t)(w * h * 3));
    b = buf_by_fb(fk.flip_fb);
    CHECK(st == 1 && b != NULL && (uint32_t)b->fb != fk.scan_fb, "after the vertical blank: status %d", st);
    CHECK(b != NULL && check_screen(b, img2, w, h, 1, 1, &x0, &y0, &rw, &rh) == 0, "second image drawn wrong");
    vblank();
    fk.force_ebusy = 1;
    st = o1_display_show(hd, img, (uint32_t)(w * h * 3));
    CHECK(st == 0, "kernel EBUSY: status %d, want 0", st);
    fk.force_ebusy = 0;

    /* a flip whose event never comes: dropped for 1 s, then forgotten */
    fk.drop_events = 1;
    st = o1_display_show(hd, img, (uint32_t)(w * h * 3));
    CHECK(st == 1, "status %d", st);
    vblank();                               /* flip done, but no event */
    fk.now += 900000000LL;
    st = o1_display_show(hd, img, (uint32_t)(w * h * 3));
    CHECK(st == 0, "0.9 s without event: status %d, want 0", st);
    fk.now += 200000000LL;
    st = o1_display_show(hd, img2, (uint32_t)(w * h * 3));
    CHECK(st == 1, "1.1 s without event: status %d, want 1", st);
    fk.drop_events = 0;
    printf("  images while a flip waits: dropped (0); kernel EBUSY: dropped; flip without event: dropped for 1 s, "
           "then shown: %s\n", fails == 0 ? "yes" : "NO");

    CHECK(o1_display_show(hd, img, (uint32_t)(w * h * 3 - 1)) == -EINVAL, "wrong image size accepted");
    CHECK(o1_display_show(hd, NULL, (uint32_t)(w * h * 3)) == -EINVAL, "no image accepted");
    o1_display_close(hd);
    CHECK(live_objects() == 0, "after close: %d files, buffers, maps or framebuffers left", live_objects());
    CHECK(o1_display_show(hd, img, (uint32_t)(w * h * 3)) == -EBADF, "closed handle accepted");
    CHECK(o1_display_show(-19, img, (uint32_t)(w * h * 3)) == -19, "negative handle not passed through");
    free(img);
    free(img2);
}

static void test_gray_none(void)
{
    uint8_t *small = test_image(100, 50, 0), *big = test_image(2000, 1000, 0);
    int hd, bad, x0, y0, rw, rh;
    fake_reset();
    hd = o1_display_open("/dev/dri/card1", "HDMI-A-1", 1280, 720, 100, 50, 0, O1_DISPLAY_NONE);
    CHECK(hd >= 0 && fk.scan_mode.hdisplay == 1280 && fk.scan_mode.vrefresh == 60,
          "1280x720 asked: got %ux%u@%u (want the 60 Hz one)", fk.scan_mode.hdisplay, fk.scan_mode.vdisplay,
          fk.scan_mode.vrefresh);
    CHECK(o1_display_show(hd, small, 5000) == 1, "gray image not shown");
    bad = check_screen(buf_by_fb(fk.flip_fb), small, 100, 50, 0, 0, &x0, &y0, &rw, &rh);
    printf("  gray 100x50 on 1280x720 (none): at (%d, %d) as %dx%d, %d pixels wrong\n", x0, y0, rw, rh, bad);
    CHECK(bad == 0 && x0 == 590 && y0 == 335, "gray 1:1 drawing wrong");
    o1_display_close(hd);

    hd = o1_display_open("auto", "", 1366, 768, 2000, 1000, 0, O1_DISPLAY_NONE);
    CHECK(hd >= 0 && fk.buf[0].pitch == 5504, "1366x768: open %d, pitch %u (want rows padded to 5504 bytes)", hd,
          fk.buf[0].pitch);
    CHECK(o1_display_show(hd, big, 2000000) == 1, "big gray image not shown");
    bad = check_screen(buf_by_fb(fk.flip_fb), big, 2000, 1000, 0, 0, &x0, &y0, &rw, &rh);
    printf("  gray 2000x1000 on 1366x768 with padded rows (none): center %dx%d shown, %d pixels wrong\n", rw, rh, bad);
    CHECK(bad == 0 && rw == 1366 && rh == 768, "cropped drawing wrong");
    o1_display_close(hd);
    CHECK(live_objects() == 0, "objects left: %d", live_objects());

    hd = o1_display_open("auto", "auto", 0, 0, 3, 1000, 1, O1_DISPLAY_FIT);   /* tall: fit by height */
    {
        uint8_t *tall = test_image(3, 1000, 1);
        CHECK(hd >= 0 && o1_display_show(hd, tall, 9000) == 1, "tall image not shown");
        bad = check_screen(buf_by_fb(fk.flip_fb), tall, 3, 1000, 1, 1, &x0, &y0, &rw, &rh);
        CHECK(bad == 0 && rh == 1080 && rw == 3, "tall image: %dx%d at (%d, %d), %d wrong", rw, rh, x0, y0, bad);
        free(tall);
    }
    o1_display_close(hd);
    free(small);
    free(big);
}

static void test_errors(void)
{
    uint8_t img[12] = {0};
    int hd;
    const int f0 = fails;

    fake_reset();
    CHECK(o1_display_open("auto", "auto", 800, 600, 2, 2, 1, 0) == -EINVAL, "800x600 is not offered");
    CHECK(live_objects() == 0, "objects left after a failed open: %d", live_objects());
    CHECK(o1_display_open("auto", "auto", 720, 480, 2, 2, 1, 0) == -EINVAL, "interlaced-only size must be refused");
    CHECK(o1_display_open("auto", "DSI-1", 0, 0, 2, 2, 1, 0) == -ENODEV, "DSI-1 has no display");
    CHECK(o1_display_open("auto", "HDMI-A-2", 0, 0, 2, 2, 1, 0) == -ENOENT, "HDMI-A-2 does not exist");
    CHECK(o1_display_open("/dev/dri/card0", "auto", 0, 0, 2, 2, 1, 0) == -EOPNOTSUPP, "card0 has no mode setting");
    CHECK(o1_display_open("/dev/dri/card7", "auto", 0, 0, 2, 2, 1, 0) == -ENOENT, "card7 does not exist");
    CHECK(live_objects() == 0, "objects left after failed opens: %d", live_objects());

    fk.master = 0;
    CHECK(o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 0) == -EACCES, "display held by another program");
    CHECK(fk.setcrtc_calls == 1 && live_objects() == 0, "after EACCES: %d objects left", live_objects());
    fk.master = 1;

    fk.hdmi_connected = 0;
    CHECK(o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 0) == -ENODEV, "no display connected");
    fk.dsi_connected = 1;
    hd = o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 0);
    CHECK(hd >= 0 && fk.scan_conn == CONN_DSI && fk.scan_crtc == CRTC_A, "the DSI panel must be used when HDMI is not "
          "connected (connector %u, CRTC %u)", fk.scan_conn, fk.scan_crtc);
    o1_display_close(hd);
    fk.hdmi_connected = 1;
    fk.dsi_connected = 0;

    fk.card0_exists = fk.card1_exists = 0;
    CHECK(o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 0) == -ENOENT, "no DRM device at all");
    fk.card0_exists = fk.card1_exists = 1;
    fk.open_errno = EACCES;
    CHECK(o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 0) == -EACCES, "no permission to open the cards");
    fk.open_errno = 0;

    fk.grow_modes_once = 1;
    hd = o1_display_open("auto", "auto", 800, 600, 2, 2, 1, 0);
    CHECK(hd >= 0 && fk.scan_mode.hdisplay == 800, "connector that changed between two queries: open %d", hd);
    o1_display_close(hd);

    CHECK(o1_display_open("auto", "auto", 0, 0, 0, 2, 1, 0) == -EINVAL, "width 0 accepted");
    CHECK(o1_display_open("auto", "auto", 0, 0, 2, 2, 1, 7) == -EINVAL, "scaling 7 accepted");
    CHECK(o1_display_open("auto", "auto", -1, 0, 2, 2, 1, 0) == -EINVAL, "negative mode accepted");
    hd = o1_display_open("auto", NULL, 0, 0, 2, 2, 1, 0);
    CHECK(hd >= 0 && o1_display_open("auto", NULL, 0, 0, 2, 2, 1, 0) >= 0 &&
              o1_display_open("auto", NULL, 0, 0, 2, 2, 1, 0) == -ENOSPC,
          "a third display must be refused (two handles)");
    o1_display_close(0);
    o1_display_close(1);
    CHECK(o1_display_show(O1_DISP_MAX, img, 12) == -EBADF, "handle out of range accepted");
    CHECK(live_objects() == 0, "objects left at the end: %d", live_objects());
    printf("  error codes: mode not offered, interlaced only, no display, no such connector, no mode setting, no "
           "device, held by another program, no permission, bad arguments, third handle: %s\n",
           fails == f0 ? "as specified" : "WRONG");
}

int main(void)
{
    printf("display_check (simulated DRM device):\n");
    test_fit_rgb();
    test_gray_none();
    test_errors();
    fake_reset();
    if (fails == 0) {
        printf("DISPLAY CHECK PASSED\n");
        return 0;
    }
    printf("DISPLAY CHECK FAILED (%d)\n", fails);
    return 1;
}

#endif
