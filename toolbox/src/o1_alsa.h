/*
 * o1_alsa.h - ALSA audio capture and playback for the O1 Simulink blocks (o1.AudioCapture, o1.AudioPlayback).
 * Frames of signed 16-bit samples, as MATLAB stores them: FrameSize x Channels, column-major (one column per
 * channel). Uses alsa-lib (libasound, LGPL, linked dynamically); on the board: sudo apt install libasound2-dev.
 * Neither call ever waits for the sound device: the device is opened non-blocking and each call only moves what
 * is ready.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_ALSA_H
#define O1_ALSA_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens an ALSA PCM device ("default", "plughw:1,0", "hw:1,0", ...) for capture (capture = 1) or playback (0)
 * with signed 16-bit little-endian samples, rate Hz, channels channels and frames of frame samples per channel.
 * The stream starts at the first o1_alsa_read / o1_alsa_write call, not here. Returns a handle (>= 0) or a negative
 * error code (e.g. -ENOENT for an unknown device, -EINVAL when the device cannot run this rate or channel count;
 * "plughw:" devices convert both). */
int32_t o1_alsa_open(const char *device, int32_t capture, int32_t rate, int32_t channels, int32_t frame);

/* Capture: copies one frame into audio when a full frame is waiting; audio is left as it was otherwise. Returns
 * 1 = frame read; 2 = frame read after older waiting frames were dropped (three or more full frames were waiting:
 * the model fell behind the sound card); 0 = no full frame yet (also on the first call, which starts the stream,
 * and after an overrun); negative = error. *overruns = audio losses since the start: one per ALSA overrun (the
 * device buffer filled up before the model read it; the stream is restarted) and one per call that dropped older
 * frames. */
int32_t o1_alsa_read(int32_t handle, int16_t *audio, int32_t *overruns);

/* Playback: queues one frame. Returns 1 = queued; 2 = queued after an underrun (the device ran out of samples: a
 * gap in the sound; the stream is restarted with two frames of silence before this one); 0 = dropped because the
 * device buffer is full (the model runs ahead of the sound card); negative = error. *underruns = ALSA underruns
 * plus dropped frames since the start. */
int32_t o1_alsa_write(int32_t handle, const int16_t *audio, int32_t *underruns);

/* Stops the stream at once (queued playback samples are discarded) and closes the device. */
void o1_alsa_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
