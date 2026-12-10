/*
 * o1_jpeg.c - baseline JPEG encoder for the O1 video stream (see o1_jpeg.h).
 *
 * Per 8 x 8 block: level shift by 128, 2-D DCT-II as two passes of an 8-point DCT (even/odd split, float),
 * quantization rounded to nearest, zig-zag order, Huffman coding of the DC difference and the AC run/size pairs
 * (T.81 F.1.2), a 0x00 byte after every 0xFF in the coded data. No restart markers.
 * RGB to YCbCr as in JFIF: Y = 0.299 R + 0.587 G + 0.114 B, Cb = 128 - 0.168736 R - 0.331264 G + 0.5 B,
 * Cr = 128 + 0.5 R - 0.418688 G - 0.081312 B; each chroma sample is the mean of a 2 x 2 pixel group. When the image
 * size is not a multiple of the MCU (8 pixels gray, 16 RGB), the last row and column are repeated.
 * Quantization tables: the Annex K tables scaled by s = 5000 / quality (quality < 50) or 200 - 2 quality, entry =
 * (table * s + 50) / 100 clipped to 1..255 (quality 50 = the Annex K tables).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "o1_jpeg.h"

#include <string.h>

/* T.81 Annex K: quantization tables K.1 (luminance) and K.2 (chrominance), natural (row-major) order */
static const uint8_t o1_jq_base[2][64] = {
    {16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56,
     14, 17, 22, 29, 51, 87, 80, 62, 18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92,
     49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99},
    {17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99,
     47, 66, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99,
     99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99, 99}};

/* T.81 Annex K: Huffman tables K.3-K.6 as code counts per length 1..16 and symbols */
static const uint8_t o1_jh_dc_bits[2][16] = {{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0},
                                             {0, 3, 1, 1, 1, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0}};
static const uint8_t o1_jh_dc_vals[12] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11};
static const uint8_t o1_jh_ac_bits[2][16] = {{0, 2, 1, 3, 3, 2, 4, 3, 5, 5, 4, 4, 0, 0, 1, 0x7d},
                                             {0, 2, 1, 2, 4, 4, 3, 4, 7, 5, 4, 4, 0, 1, 2, 0x77}};
static const uint8_t o1_jh_ac_vals[2][162] = {
    {0x01, 0x02, 0x03, 0x00, 0x04, 0x11, 0x05, 0x12, 0x21, 0x31, 0x41, 0x06, 0x13, 0x51, 0x61, 0x07, 0x22, 0x71,
     0x14, 0x32, 0x81, 0x91, 0xa1, 0x08, 0x23, 0x42, 0xb1, 0xc1, 0x15, 0x52, 0xd1, 0xf0, 0x24, 0x33, 0x62, 0x72,
     0x82, 0x09, 0x0a, 0x16, 0x17, 0x18, 0x19, 0x1a, 0x25, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x34, 0x35, 0x36, 0x37,
     0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58, 0x59,
     0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a, 0x83,
     0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a, 0xa2, 0xa3,
     0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba, 0xc2, 0xc3,
     0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda, 0xe1, 0xe2,
     0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf1, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa},
    {0x00, 0x01, 0x02, 0x03, 0x11, 0x04, 0x05, 0x21, 0x31, 0x06, 0x12, 0x41, 0x51, 0x07, 0x61, 0x71, 0x13, 0x22,
     0x32, 0x81, 0x08, 0x14, 0x42, 0x91, 0xa1, 0xb1, 0xc1, 0x09, 0x23, 0x33, 0x52, 0xf0, 0x15, 0x62, 0x72, 0xd1,
     0x0a, 0x16, 0x24, 0x34, 0xe1, 0x25, 0xf1, 0x17, 0x18, 0x19, 0x1a, 0x26, 0x27, 0x28, 0x29, 0x2a, 0x35, 0x36,
     0x37, 0x38, 0x39, 0x3a, 0x43, 0x44, 0x45, 0x46, 0x47, 0x48, 0x49, 0x4a, 0x53, 0x54, 0x55, 0x56, 0x57, 0x58,
     0x59, 0x5a, 0x63, 0x64, 0x65, 0x66, 0x67, 0x68, 0x69, 0x6a, 0x73, 0x74, 0x75, 0x76, 0x77, 0x78, 0x79, 0x7a,
     0x82, 0x83, 0x84, 0x85, 0x86, 0x87, 0x88, 0x89, 0x8a, 0x92, 0x93, 0x94, 0x95, 0x96, 0x97, 0x98, 0x99, 0x9a,
     0xa2, 0xa3, 0xa4, 0xa5, 0xa6, 0xa7, 0xa8, 0xa9, 0xaa, 0xb2, 0xb3, 0xb4, 0xb5, 0xb6, 0xb7, 0xb8, 0xb9, 0xba,
     0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7, 0xc8, 0xc9, 0xca, 0xd2, 0xd3, 0xd4, 0xd5, 0xd6, 0xd7, 0xd8, 0xd9, 0xda,
     0xe2, 0xe3, 0xe4, 0xe5, 0xe6, 0xe7, 0xe8, 0xe9, 0xea, 0xf2, 0xf3, 0xf4, 0xf5, 0xf6, 0xf7, 0xf8, 0xf9, 0xfa}};

