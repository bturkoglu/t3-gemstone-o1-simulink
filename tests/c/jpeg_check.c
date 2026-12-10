/* uses: o1_jpeg.c arg=dir
 * jpeg_check.c - checks toolbox/src/o1_jpeg.c on any computer (Linux or macOS):
 *   - stream layout: SOI, APP0 JFIF, DQT, SOF0, DHT, SOS, coded data with 0xFF 0x00 stuffing, EOI; segment lengths;
 *   - Huffman tables: counts match the symbols, each AC table holds the 162 baseline run/size symbols once, each DC
 *     table 0..11, codes form a prefix code without the all-ones code;
 *   - round trip through a small baseline decoder written here from T.81 (Huffman decoding, dequantization, inverse
 *     DCT by the formula, nearest chroma upsampling): PSNR of smooth images, gray and RGB, sizes that are not
 *     multiples of 8 or 16, several qualities;
 *   - worst case: random noise at quality 100 stays within o1_jpeg_bound; a buffer one byte short is refused;
 *   - when djpeg (libjpeg-turbo) is installed, the files are also decoded by it (an independent decoder).
 * The folder given as argument receives the test files.
 *   cc -std=gnu11 -Wall -Wextra -I ../../toolbox/src jpeg_check.c ../../toolbox/src/o1_jpeg.c -lm -o jpeg_check
 *   ./jpeg_check <empty folder>
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "o1_jpeg.h"

#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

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

/* ---------------- test images ---------------- */

static uint8_t *smooth_image(int w, int h, int c, int phase)
{
    uint8_t *p = (uint8_t *)malloc((size_t)w * (size_t)h * (size_t)c);
    int x, y, k;
    for (y = 0; y < h; y++) {
        for (x = 0; x < w; x++) {
            for (k = 0; k < c; k++) {
                const double v = 128 + 90 * sin((x + 5 * k + phase) / 11.0) * cos((y - 3 * k) / 9.0) + 20 * sin((x + y) / 23.0);
                p[((size_t)y * w + x) * c + k] = (uint8_t)(v < 0 ? 0 : (v > 255 ? 255 : v + 0.5));
            }
        }
    }
    return p;
}

static uint8_t *noise_image(int w, int h, int c, unsigned seed)
{
    uint8_t *p = (uint8_t *)malloc((size_t)w * (size_t)h * (size_t)c);
    size_t i;
    for (i = 0; i < (size_t)w * h * c; i++) {
        seed = seed * 1103515245u + 12345u;
        p[i] = (uint8_t)(seed >> 16);
    }
    return p;
}

static double psnr(const uint8_t *a, const uint8_t *b, size_t n, int *maxerr)
{
    double s = 0;
    size_t i;
    *maxerr = 0;
    for (i = 0; i < n; i++) {
        const int d = (int)a[i] - (int)b[i];
        s += (double)d * d;
        if (abs(d) > *maxerr) {
            *maxerr = abs(d);
        }
    }
    s /= (double)n;
    return s <= 1e-12 ? 99.0 : 10.0 * log10(255.0 * 255.0 / s);
}

/* ---------------- small baseline decoder (only what T.81 baseline sequential needs) ---------------- */

typedef struct {
    uint8_t bits[16], vals[256];
    int nvals;
    int maxcode[17], valptr[17], mincode[17];
} dhuff_t;

typedef struct {
    const uint8_t *p;
    size_t n, pos;
    uint32_t acc;
    int nbits, marker;
} dbits_t;

typedef struct {
    int w, h, nc;
    int id[3], hs[3], vs[3], tq[3], td[3], ta[3];
    uint16_t q[4][64];       /* zig-zag order */
    dhuff_t dc[4], ac[4];
    int have_q[4], have_dc[4], have_ac[4];
    int sof, sos, eoi;
    size_t scan;             /* offset of the coded data */
    int ac_complete[4], dc_complete[4], prefix_ok[4][2];
    char err[128];
} jinfo_t;

static int zz[64];

