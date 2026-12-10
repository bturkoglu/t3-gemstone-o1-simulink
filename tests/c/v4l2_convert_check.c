/* uses: linux
 * v4l2_convert_check.c - checks the frame conversion of toolbox/src/o1_v4l2.c without a camera: YUYV and UYVY to RGB
 * against the BT.601 limited-range formula in floating point, Y to gray, GREY, raw Bayer RGGB cells, padded lines
 * (bytes per line > width), and the MATLAB column-major layout H x W x 3. It includes o1_v4l2.c to reach the
 * converter, so it builds on Linux only.
 *
 *   gcc -std=gnu11 -Wall -Wextra -I../../toolbox/src v4l2_convert_check.c -lm -o v4l2_convert_check
 *   ./v4l2_convert_check
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "../../toolbox/src/o1_v4l2.c"

#include <math.h>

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

static unsigned int rng = 12345u;
static uint8_t rnd8(void)
{
    rng = rng * 1103515245u + 12345u;
    return (uint8_t)(rng >> 16);
}

static double clip(double v)
{
    return v < 0 ? 0 : (v > 255 ? 255 : v);
}

static void setup(o1_cam_t *c, int w, int h, int fmt, int rgb, size_t bpp, size_t pad)
{
    memset(c, 0, sizeof *c);
    c->width = w;
    c->height = h;
    c->format = fmt;
    c->rgb = rgb;
    c->bpl = (size_t)w * bpp + pad;
    c->out_bytes = (size_t)w * (size_t)h * (rgb ? 3u : 1u);
    c->last = (uint8_t *)calloc(c->out_bytes, 1);
}

/* YUYV or UYVY, RGB and gray output, padded lines */
static void check_yuv(int fmt)
{
    enum { W = 64, H = 48, PAD = 24 };
    const int yuyv = fmt == O1_V4L2_YUYV;
    o1_cam_t c, g;
    uint8_t *src;
    double worst = 0;
    int r, x, k, layout_bad = 0;

    setup(&c, W, H, fmt, 1, 2, PAD);
    setup(&g, W, H, fmt, 0, 2, PAD);
    src = (uint8_t *)calloc(c.bpl * H, 1);
    for (r = 0; r < H; r++) {
        for (x = 0; x < 2 * W; x++) {
            src[r * c.bpl + (size_t)x] = rnd8();
        }
        for (x = 2 * W; x < (int)c.bpl; x++) {
            src[r * c.bpl + (size_t)x] = 0xEE; /* padding: must not show up */
        }
    }
    o1_cam_convert(&c, src);
    o1_cam_convert(&g, src);
    for (r = 0; r < H; r++) {
        for (x = 0; x < W; x++) {
            const uint8_t *p = src + r * c.bpl + (size_t)(x / 2) * 4;
            double Y = yuyv ? p[(x % 2) * 2] : p[(x % 2) * 2 + 1];
            double U = (yuyv ? p[1] : p[0]) - 128.0, V = (yuyv ? p[3] : p[2]) - 128.0;
            double ref[3];
            ref[0] = clip(1.164383 * (Y - 16) + 1.596027 * V);
            ref[1] = clip(1.164383 * (Y - 16) - 0.391762 * U - 0.812968 * V);
            ref[2] = clip(1.164383 * (Y - 16) + 2.017232 * U);
            for (k = 0; k < 3; k++) {
                double d = fabs(c.last[(size_t)r + (size_t)H * (size_t)x + (size_t)H * W * (size_t)k] - ref[k]);
                if (d > worst) {
                    worst = d;
                }
            }
            if (g.last[(size_t)r + (size_t)H * (size_t)x] != (uint8_t)Y) {
                layout_bad++;
            }
        }
    }
    printf("%s -> RGB: largest difference to BT.601 in floating point %.2f; -> gray: %d pixels not equal to Y\n",
           yuyv ? "YUYV" : "UYVY", worst, layout_bad);
    CHECK(worst <= 2.0, "%s RGB differs by %.2f", yuyv ? "YUYV" : "UYVY", worst);
    CHECK(layout_bad == 0, "%s gray layout", yuyv ? "YUYV" : "UYVY");
    free(src);
    free(c.last);
    free(g.last);
}