/* DCT basis: C(u) / 2 * cos((2x + 1) u pi / 16) for x = 0..3, C(0) = 1/sqrt(2), C(u > 0) = 1 */
static const float o1_jcos[8][4] = {
    {0.353553391f, 0.353553391f, 0.353553391f, 0.353553391f},
    {0.490392640f, 0.415734806f, 0.277785117f, 0.097545161f},
    {0.461939766f, 0.191341716f, -0.191341716f, -0.461939766f},
    {0.415734806f, -0.097545161f, -0.490392640f, -0.277785117f},
    {0.353553391f, -0.353553391f, -0.353553391f, 0.353553391f},
    {0.277785117f, -0.490392640f, 0.097545161f, 0.415734806f},
    {0.191341716f, -0.461939766f, 0.461939766f, -0.191341716f},
    {0.097545161f, -0.277785117f, 0.415734806f, -0.490392640f}};

typedef struct {
    uint16_t code[256];
    uint8_t size[256];
} o1_jhuff_t;

typedef struct {
    uint8_t *out;
    size_t cap, pos;
    uint32_t acc;          /* bits not yet written; the lowest nbits count */
    int nbits;
    o1_jhuff_t dc[2], ac[2];
    float recip[2][64];    /* 1 / quantizer, natural order */
    uint8_t qz[2][64];     /* quantizer in zig-zag order, as written in DQT */
    uint8_t zz[64];        /* natural index of the k-th coefficient in zig-zag order */
    int pred[3];           /* DC predictors */
} o1_jenc_t;

/* Per block: DC code (<= 16 bits) + 11 value bits, 63 AC codes (<= 16) + 10 value bits, EOB (<= 16), all doubled
 * for byte stuffing. Headers take about 620 bytes. */
#define O1_JPEG_BLOCK_MAX 422u
#define O1_JPEG_HEADER_MAX 1024u

size_t o1_jpeg_bound(int width, int height, int components)
{
    size_t blocks;
    if (width < 1 || height < 1 || width > 65535 || height > 65535 || (components != 1 && components != 3)) {
        return 0;
    }
    if (components == 1) {
        blocks = (size_t)((width + 7) / 8) * (size_t)((height + 7) / 8);
    } else {
        blocks = (size_t)((width + 15) / 16) * (size_t)((height + 15) / 16) * 6u;
    }
    return O1_JPEG_HEADER_MAX + blocks * O1_JPEG_BLOCK_MAX;
}

static void o1_jbyte(o1_jenc_t *e, unsigned b)
{
    if (e->pos < e->cap) {
        e->out[e->pos] = (uint8_t)b;
    }
    e->pos++;   /* counts on past the end, so the caller sees that the buffer was too small */
}

static void o1_jword(o1_jenc_t *e, unsigned v)
{
    o1_jbyte(e, (v >> 8) & 0xFFu);
    o1_jbyte(e, v & 0xFFu);
}