static void make_zz(void)
{
    int s, k, n = 0;
    for (s = 0; s < 15; s++) {
        const int lo = s < 8 ? 0 : s - 7, hi = s < 8 ? s : 7;
        for (k = 0; k <= hi - lo; k++) {
            const int row = (s % 2 == 0) ? hi - k : lo + k;
            zz[n++] = row * 8 + (s - row);
        }
    }
}

static int build_dhuff(dhuff_t *t)
{
    int len, code = 0, k = 0;
    double kraft = 0;
    for (len = 1; len <= 16; len++) {
        t->valptr[len] = k;
        t->mincode[len] = code;
        code += t->bits[len - 1];
        k += t->bits[len - 1];
        t->maxcode[len] = t->bits[len - 1] ? code - 1 : -1;
        kraft += t->bits[len - 1] / pow(2.0, len);
        code <<= 1;
    }
    /* a prefix code (Kraft sum <= 1) whose longest codes do not include the all-ones code */
    return kraft < 1.0;
}

static int parse_jpeg(const uint8_t *p, size_t n, jinfo_t *j)
{
    size_t pos = 2;
    memset(j, 0, sizeof *j);
    if (n < 4 || p[0] != 0xFF || p[1] != 0xD8) {
        snprintf(j->err, sizeof j->err, "no SOI");
        return -1;
    }
    while (pos + 4 <= n) {
        const int m = p[pos + 1];
        const size_t len = ((size_t)p[pos + 2] << 8) | p[pos + 3];
        const uint8_t *s = p + pos + 4;
        if (p[pos] != 0xFF || len < 2 || pos + 2 + len > n) {
            snprintf(j->err, sizeof j->err, "bad segment at %zu", pos);
            return -1;
        }
        if (m == 0xDB) {
            size_t o = 0;
            while (o < len - 2) {
                const int t = s[o] & 15;
                if ((s[o] >> 4) != 0 || t > 3) {
                    snprintf(j->err, sizeof j->err, "DQT not 8-bit");
                    return -1;
                }
                for (int k = 0; k < 64; k++) {
                    j->q[t][k] = s[o + 1 + k];
                }
                j->have_q[t] = 1;
                o += 65;
            }
        } else if (m == 0xC0) {
            j->sof++;
            j->h = (s[1] << 8) | s[2];
            j->w = (s[3] << 8) | s[4];
            j->nc = s[5];
            if (s[0] != 8 || j->nc < 1 || j->nc > 3 || len != (size_t)(8 + 3 * j->nc)) {
                snprintf(j->err, sizeof j->err, "SOF0 not as expected");
                return -1;
            }
            for (int c = 0; c < j->nc; c++) {
                j->id[c] = s[6 + 3 * c];
                j->hs[c] = s[7 + 3 * c] >> 4;
                j->vs[c] = s[7 + 3 * c] & 15;
                j->tq[c] = s[8 + 3 * c];
            }
        } else if (m == 0xC4) {
            size_t o = 0;
            while (o < len - 2) {
                const int tc = s[o] >> 4, th = s[o] & 15;
                dhuff_t *t = tc == 0 ? &j->dc[th & 3] : &j->ac[th & 3];
                int k, total = 0, seen[256] = {0}, dup = 0;
                for (k = 0; k < 16; k++) {
                    t->bits[k] = s[o + 1 + k];
                    total += t->bits[k];
                }
                if (total > 256 || o + 17 + total > len - 2) {
                    snprintf(j->err, sizeof j->err, "DHT counts do not fit the segment");
                    return -1;
                }
                for (k = 0; k < total; k++) {
                    t->vals[k] = s[o + 17 + k];
                    dup += seen[t->vals[k]]++;
                }
                t->nvals = total;
                j->prefix_ok[th & 3][tc] = build_dhuff(t);
                if (tc == 0) {
                    int ok = total == 12 && !dup;
                    for (k = 0; k < total; k++) {
                        ok = ok && t->vals[k] <= 11;
                    }
                    j->dc_complete[th & 3] = ok;
                    j->have_dc[th & 3] = 1;
                } else {
                    int ok = total == 162 && !dup, r, z;
                    for (r = 0; r < 16; r++) {
                        for (z = 1; z <= 10; z++) {
                            ok = ok && seen[(r << 4) | z] == 1;
                        }
                    }
                    ok = ok && seen[0x00] == 1 && seen[0xF0] == 1;
                    j->ac_complete[th & 3] = ok;
                    j->have_ac[th & 3] = 1;
                }
                o += 17 + (size_t)total;
            }
        } else if (m == 0xDA) {
            j->sos++;
            if (s[0] != j->nc || len != (size_t)(6 + 2 * j->nc)) {
                snprintf(j->err, sizeof j->err, "SOS does not cover all components");
                return -1;
            }
            for (int c = 0; c < j->nc; c++) {
                j->td[c] = s[2 + 2 * c] >> 4;
                j->ta[c] = s[2 + 2 * c] & 15;
            }
            if (s[1 + 2 * j->nc] != 0 || s[2 + 2 * j->nc] != 63 || s[3 + 2 * j->nc] != 0) {
                snprintf(j->err, sizeof j->err, "SOS not sequential");
                return -1;
            }
            j->scan = pos + 2 + len;
            /* skip the coded data: 0xFF 0x00 is data, 0xFF 0xD9 the end */
            pos = j->scan;
            while (pos + 1 < n && !(p[pos] == 0xFF && p[pos + 1] != 0x00)) {
                pos++;
            }
            if (pos + 1 >= n || p[pos + 1] != 0xD9 || pos + 2 != n) {
                snprintf(j->err, sizeof j->err, "coded data not followed by EOI at the end (marker 0x%02X)",
                         pos + 1 < n ? p[pos + 1] : 0);
                return -1;
            }
            j->eoi = 1;
            return 0;
        } else if (m != 0xE0) {
            snprintf(j->err, sizeof j->err, "unexpected marker 0x%02X", m);
            return -1;
        }
        pos += 2 + len;
    }
    snprintf(j->err, sizeof j->err, "no SOS");
    return -1;
}

