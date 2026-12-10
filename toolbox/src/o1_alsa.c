/*
 * o1_alsa.c - ALSA audio capture and playback for the O1 Simulink blocks (see o1_alsa.h).
 *
 * Uses alsa-lib (libasound, LGPL-2.1, linked dynamically; header alsa/asoundlib.h from libasound2-dev). The PCM is
 * opened with SND_PCM_NONBLOCK and read and written with snd_pcm_readi / snd_pcm_writei only after
 * snd_pcm_avail says enough room or data is there, so no call waits for the sound card. The model clock and the
 * sound card clock are never exactly equal; the rules below keep the delay bounded and count every gap.
 *
 * Capture: device buffer of 8 frames (one period per frame where the device allows it). The stream starts at the
 * first read, so the time between start-up and the first step (e.g. while external mode waits for Simulink) does
 * not overrun the buffer. Each read takes one frame. When three or more full frames are waiting (the model fell
 * behind), the oldest are read and thrown away until two remain, then one is read: at most about two frames of
 * delay. An ALSA overrun (buffer full before the model read it) restarts the stream.
 *
 * Playback: device buffer of 4 frames. The first write queues two frames of silence before the frame, and the
 * stream starts once three frames are queued: two frames of cushion against jitter of the model step. A frame
 * that finds the buffer full is dropped; an ALSA underrun (buffer ran empty) restarts the stream with the same
 * two frames of silence.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include "o1_alsa.h"

#include <errno.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#if defined(__linux__)

#include <alsa/asoundlib.h>

#define O1_ALSA_MAX 8
#define O1_ALSA_CAPTURE_FRAMES 8  /* capture device buffer, in frames */
#define O1_ALSA_PLAYBACK_FRAMES 4 /* playback device buffer, in frames */
#define O1_ALSA_CUSHION 2         /* frames of silence queued before playback starts */

typedef struct {
    snd_pcm_t *pcm;           /* NULL: slot free */
    int capture;
    int channels;
    snd_pcm_uframes_t frame;  /* samples per channel in one frame */
    int16_t *buf;             /* one interleaved frame */
    int16_t *silence;         /* playback: one frame of zeros */
    int started;              /* capture: stream started; playback: cushion queued since the last (re)start */
    int32_t xruns;            /* capture: overruns; playback: underruns plus dropped frames */
} o1_alsa_t;

static o1_alsa_t o1_alsas[O1_ALSA_MAX];

static o1_alsa_t *o1_alsa_get(int32_t h)
{
    return (h >= 0 && h < O1_ALSA_MAX && o1_alsas[h].pcm != NULL) ? &o1_alsas[h] : NULL;
}

static int o1_alsa_setup(o1_alsa_t *a, const char *device, unsigned int rate)
{
    snd_pcm_hw_params_t *hw = NULL;
    snd_pcm_sw_params_t *sw = NULL;
    snd_pcm_uframes_t period = a->frame;
    snd_pcm_uframes_t buffer = a->frame * (a->capture ? O1_ALSA_CAPTURE_FRAMES : O1_ALSA_PLAYBACK_FRAMES);
    snd_pcm_uframes_t need = a->frame * (a->capture ? 3 : O1_ALSA_CUSHION + 2);
    unsigned int got = rate;
    int dir = 0, rc;
    const char *what = a->capture ? "capture" : "playback";

    if ((rc = snd_pcm_hw_params_malloc(&hw)) < 0 || (rc = snd_pcm_sw_params_malloc(&sw)) < 0 ||
        (rc = snd_pcm_hw_params_any(a->pcm, hw)) < 0) {
        goto out;
    }
    if ((rc = snd_pcm_hw_params_set_access(a->pcm, hw, SND_PCM_ACCESS_RW_INTERLEAVED)) < 0 ||
        (rc = snd_pcm_hw_params_set_format(a->pcm, hw, SND_PCM_FORMAT_S16_LE)) < 0) {
        fprintf(stderr, "o1_alsa: \"%s\" (%s) has no interleaved 16-bit access; try \"plughw:\"\n", device, what);
        goto out;
    }
    if ((rc = snd_pcm_hw_params_set_channels(a->pcm, hw, (unsigned int)a->channels)) < 0) {
        fprintf(stderr, "o1_alsa: \"%s\" (%s) cannot run %d channel(s); try \"plughw:\"\n", device, what,
                a->channels);
        goto out;
    }
    if ((rc = snd_pcm_hw_params_set_rate_near(a->pcm, hw, &got, &dir)) < 0) {
        goto out;
    }
    if (got != rate) {
        fprintf(stderr, "o1_alsa: \"%s\" (%s) runs at %u Hz, not %u Hz; try \"plughw:\"\n", device, what, got, rate);
        rc = -EINVAL;
        goto out;
    }
    dir = 0;
    snd_pcm_hw_params_set_period_size_near(a->pcm, hw, &period, &dir); /* a wish: avail is counted in frames */
    snd_pcm_hw_params_set_buffer_size_near(a->pcm, hw, &buffer);
    if ((rc = snd_pcm_hw_params(a->pcm, hw)) < 0 || (rc = snd_pcm_get_params(a->pcm, &buffer, &period)) < 0) {
        goto out;
    }
    if (buffer < need) {
        fprintf(stderr, "o1_alsa: \"%s\" (%s) buffer holds %lu samples per channel, fewer than %lu; use a smaller "
                "frame size\n", device, what, (unsigned long)buffer, (unsigned long)need);
        rc = -EINVAL;
        goto out;
    }
    if ((rc = snd_pcm_sw_params_current(a->pcm, sw)) < 0 ||
        (rc = snd_pcm_sw_params_set_avail_min(a->pcm, sw, a->frame)) < 0) {
        goto out;
    }
    if (!a->capture &&
        (rc = snd_pcm_sw_params_set_start_threshold(a->pcm, sw, a->frame * (O1_ALSA_CUSHION + 1))) < 0) {
        goto out;
    }
    rc = snd_pcm_sw_params(a->pcm, sw);
out:
    if (hw != NULL) {
        snd_pcm_hw_params_free(hw);
    }
    if (sw != NULL) {
        snd_pcm_sw_params_free(sw);
    }
    return rc;
}