/* Appends the low len bits of v (len 0..16), most significant first. */
static void o1_jbits(o1_jenc_t *e, unsigned v, int len)
{
    e->acc = (e->acc << len) | (v & ((1u << len) - 1u));
    e->nbits += len;
    while (e->nbits >= 8) {
        const unsigned b = (e->acc >> (e->nbits - 8)) & 0xFFu;
        o1_jbyte(e, b);
        if (b == 0xFFu) {
            o1_jbyte(e, 0);
        }
        e->nbits -= 8;
    }
}

static void o1_jhuff_build(o1_jhuff_t *h, const uint8_t *bits, const uint8_t *vals)
{
    unsigned code = 0;
    int len, i, k = 0;
    memset(h, 0, sizeof *h);
    for (len = 1; len <= 16; len++) {
        for (i = 0; i < bits[len - 1]; i++, k++) {
            h->code[vals[k]] = (uint16_t)code++;
            h->size[vals[k]] = (uint8_t)len;
        }
        code <<= 1;
    }
}

static void o1_jinit(o1_jenc_t *e, int quality)
{
    int t, k, s, n = 0;
    uint8_t q8[64];
    const int scale = quality < 50 ? 5000 / quality : 200 - 2 * quality;
    /* zig-zag: anti-diagonals d = row + col, upwards (row falling) when d is even, downwards when odd */
    for (s = 0; s < 15; s++) {
        const int lo = s < 8 ? 0 : s - 7, hi = s < 8 ? s : 7;
        for (k = 0; k <= hi - lo; k++) {
            const int row = (s % 2 == 0) ? hi - k : lo + k;
            e->zz[n++] = (uint8_t)(row * 8 + (s - row));
        }
    }
    for (t = 0; t < 2; t++) {
        for (k = 0; k < 64; k++) {
            int q = ((int)o1_jq_base[t][k] * scale + 50) / 100;
            q = q < 1 ? 1 : (q > 255 ? 255 : q);
            e->recip[t][k] = 1.0f / (float)q;
            e->qz[t][k] = (uint8_t)q;           /* natural order for now */
        }
        for (k = 0; k < 64; k++) {
            q8[k] = e->qz[t][e->zz[k]];
        }
        memcpy(e->qz[t], q8, sizeof q8);
        o1_jhuff_build(&e->dc[t], o1_jh_dc_bits[t], o1_jh_dc_vals);
        o1_jhuff_build(&e->ac[t], o1_jh_ac_bits[t], o1_jh_ac_vals[t]);
    }
    e->pred[0] = e->pred[1] = e->pred[2] = 0;
}

/* 8-point DCT-II of v[0], v[stride], ..., v[7 stride] in place */
static void o1_jdct8(float *v, int stride)
{
    float sum[4], dif[4], r[8];
    int x, u;
    for (x = 0; x < 4; x++) {
        sum[x] = v[x * stride] + v[(7 - x) * stride];
        dif[x] = v[x * stride] - v[(7 - x) * stride];
    }
    for (u = 0; u < 8; u++) {
        const float *c = o1_jcos[u], *a = (u & 1) ? dif : sum;
        r[u] = c[0] * a[0] + c[1] * a[1] + c[2] * a[2] + c[3] * a[3];
    }
    for (u = 0; u < 8; u++) {
        v[u * stride] = r[u];
    }
}

static int o1_jcat(int v)
{
    unsigned a = (unsigned)(v < 0 ? -v : v);
    int n = 0;
    while (a != 0) {
        n++;
        a >>= 1;
    }
    return n;
}