static int getbit(dbits_t *b)
{
    if (b->nbits == 0) {
        int v = 0;
        if (!b->marker && b->pos < b->n) {
            v = b->p[b->pos++];
            if (v == 0xFF) {
                const int nx = b->pos < b->n ? b->p[b->pos] : 0;
                if (nx == 0x00) {
                    b->pos++;
                } else {
                    b->marker = 1;
                    v = 0;
                }
            }
        }
        b->acc = (uint32_t)v;
        b->nbits = 8;
    }
    b->nbits--;
    return (int)((b->acc >> b->nbits) & 1u);
}

static int decode_sym(dbits_t *b, const dhuff_t *t)
{
    int len, code = 0;
    for (len = 1; len <= 16; len++) {
        code = (code << 1) | getbit(b);
        if (t->maxcode[len] >= 0 && code <= t->maxcode[len] && code >= t->mincode[len]) {
            return t->vals[t->valptr[len] + code - t->mincode[len]];
        }
    }
    return -1;
}

static int receive_extend(dbits_t *b, int s)
{
    int v = 0, i;
    for (i = 0; i < s; i++) {
        v = (v << 1) | getbit(b);
    }
    return s > 0 && v < (1 << (s - 1)) ? v - (1 << s) + 1 : v;
}

/* decodes into out (row-major, nc bytes per pixel); 0 on success */
static int decode_jpeg(const uint8_t *p, size_t n, uint8_t *out, jinfo_t *j)
{
    dbits_t b;
    int hmax = 1, vmax = 1, c, mx, my, pred[3] = {0, 0, 0}, x, y, u, v;
    int pw[3], ph[3], mcux, mcuy;
    uint8_t *plane[3];
    static double cs[8][8];
    if (parse_jpeg(p, n, j) != 0) {
        return -1;
    }
    for (u = 0; u < 8; u++) {
        for (x = 0; x < 8; x++) {
            cs[u][x] = (u == 0 ? sqrt(0.5) : 1.0) * cos((2 * x + 1) * u * M_PI / 16.0);
        }
    }
    for (c = 0; c < j->nc; c++) {
        hmax = j->hs[c] > hmax ? j->hs[c] : hmax;
        vmax = j->vs[c] > vmax ? j->vs[c] : vmax;
    }
    mcux = (j->w + 8 * hmax - 1) / (8 * hmax);
    mcuy = (j->h + 8 * vmax - 1) / (8 * vmax);
    for (c = 0; c < j->nc; c++) {
        pw[c] = mcux * j->hs[c] * 8;
        ph[c] = mcuy * j->vs[c] * 8;
        plane[c] = (uint8_t *)calloc((size_t)pw[c] * ph[c], 1);
    }
    memset(&b, 0, sizeof b);
    b.p = p + j->scan;
    b.n = n - j->scan;
    for (my = 0; my < mcuy; my++) {
        for (mx = 0; mx < mcux; mx++) {
            for (c = 0; c < j->nc; c++) {
                for (int by = 0; by < j->vs[c]; by++) {
                    for (int bx = 0; bx < j->hs[c]; bx++) {
                        int coef[64] = {0}, k = 1, s;
                        double blk[64];
                        s = decode_sym(&b, &j->dc[j->td[c]]);
                        if (s < 0 || s > 11) {
                            return -2;
                        }
                        pred[c] += receive_extend(&b, s);
                        coef[0] = pred[c] * j->q[j->tq[c]][0];
                        while (k < 64) {
                            const int rs = decode_sym(&b, &j->ac[j->ta[c]]);
                            if (rs < 0) {
                                return -3;
                            }
                            if (rs == 0x00) {
                                break;
                            }
                            k += rs >> 4;
                            if ((rs & 15) == 0) {          /* ZRL */
                                k++;
                                continue;
                            }
                            if (k > 63) {
                                return -4;
                            }
                            coef[zz[k]] = receive_extend(&b, rs & 15) * j->q[j->tq[c]][k];
                            k++;
                        }
                        for (y = 0; y < 8; y++) {          /* inverse DCT by the formula */
                            for (x = 0; x < 8; x++) {
                                double sum = 0;
                                for (v = 0; v < 8; v++) {
                                    for (u = 0; u < 8; u++) {
                                        sum += cs[u][x] * cs[v][y] * coef[8 * v + u];
                                    }
                                }
                                blk[8 * y + x] = sum / 4.0 + 128.0;
                            }
                        }
                        for (y = 0; y < 8; y++) {
                            for (x = 0; x < 8; x++) {
                                const double val = blk[8 * y + x];
                                const int px = (mx * j->hs[c] + bx) * 8 + x, py = (my * j->vs[c] + by) * 8 + y;
                                plane[c][(size_t)py * pw[c] + px] = (uint8_t)(val < 0 ? 0 : (val > 255 ? 255 : val + 0.5));
                            }
                        }
                    }
                }
            }
        }
    }
    for (y = 0; y < j->h; y++) {
        for (x = 0; x < j->w; x++) {
            if (j->nc == 1) {
                out[(size_t)y * j->w + x] = plane[0][(size_t)y * pw[0] + x];
            } else {
                const double Y = plane[0][(size_t)y * pw[0] + x];
                const double Cb = plane[1][(size_t)(y * j->vs[1] / vmax) * pw[1] + x * j->hs[1] / hmax] - 128.0;
                const double Cr = plane[2][(size_t)(y * j->vs[2] / vmax) * pw[2] + x * j->hs[2] / hmax] - 128.0;
                const double rgb[3] = {Y + 1.402 * Cr, Y - 0.344136 * Cb - 0.714136 * Cr, Y + 1.772 * Cb};
                for (c = 0; c < 3; c++) {
                    out[((size_t)y * j->w + x) * 3 + c] = (uint8_t)(rgb[c] < 0 ? 0 : (rgb[c] > 255 ? 255 : rgb[c] + 0.5));
                }
            }
        }
    }
    for (c = 0; c < j->nc; c++) {
        free(plane[c]);
    }
    return !b.marker && b.pos + 2 == b.n ? 0 : -5;      /* every coded byte used, none missing */
}