static void o1_alsa_release(o1_alsa_t *a)
{
    if (a->pcm != NULL) {
        snd_pcm_drop(a->pcm);
        snd_pcm_close(a->pcm);
    }
    free(a->buf);
    free(a->silence);
    memset(a, 0, sizeof *a);
}

int32_t o1_alsa_open(const char *device, int32_t capture, int32_t rate, int32_t channels, int32_t frame)
{
    o1_alsa_t *a;
    int h, rc;

    if (device == NULL || device[0] == 0 || rate < 1 || channels < 1 || channels > 32 || frame < 1) {
        return -EINVAL;
    }
    for (h = 0; h < O1_ALSA_MAX && o1_alsas[h].pcm != NULL; h++) {
    }
    if (h == O1_ALSA_MAX) {
        return -ENOSPC;
    }
    a = &o1_alsas[h];
    memset(a, 0, sizeof *a);
    rc = snd_pcm_open(&a->pcm, device, capture ? SND_PCM_STREAM_CAPTURE : SND_PCM_STREAM_PLAYBACK, SND_PCM_NONBLOCK);
    if (rc < 0) {
        fprintf(stderr, "o1_alsa: cannot open \"%s\" for %s (%s); arecord -l / aplay -l list the devices\n", device,
                capture ? "capture" : "playback", snd_strerror(rc));
        a->pcm = NULL;
        return rc;
    }
    a->capture = capture != 0;
    a->channels = channels;
    a->frame = (snd_pcm_uframes_t)frame;
    a->buf = (int16_t *)calloc((size_t)frame * (size_t)channels, sizeof(int16_t));
    a->silence = a->capture ? NULL : (int16_t *)calloc((size_t)frame * (size_t)channels, sizeof(int16_t));
    if (a->buf == NULL || (!a->capture && a->silence == NULL)) {
        o1_alsa_release(a);
        return -ENOMEM;
    }
    rc = o1_alsa_setup(a, device, (unsigned int)rate);
    if (rc < 0) {
        fprintf(stderr, "o1_alsa: cannot set up \"%s\" (%s)\n", device, snd_strerror(rc));
        o1_alsa_release(a);
        return rc;
    }
    return h;
}

/* capture overrun or suspend: count it, restart the stream */
static void o1_alsa_restart_capture(o1_alsa_t *a)
{
    a->xruns++;
    if (snd_pcm_prepare(a->pcm) >= 0) {
        snd_pcm_start(a->pcm);
    }
}