static void check_grey(void)
{
    enum { W = 7, H = 5, PAD = 9 };
    o1_cam_t c, g;
    uint8_t src[H * (W + PAD)];
    int r, x, bad = 0;

    setup(&c, W, H, O1_V4L2_GREY, 1, 1, PAD);
    setup(&g, W, H, O1_V4L2_GREY, 0, 1, PAD);
    for (r = 0; r < H; r++) {
        for (x = 0; x < W + PAD; x++) {
            src[r * (W + PAD) + x] = x < W ? (uint8_t)(10 * r + x) : 0xEE;
        }
    }
    o1_cam_convert(&c, src);
    o1_cam_convert(&g, src);
    for (r = 0; r < H; r++) {
        for (x = 0; x < W; x++) {
            uint8_t v = (uint8_t)(10 * r + x);
            size_t k = (size_t)r + (size_t)H * (size_t)x;
            bad += g.last[k] != v || c.last[k] != v || c.last[k + H * W] != v || c.last[k + 2 * H * W] != v;
        }
    }
    printf("GREY (odd width, padded lines) -> gray and RGB: %d wrong pixels\n", bad);
    CHECK(bad == 0, "GREY conversion");
    free(c.last);
    free(g.last);
}

static void check_rggb(void)
{
    enum { W = 6, H = 4, PAD = 2 };
    o1_cam_t c, g;
    uint8_t src[H * (W + PAD)];
    int r, x, bad = 0;

    setup(&c, W, H, O1_V4L2_RGGB, 1, 1, PAD);
    setup(&g, W, H, O1_V4L2_RGGB, 0, 1, PAD);
    for (r = 0; r < H; r++) {
        for (x = 0; x < W + PAD; x++) {
            src[r * (W + PAD) + x] = rnd8();
        }
    }
    o1_cam_convert(&c, src);
    o1_cam_convert(&g, src);
    for (r = 0; r < H; r++) {
        for (x = 0; x < W; x++) {
            const int r0 = r & ~1, x0 = x & ~1;
            const int R = src[r0 * (W + PAD) + x0], G1 = src[r0 * (W + PAD) + x0 + 1];
            const int G2 = src[(r0 + 1) * (W + PAD) + x0], B = src[(r0 + 1) * (W + PAD) + x0 + 1];
            size_t k = (size_t)r + (size_t)H * (size_t)x;
            bad += c.last[k] != R || c.last[k + H * W] != (G1 + G2 + 1) / 2 || c.last[k + 2 * H * W] != B ||
                   g.last[k] != (R + G1 + G2 + B + 2) / 4;
        }
    }
    printf("RGGB (raw Bayer) -> RGB and gray, 2 x 2 cells: %d wrong pixels\n", bad);
    CHECK(bad == 0, "RGGB conversion");
    free(c.last);
    free(g.last);
}

static void check_api(void)
{
    uint8_t img[12];
    int h;
    memset(img, 7, sizeof img);
    CHECK(o1_v4l2_read(-2, img, sizeof img) == -2 && img[0] == 0 && img[11] == 0, "failed handle: zeros and code");
    CHECK(o1_v4l2_open("/dev/video0", 3, 4, O1_V4L2_YUYV, 1) == -EINVAL, "odd width for YUYV accepted");
    CHECK(o1_v4l2_open("/dev/video0", 4, 3, O1_V4L2_RGGB, 1) == -EINVAL, "odd height for RGGB accepted");
    h = o1_v4l2_open("/dev/no-such-video", 640, 480, O1_V4L2_YUYV, 1);
    printf("missing device: open %d\n", h);
    CHECK(h == -ENOENT, "missing device should give -ENOENT");
    h = o1_v4l2_open("/dev/null", 640, 480, O1_V4L2_YUYV, 1);
    printf("not a V4L2 device (/dev/null): open %d\n", h);
    CHECK(h < 0, "/dev/null accepted as a camera");
}

int main(void)
{
    check_yuv(O1_V4L2_YUYV);
    check_yuv(O1_V4L2_UYVY);
    check_grey();
    check_rggb();
    check_api();
    if (fails != 0) {
        printf("V4L2 CONVERSION CHECK FAILED (%d)\n", fails);
        return 1;
    }
    printf("V4L2 CONVERSION CHECK PASSED\n");
    return 0;
}