/* ---------------- djpeg (optional, independent decoder) ---------------- */

static int have_djpeg = 0;

static int djpeg_decode(const char *dir, const char *name, const uint8_t *jpg, size_t n, int w, int h, int nc,
                        uint8_t *out)
{
    char jp[512], pp[512], cmd[1200], magic[3] = {0};
    FILE *f;
    int fw, fh, mx, ok;
    snprintf(jp, sizeof jp, "%s/%s.jpg", dir, name);
    snprintf(pp, sizeof pp, "%s/%s.pnm", dir, name);
    f = fopen(jp, "wb");
    if (f == NULL) {
        return -1;
    }
    fwrite(jpg, 1, n, f);
    fclose(f);
    if (!have_djpeg) {
        return 1;
    }
    snprintf(cmd, sizeof cmd, "djpeg -pnm -nosmooth '%s' > '%s' 2>/dev/null", jp, pp);
    if (system(cmd) != 0 || (f = fopen(pp, "rb")) == NULL) {
        return -1;
    }
    ok = fscanf(f, "%2s %d %d %d", magic, &fw, &fh, &mx) == 4 && fgetc(f) != EOF && fw == w && fh == h &&
         mx == 255 && strcmp(magic, nc == 3 ? "P6" : "P5") == 0 &&
         fread(out, 1, (size_t)w * h * nc, f) == (size_t)w * h * nc;
    fclose(f);
    return ok ? 0 : -1;
}

