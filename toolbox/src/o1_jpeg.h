/*
 * o1_jpeg.h - small baseline JPEG encoder (ITU-T T.81, JFIF) for the O1 video stream block (o1.VideoStreamSend).
 * Gray images are coded as one component; RGB images as YCbCr with 4:2:0 chroma subsampling. Huffman and
 * quantization tables are the example tables of T.81 Annex K, the quantization tables scaled by a quality of 1..100.
 * No library; the same code runs on the board and in host test builds.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_JPEG_H
#define O1_JPEG_H

#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Largest possible encoded size of a width x height image with 1 (gray) or 3 (RGB) components, at any quality.
 * 0 when the arguments are out of range (width or height outside 1..65535, components not 1 or 3). */
size_t o1_jpeg_bound(int width, int height, int components);

/* Encodes pixels (row-major, components bytes per pixel, interleaved R G B for 3) into out. quality 1..100 (out of
 * range values are clipped). Returns the number of bytes written, or 0 when out has fewer than the bytes needed or
 * the arguments are out of range. A buffer of o1_jpeg_bound bytes is always large enough. */
size_t o1_jpeg_encode(const uint8_t *pixels, int width, int height, int components, int quality, uint8_t *out,
                      size_t cap);

#ifdef __cplusplus
}
#endif

#endif