/* Codes one block of level-shifted samples (natural order) of component comp with table set t. */
static void o1_jblock(o1_jenc_t *e, float *blk, int comp, int t)
{
    int q[64], k, run, s, diff;
    for (k = 0; k < 8; k++) {
        o1_jdct8(blk + 8 * k, 1);   /* rows */
    }
    for (k = 0; k < 8; k++) {
        o1_jdct8(blk + k, 8);       /* columns */
    }
    for (k = 0; k < 64; k++) {
        const int n = e->zz[k];
        const float f = blk[n] * e->recip[t][n];
        const int lim = k == 0 ? 1024 : 1023;
        int v = (int)(f < 0.0f ? f - 0.5f : f + 0.5f);
        q[k] = v < -lim ? -lim : (v > lim ? lim : v);
    }
    diff = q[0] - e->pred[comp];
    e->pred[comp] = q[0];
    s = o1_jcat(diff);
    o1_jbits(e, e->dc[t].code[s], e->dc[t].size[s]);
    o1_jbits(e, (unsigned)(diff < 0 ? diff - 1 : diff), s);
    run = 0;
    for (k = 1; k < 64; k++) {
        if (q[k] == 0) {
            run++;
            continue;
        }
        while (run > 15) {
            o1_jbits(e, e->ac[t].code[0xF0], e->ac[t].size[0xF0]);
            run -= 16;
        }
        s = o1_jcat(q[k]);
        o1_jbits(e, e->ac[t].code[(run << 4) | s], e->ac[t].size[(run << 4) | s]);
        o1_jbits(e, (unsigned)(q[k] < 0 ? q[k] - 1 : q[k]), s);
        run = 0;
    }
    if (run > 0) {
        o1_jbits(e, e->ac[t].code[0x00], e->ac[t].size[0x00]);
    }
}

static void o1_jheaders(o1_jenc_t *e, int width, int height, int nc)
{
    static const char jfif[5] = {'J', 'F', 'I', 'F', 0};
    const int ntab = nc == 3 ? 2 : 1;
    int t, k, c;
    o1_jword(e, 0xFFD8);                          /* SOI */
    o1_jword(e, 0xFFE0);                          /* APP0 JFIF 1.01, no units, aspect 1:1, no thumbnail */
    o1_jword(e, 16);
    for (k = 0; k < 5; k++) {
        o1_jbyte(e, (unsigned)jfif[k]);
    }
    o1_jbyte(e, 1);
    o1_jbyte(e, 1);
    o1_jbyte(e, 0);
    o1_jword(e, 1);
    o1_jword(e, 1);
    o1_jbyte(e, 0);
    o1_jbyte(e, 0);
    o1_jword(e, 0xFFDB);                          /* DQT */
    o1_jword(e, (unsigned)(2 + 65 * ntab));
    for (t = 0; t < ntab; t++) {
        o1_jbyte(e, (unsigned)t);
        for (k = 0; k < 64; k++) {
            o1_jbyte(e, e->qz[t][k]);
        }
    }
    o1_jword(e, 0xFFC0);                          /* SOF0: baseline, 8-bit */
    o1_jword(e, (unsigned)(8 + 3 * nc));
    o1_jbyte(e, 8);
    o1_jword(e, (unsigned)height);
    o1_jword(e, (unsigned)width);
    o1_jbyte(e, (unsigned)nc);
    for (c = 0; c < nc; c++) {
        o1_jbyte(e, (unsigned)(c + 1));
        o1_jbyte(e, (c == 0 && nc == 3) ? 0x22 : 0x11);
        o1_jbyte(e, c == 0 ? 0 : 1);
    }
    o1_jword(e, 0xFFC4);                          /* DHT */
    o1_jword(e, (unsigned)(2 + ntab * (17 + 12 + 17 + 162)));
    for (t = 0; t < ntab; t++) {
        o1_jbyte(e, (unsigned)t);                 /* DC table t */
        for (k = 0; k < 16; k++) {
            o1_jbyte(e, o1_jh_dc_bits[t][k]);
        }
        for (k = 0; k < 12; k++) {
            o1_jbyte(e, o1_jh_dc_vals[k]);
        }
        o1_jbyte(e, (unsigned)(0x10 | t));        /* AC table t */
        for (k = 0; k < 16; k++) {
            o1_jbyte(e, o1_jh_ac_bits[t][k]);
        }
        for (k = 0; k < 162; k++) {
            o1_jbyte(e, o1_jh_ac_vals[t][k]);
        }
    }
    o1_jword(e, 0xFFDA);                          /* SOS: all components, full spectrum */
    o1_jword(e, (unsigned)(6 + 2 * nc));
    o1_jbyte(e, (unsigned)nc);
    for (c = 0; c < nc; c++) {
        o1_jbyte(e, (unsigned)(c + 1));
        o1_jbyte(e, c == 0 ? 0x00 : 0x11);
    }
    o1_jbyte(e, 0);
    o1_jbyte(e, 63);
    o1_jbyte(e, 0);
}