/* ---------------- tests ---------------- */

static void round_trip(const char *dir, int w, int h, int nc, int q, double min_psnr)
{
    uint8_t *img = smooth_image(w, h, nc, q), *dec = (uint8_t *)malloc((size_t)w * h * nc);
    uint8_t *ref = (uint8_t *)malloc((size_t)w * h * nc);
    const size_t cap = o1_jpeg_bound(w, h, nc);
    uint8_t *jpg = (uint8_t *)malloc(cap);
    const size_t n = o1_jpeg_encode(img, w, h, nc, q, jpg, cap);
    jinfo_t j;
    char name[64];
    int me = 0, me2 = 0, rc;
    double p = 0, p2 = 0;
    CHECK(n > 0 && n <= cap, "%dx%dx%d q%d: encode returned %zu (bound %zu)", w, h, nc, q, n, cap);
    rc = decode_jpeg(jpg, n, dec, &j);
    CHECK(rc == 0, "%dx%dx%d q%d: decoder here failed (%d, %s)", w, h, nc, q, rc, j.err);
    CHECK(j.w == w && j.h == h && j.nc == nc && j.sof == 1 && j.sos == 1 && j.eoi == 1, "%dx%dx%d: frame header", w,
          h, nc);
    CHECK(nc == 1 ? (j.hs[0] == 1 && j.vs[0] == 1) : (j.hs[0] == 2 && j.vs[0] == 2 && j.hs[1] == 1 && j.vs[2] == 1),
          "%dx%dx%d: sampling factors", w, h, nc);
    for (int t = 0; t < (nc == 3 ? 2 : 1); t++) {
        CHECK(j.have_q[t] && j.have_dc[t] && j.have_ac[t], "table %d missing", t);
        CHECK(j.dc_complete[t] && j.ac_complete[t], "Huffman table %d does not hold the baseline symbols once each", t);
        CHECK(j.prefix_ok[t][0] && j.prefix_ok[t][1], "Huffman table %d is not a prefix code without all-ones", t);
    }
    if (rc == 0) {
        p = psnr(img, dec, (size_t)w * h * nc, &me);
        CHECK(p >= min_psnr, "%dx%dx%d q%d: PSNR %.2f dB < %.1f", w, h, nc, q, p, min_psnr);
    }
    snprintf(name, sizeof name, "rt_%dx%dx%d_q%d", w, h, nc, q);
    rc = djpeg_decode(dir, name, jpg, n, w, h, nc, ref);
    if (rc == 0) {
        p2 = psnr(img, ref, (size_t)w * h * nc, &me2);
        CHECK(p2 >= min_psnr, "%dx%dx%d q%d: djpeg PSNR %.2f dB < %.1f", w, h, nc, q, p2, min_psnr);
        printf("  %4dx%-4d %s q%3d: %6zu bytes, PSNR %.2f dB (max error %d), djpeg %.2f dB (max error %d)\n", w, h,
               nc == 3 ? "RGB " : "gray", q, n, p, me, p2, me2);
    } else {
        CHECK(rc == 1, "%dx%dx%d q%d: djpeg could not decode the file", w, h, nc, q);
        printf("  %4dx%-4d %s q%3d: %6zu bytes, PSNR %.2f dB (max error %d)\n", w, h, nc == 3 ? "RGB " : "gray", q, n,
               p, me);
    }
    free(img);
    free(dec);
    free(ref);
    free(jpg);
}

