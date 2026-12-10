/*
 * o1_v4l2.h - V4L2 video capture for the O1 Simulink block o1.VideoCapture: USB (UVC) cameras and the O1's CSI
 * cameras through their V4L2 capture node. Memory-mapped streaming; the newest frame is converted to a MATLAB image
 * (uint8, H x W x 3 RGB or H x W gray, column-major). Uses only the kernel interface (linux/videodev2.h), no library.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_V4L2_H
#define O1_V4L2_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Pixel formats of the camera (format argument of o1_v4l2_open). */
#define O1_V4L2_YUYV 0 /* YUYV 4:2:2 (most USB cameras) */
#define O1_V4L2_UYVY 1 /* UYVY 4:2:2 */
#define O1_V4L2_GREY 2 /* 8-bit gray */
#define O1_V4L2_RGGB 3 /* 8-bit raw Bayer, RGGB order (SRGGB8, e.g. IMX219 on the O1 CSI ports without the ISP) */

/* Opens the device, sets width x height in the given format and starts streaming with 4 memory-mapped buffers.
 * rgb = 1: the image is H x W x 3 (RGB), 0: H x W (gray). The camera must deliver exactly this size and format;
 * when it offers another, the call prints what it offers and fails. Returns a handle (>= 0) or a negative error
 * code (e.g. -ENOENT: no such device, -EINVAL: size or format not offered, -EBUSY: device in use). */
int32_t o1_v4l2_open(const char *device, int32_t width, int32_t height, int32_t format, int32_t rgb);

/* Never waits for the camera. Takes every frame the driver has finished since the last call, converts the newest
 * one and gives the others back to the driver. image (nbytes = W*H*3 or W*H) always receives the newest converted
 * image: zeros before the first frame and when the handle is not valid. Returns 1 = new frame, 0 = no new frame
 * since the last call (frames finished before the first call are given back unused, so the first call returns 0),
 * negative = error (e.g. -ENODEV when the camera was unplugged, -EINVAL when nbytes does not fit the image). */
int32_t o1_v4l2_read(int32_t handle, uint8_t *image, uint32_t nbytes);

/* Stops streaming and closes the device. */
void o1_v4l2_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