size_t o1_jpeg_encode(const uint8_t *pixels, int width, int height, int components, int quality, uint8_t *out,
                      size_t cap)
{
    o1_jenc_t e;
    float blk[64];
    int mx, my, x, y;
    if (o1_jpeg_bound(width, height, components) == 0 || pixels == NULL || out == NULL) {
        return 0;
    }
    memset(&e, 0, sizeof e);
    e.out = out;
    e.cap = cap;
    o1_jinit(&e, quality < 1 ? 1 : (quality > 100 ? 100 : quality));
    o1_jheaders(&e, width, height, components);

    if (components == 1) {
        for (my = 0; my < height; my += 8) {
            for (mx = 0; mx < width; mx += 8) {
                for (y = 0; y < 8; y++) {
                    const int sy = my + y < height ? my + y : height - 1;
                    const uint8_t *row = pixels + (size_t)sy * (size_t)width;
                    for (x = 0; x < 8; x++) {
                        const int sx = mx + x < width ? mx + x : width - 1;
                        blk[8 * y + x] = (float)row[sx] - 128.0f;
                    }
                }
                o1_jblock(&e, blk, 0, 0);
            }
            if (e.pos > cap) {
                return 0;
            }
        }
    } else {
        float lum[256], cb[256], cr[256];
        int b;
        for (my = 0; my < height; my += 16) {
            for (mx = 0; mx < width; mx += 16) {
                for (y = 0; y < 16; y++) {
                    const int sy = my + y < height ? my + y : height - 1;
                    const uint8_t *row = pixels + (size_t)sy * (size_t)width * 3u;
                    for (x = 0; x < 16; x++) {
                        const int sx = mx + x < width ? mx + x : width - 1;
                        const float r = row[3 * sx], g = row[3 * sx + 1], bl = row[3 * sx + 2];
                        lum[16 * y + x] = 0.299f * r + 0.587f * g + 0.114f * bl - 128.0f;
                        cb[16 * y + x] = -0.168736f * r - 0.331264f * g + 0.5f * bl;
                        cr[16 * y + x] = 0.5f * r - 0.418688f * g - 0.081312f * bl;
                    }
                }
                for (b = 0; b < 4; b++) {                 /* Y blocks: top left, top right, bottom left, bottom right */
                    const int oy = 8 * (b / 2), ox = 8 * (b % 2);
                    for (y = 0; y < 8; y++) {
                        for (x = 0; x < 8; x++) {
                            blk[8 * y + x] = lum[16 * (oy + y) + ox + x];
                        }
                    }
                    o1_jblock(&e, blk, 0, 0);
                }
                for (b = 0; b < 2; b++) {                 /* Cb, Cr: mean of each 2 x 2 group */
                    const float *p = b == 0 ? cb : cr;
                    for (y = 0; y < 8; y++) {
                        for (x = 0; x < 8; x++) {
                            const int i = 32 * y + 2 * x;
                            blk[8 * y + x] = 0.25f * (p[i] + p[i + 1] + p[i + 16] + p[i + 17]);
                        }
                    }
                    o1_jblock(&e, blk, b + 1, 1);
                }
            }
            if (e.pos > cap) {
                return 0;
            }
        }
    }
    if (e.nbits > 0) {
        o1_jbits(&e, 0x7Fu, 8 - e.nbits);           /* fill the last byte with 1 bits */
    }
    o1_jword(&e, 0xFFD9);                           /* EOI */
    return e.pos <= cap ? e.pos : 0;
}