static void worst_case(int w, int h, int nc)
{
    uint8_t *img = noise_image(w, h, nc, 777u + (unsigned)w);
    const size_t cap = o1_jpeg_bound(w, h, nc);
    uint8_t *jpg = (uint8_t *)malloc(cap), *jpg2 = (uint8_t *)malloc(cap), *dec = (uint8_t *)malloc((size_t)w * h * nc);
    const size_t n = o1_jpeg_encode(img, w, h, nc, 100, jpg, cap);
    jinfo_t j;
    int me;
    CHECK(n > 0 && n <= cap, "noise %dx%dx%d: %zu bytes, bound %zu", w, h, nc, n, cap);
    CHECK(o1_jpeg_encode(img, w, h, nc, 100, jpg2, n - 1) == 0, "noise %dx%dx%d: a buffer one byte short accepted", w,
          h, nc);
    CHECK(o1_jpeg_encode(img, w, h, nc, 100, jpg2, n) == n && memcmp(jpg, jpg2, n) == 0,
          "noise %dx%dx%d: exact buffer gives other bytes", w, h, nc);
    CHECK(decode_jpeg(jpg, n, dec, &j) == 0, "noise %dx%dx%d: not decodable (%s)", w, h, nc, j.err);
    printf("  noise %dx%d %s q100: %zu bytes = %.2f x raw, bound %.2f x raw; PSNR %.1f dB\n", w, h,
           nc == 3 ? "RGB" : "gray", n, (double)n / ((double)w * h * nc), (double)cap / ((double)w * h * nc),
           psnr(img, dec, (size_t)w * h * nc, &me));
    free(img);
    free(jpg);
    free(jpg2);
    free(dec);
}

int main(int argc, char **argv)
{
    const char *dir = argc > 1 ? argv[1] : ".";
    uint8_t px[3] = {1, 2, 3}, out[64];
    make_zz();
    have_djpeg = system("command -v djpeg > /dev/null 2>&1") == 0;
    printf("jpeg_check: djpeg %s\n", have_djpeg ? "found: files are also decoded by libjpeg" : "not found: own decoder only");

    printf("round trips:\n");
    round_trip(dir, 320, 240, 3, 75, 36.0);
    round_trip(dir, 320, 240, 3, 90, 38.0);
    round_trip(dir, 320, 240, 1, 75, 38.0);
    round_trip(dir, 640, 480, 3, 50, 34.0);
    round_trip(dir, 33, 17, 3, 90, 35.0);
    round_trip(dir, 37, 21, 1, 95, 40.0);
    round_trip(dir, 1, 1, 3, 100, 40.0);
    round_trip(dir, 7, 9, 1, 100, 45.0);
    round_trip(dir, 16, 16, 3, 1, 15.0);
    round_trip(dir, 160, 120, 1, 10, 25.0);

    printf("worst case (random noise, quality 100):\n");
    worst_case(64, 48, 3);
    worst_case(57, 31, 1);

    printf("argument checks:\n");
    CHECK(o1_jpeg_bound(0, 5, 3) == 0 && o1_jpeg_bound(5, 70000, 1) == 0 && o1_jpeg_bound(5, 5, 2) == 0,
          "bound accepted bad arguments");
    CHECK(o1_jpeg_encode(px, 1, 1, 2, 75, out, sizeof out) == 0, "encode accepted 2 components");
    CHECK(o1_jpeg_encode(NULL, 1, 1, 3, 75, out, sizeof out) == 0, "encode accepted no pixels");
    CHECK(o1_jpeg_encode(px, 1, 1, 3, 75, out, sizeof out) == 0, "encode wrote past a 64-byte buffer");

    if (fails == 0) {
        printf("JPEG CHECK PASSED\n");
        return 0;
    }
    printf("JPEG CHECK FAILED (%d)\n", fails);
    return 1;
}
