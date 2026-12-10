/*
 * o1_vstream.h - video stream from the O1 to a computer over UDP, for the Simulink block o1.VideoStreamSend.
 * Each frame (a MATLAB image: uint8, H x W x 3 RGB or H x W gray, column-major) is optionally downscaled, sent raw
 * or JPEG-coded (o1_jpeg.c), and split into datagrams of at most max_datagram bytes. Every datagram starts with a
 * 32-byte header, all fields little endian:
 *   bytes  0-3   "O1VS"
 *   byte   4     protocol version, 1
 *   byte   5     payload format: 0 raw gray, 1 raw RGB, 2 JPEG gray, 3 JPEG RGB
 *   bytes  6-7   header size, 32
 *   bytes  8-11  session: a number chosen at random when the sender opens (a new value means a restarted sender)
 *   bytes 12-15  frame id: 0, 1, 2, ... for each frame taken (wraps at 2^32)
 *   bytes 16-19  frame size: payload bytes of the whole frame
 *   bytes 20-23  offset of this datagram's payload in the frame
 *   bytes 24-25  width, bytes 26-27 height (of the image sent, after downscaling)
 *   bytes 28-29  index of this datagram in the frame (0, 1, ...), bytes 30-31 number of datagrams in the frame
 * Raw payloads are row-major and interleaved (R G B R G B ... for RGB), the order of a JPEG scan.
 * Plain POSIX sockets, so the same code runs on the board and in host test builds (macOS, Linux).
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_VSTREAM_H
#define O1_VSTREAM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define O1_VSTREAM_HEADER 32

/* Opens a non-blocking UDP socket (bound to local_port, 0 = any) for frames of width x height (rgb 1: H x W x 3,
 * 0: H x W) sent to remote_ip:remote_port. downscale 1..8: the image sent is floor(W/downscale) x
 * floor(H/downscale), each pixel the rounded mean of a downscale x downscale block. quality 0: raw; 1..100: JPEG.
 * max_datagram: largest datagram in bytes, header included (96..65507). Returns a handle (>= 0) or a negative error
 * code. */
int32_t o1_vstream_open(const char *remote_ip, int32_t remote_port, int32_t local_port, int32_t width,
                        int32_t height, int32_t rgb, int32_t downscale, int32_t quality, int32_t max_datagram);

/* Never blocks. First sends the datagrams of the previous frame that did not fit into the socket in earlier calls.
 * Then, if none are left, takes image (nbytes = W*H*3 or W*H), codes it and sends as many of its datagrams as the
 * socket takes now; the rest go out in the next calls. A frame still unfinished 1 s after it was taken is given up.
 * Returns 1 = image taken, 0 = image skipped because the previous frame is still being sent, negative = error code
 * (the frame is given up). *frame_bytes = payload bytes of the frame taken in this call, else 0. */
int32_t o1_vstream_send(int32_t handle, const uint8_t *image, uint32_t nbytes, int32_t *frame_bytes);

void o1_vstream_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
