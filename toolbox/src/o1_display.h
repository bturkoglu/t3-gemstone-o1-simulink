/*
 * o1_display.h - shows images on a display connected to the O1 (HDMI, or a DSI panel) for the Simulink block
 * o1.VideoDisplay. Uses the kernel's DRM/KMS interface directly: two dumb buffers and page flips, headers
 * drm/drm.h and drm/drm_mode.h of the kernel headers (linux-libc-dev), no library and no display server. The program
 * must be the display's only user (DRM master): this is the case on the console of an image without a desktop
 * session. While a desktop (X11) runs, it holds the display and opening fails with -EACCES.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_DISPLAY_H
#define O1_DISPLAY_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

#define O1_DISPLAY_FIT 0  /* largest size that keeps the aspect ratio, centered, nearest neighbor */
#define O1_DISPLAY_NONE 1 /* one image pixel per screen pixel, centered; cropped when larger than the screen */

/* device: "/dev/dri/cardN", or "auto" (or "") for the first card with a matching connected display. connector:
 * "auto" (or "") for the first connected one, or a name such as "HDMI-A-1". mode_w x mode_h: screen mode; 0 x 0 = the
 * display's preferred mode. width x height and rgb (1: H x W x 3, 0: H x W): the images to show. Sets the mode with
 * a black screen. Returns a handle (>= 0) or a negative error code: -ENOENT no DRM device or no such connector,
 * -ENODEV no display connected, -EINVAL mode not offered (the offered modes are printed), -EACCES the display is
 * held by another program (or no permission: group video), -EOPNOTSUPP the card has no mode setting. */
int32_t o1_display_open(const char *device, const char *connector, int32_t mode_w, int32_t mode_h, int32_t width,
                        int32_t height, int32_t rgb, int32_t scaling);

/* Never waits for the display. While the previous image still waits for its vertical blank, returns 0 and drops
 * this one. Otherwise draws image (MATLAB layout, nbytes = W*H*3 or W*H) into the hidden buffer and queues a page
 * flip to it: returns 1. Negative = error code. */
int32_t o1_display_show(int32_t handle, const uint8_t *image, uint32_t nbytes);

/* Frees the buffers and closes the device; the kernel then gives the screen back to the console. */
void o1_display_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