int32_t o1_alsa_read(int32_t handle, int16_t *audio, int32_t *overruns)
{
    o1_alsa_t *a = o1_alsa_get(handle);
    snd_pcm_sframes_t avail, r;
    int32_t status = 1;
    snd_pcm_uframes_t i;
    int c;

    if (a == NULL || !a->capture) {
        if (overruns != NULL) {
            *overruns = 0;
        }
        return handle < 0 ? handle : -EBADF;
    }
    if (!a->started) {
        int rc = snd_pcm_start(a->pcm);
        a->started = rc >= 0; /* tried again next call when it failed */
        status = rc < 0 ? rc : 0;
        goto done;
    }
    avail = snd_pcm_avail(a->pcm);
    if (avail == -EPIPE || avail == -ESTRPIPE) {
        o1_alsa_restart_capture(a);
        status = 0;
        goto done;
    }
    if (avail < 0) {
        status = (int32_t)avail;
        goto done;
    }
    if ((snd_pcm_uframes_t)avail < a->frame) {
        status = 0;
        goto done;
    }
    /* three or more full frames waiting: drop the oldest until two remain */
    while ((snd_pcm_uframes_t)avail >= 3 * a->frame) {
        r = snd_pcm_readi(a->pcm, a->buf, a->frame);
        if (r <= 0) {
            break;
        }
        avail -= r;
        status = 2;
    }
    if (status == 2) {
        a->xruns++;
    }
    r = snd_pcm_readi(a->pcm, a->buf, a->frame);
    if (r == -EPIPE || r == -ESTRPIPE) {
        o1_alsa_restart_capture(a);
        status = 0;
        goto done;
    }
    if (r == -EAGAIN) {
        status = 0;
        goto done;
    }
    if (r < 0) {
        status = (int32_t)r;
        goto done;
    }
    if ((snd_pcm_uframes_t)r < a->frame) { /* not expected after avail >= frame; the part read is lost */
        a->xruns++;
        status = 0;
        goto done;
    }
    for (c = 0; c < a->channels; c++) {
        for (i = 0; i < a->frame; i++) {
            audio[i + a->frame * (snd_pcm_uframes_t)c] = a->buf[i * (snd_pcm_uframes_t)a->channels + (snd_pcm_uframes_t)c];
        }
    }
done:
    if (overruns != NULL) {
        *overruns = a->xruns;
    }
    return status;
}

/* playback (re)start: two frames of silence; the stream starts when the next frame is queued */
static int o1_alsa_cushion(o1_alsa_t *a)
{
    int k;
    for (k = 0; k < O1_ALSA_CUSHION; k++) {
        snd_pcm_sframes_t r = snd_pcm_writei(a->pcm, a->silence, a->frame);
        if (r < 0) {
            return (int)r;
        }
    }
    a->started = 1;
    return 0;
}

int32_t o1_alsa_write(int32_t handle, const int16_t *audio, int32_t *underruns)
{
    o1_alsa_t *a = o1_alsa_get(handle);
    snd_pcm_sframes_t avail, r;
    int32_t status = 1;
    snd_pcm_uframes_t i;
    int c, rc, tries;

    if (a == NULL || a->capture) {
        if (underruns != NULL) {
            *underruns = 0;
        }
        return handle < 0 ? handle : -EBADF;
    }
    for (c = 0; c < a->channels; c++) {
        for (i = 0; i < a->frame; i++) {
            a->buf[i * (snd_pcm_uframes_t)a->channels + (snd_pcm_uframes_t)c] = audio[i + a->frame * (snd_pcm_uframes_t)c];
        }
    }
    avail = snd_pcm_avail(a->pcm);
    if (avail == -EPIPE || avail == -ESTRPIPE) {
        a->xruns++;
        status = 2;
        a->started = 0;
        if ((rc = snd_pcm_prepare(a->pcm)) < 0) {
            status = rc;
            goto done;
        }
    } else if (avail < 0) {
        status = (int32_t)avail;
        goto done;
    } else if (a->started && (snd_pcm_uframes_t)avail < a->frame) {
        a->xruns++; /* buffer full: drop this frame */
        status = 0;
        goto done;
    }
    for (tries = 0; tries < 2; tries++) {
        if (!a->started && (rc = o1_alsa_cushion(a)) < 0) {
            status = rc;
            goto done;
        }
        r = snd_pcm_writei(a->pcm, a->buf, a->frame);
        if (r >= 0) {
            break;
        }
        if (r == -EAGAIN) {
            a->xruns++;
            status = 0;
            goto done;
        }
        if (r != -EPIPE && r != -ESTRPIPE) {
            status = (int32_t)r;
            goto done;
        }
        a->xruns++; /* ran empty between the check and the write: restart once */
        status = 2;
        a->started = 0;
        if ((rc = snd_pcm_prepare(a->pcm)) < 0) {
            status = rc;
            goto done;
        }
    }
done:
    if (underruns != NULL) {
        *underruns = a->xruns;
    }
    return status;
}

void o1_alsa_close(int32_t handle)
{
    o1_alsa_t *a = o1_alsa_get(handle);
    if (a != NULL) {
        o1_alsa_release(a);
    }
}

#else /* not Linux: host test builds only */

int32_t o1_alsa_open(const char *device, int32_t capture, int32_t rate, int32_t channels, int32_t frame)
{
    (void)device; (void)capture; (void)rate; (void)channels; (void)frame;
    return -1;
}

int32_t o1_alsa_read(int32_t handle, int16_t *audio, int32_t *overruns)
{
    (void)audio;
    if (overruns != NULL) {
        *overruns = 0;
    }
    return handle < 0 ? handle : -1;
}

int32_t o1_alsa_write(int32_t handle, const int16_t *audio, int32_t *underruns)
{
    (void)audio;
    if (underruns != NULL) {
        *underruns = 0;
    }
    return handle < 0 ? handle : -1;
}

void o1_alsa_close(int32_t handle)
{
    (void)handle;
}

#endif
