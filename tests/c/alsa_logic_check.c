/* uses: o1_alsa.c linux
 * alsa_logic_check.c - checks the frame logic of toolbox/src/o1_alsa.c without sound hardware: start on the first
 * call, one frame per call, dropping old capture frames, capture overrun restart, playback cushion, dropped
 * playback frames, playback underrun restart, channel layout, error paths.
 *
 * The file defines the alsa-lib functions o1_alsa.c calls, as a simulated sound card whose clock the test moves by
 * hand (fake_advance), and is linked instead of libasound. Capture samples carry their device frame number, so
 * every gap can be counted; playback logs every frame the simulated card plays.
 *
 * Build and run on Linux (needs a header alsa/asoundlib.h: the one of libasound2-dev, or a file with only the
 * declarations of the functions used):
 *   gcc -std=gnu11 -Wall -Wextra -I../../toolbox/src alsa_logic_check.c ../../toolbox/src/o1_alsa.c -o alsa_logic_check
 *   ./alsa_logic_check
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#include <alsa/asoundlib.h>
#include <errno.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "o1_alsa.h"

/* ---------------- simulated sound card ---------------- */

enum { FK_OPEN, FK_PREPARED, FK_RUNNING, FK_XRUN };

struct _snd_pcm {
    int capture, state;
    unsigned int rate, channels;
    snd_pcm_uframes_t buffer, period, start_threshold;
    unsigned long long hw, appl;          /* device and application positions (frames, never reset) */
    unsigned long long start_dev, start_hw; /* capture: device time and position at the last start */
};
struct _snd_pcm_hw_params { int unused; };
struct _snd_pcm_sw_params { snd_pcm_uframes_t start_threshold; };

#define FK_MAX 8
static snd_pcm_t *fk_open_pcms[FK_MAX];
static unsigned long long fk_dev_time;   /* frames since the test began */
static unsigned int fk_rate_offered;     /* 0 = any rate is accepted */
static int16_t fk_wlog[1u << 22];        /* playback: every written frame, interleaved, by position */
static int16_t fk_plog[1u << 21];        /* playback: channel 0 of every played frame */
static unsigned long fk_nplayed, fk_underrun_events;

static int16_t fk_cap_value(unsigned long long g, unsigned int c)
{
    return (int16_t)((int)(g % 30000u) * (c == 0 ? 1 : -1));
}

/* the simulated card moves n frames */
static void fake_advance(unsigned long long n)
{
    int k;
    fk_dev_time += n;
    for (k = 0; k < FK_MAX; k++) {
        snd_pcm_t *p = fk_open_pcms[k];
        if (p == NULL || p->state != FK_RUNNING) {
            continue;
        }
        if (p->capture) {
            p->hw += n;
            if (p->hw - p->appl > p->buffer) {
                p->state = FK_XRUN;
            }
        } else {
            unsigned long long m;
            for (m = 0; m < n; m++) {
                if (p->hw >= p->appl) {
                    p->state = FK_XRUN;
                    fk_underrun_events++;
                    break;
                }
                fk_plog[fk_nplayed++] = fk_wlog[p->hw * p->channels];
                p->hw++;
            }
        }
    }
}

int snd_pcm_open(snd_pcm_t **pcm, const char *name, snd_pcm_stream_t stream, int mode)
{
    int k;
    (void)mode;
    if (strcmp(name, "nodevice") == 0) {
        return -ENOENT;
    }
    for (k = 0; k < FK_MAX && fk_open_pcms[k] != NULL; k++) {
    }
    if (k == FK_MAX) {
        return -ENOMEM;
    }
    *pcm = (snd_pcm_t *)calloc(1, sizeof **pcm);
    (*pcm)->capture = stream == SND_PCM_STREAM_CAPTURE;
    (*pcm)->state = FK_OPEN;
    (*pcm)->start_threshold = 1;
    fk_open_pcms[k] = *pcm;
    return 0;
}

int snd_pcm_close(snd_pcm_t *pcm)
{
    int k;
    for (k = 0; k < FK_MAX; k++) {
        if (fk_open_pcms[k] == pcm) {
            fk_open_pcms[k] = NULL;
        }
    }
    free(pcm);
    return 0;
}

int snd_pcm_hw_params_malloc(snd_pcm_hw_params_t **ptr) { *ptr = calloc(1, sizeof **ptr); return 0; }
void snd_pcm_hw_params_free(snd_pcm_hw_params_t *obj) { free(obj); }
int snd_pcm_sw_params_malloc(snd_pcm_sw_params_t **ptr) { *ptr = calloc(1, sizeof **ptr); return 0; }
void snd_pcm_sw_params_free(snd_pcm_sw_params_t *obj) { free(obj); }
int snd_pcm_hw_params_any(snd_pcm_t *pcm, snd_pcm_hw_params_t *params) { (void)pcm; (void)params; return 0; }

int snd_pcm_hw_params_set_access(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, snd_pcm_access_t _access)
{
    (void)pcm; (void)params;
    return _access == SND_PCM_ACCESS_RW_INTERLEAVED ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_format(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, snd_pcm_format_t val)
{
    (void)pcm; (void)params;
    return val == SND_PCM_FORMAT_S16_LE ? 0 : -EINVAL;
}

int snd_pcm_hw_params_set_channels(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, unsigned int val)
{
    (void)params;
    pcm->channels = val;
    return 0;
}

int snd_pcm_hw_params_set_rate_near(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, unsigned int *val, int *dir)
{
    (void)params; (void)dir;
    if (fk_rate_offered != 0) {
        *val = fk_rate_offered;
    }
    pcm->rate = *val;
    return 0;
}

int snd_pcm_hw_params_set_period_size_near(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, snd_pcm_uframes_t *val,
                                           int *dir)
{
    (void)params; (void)dir;
    pcm->period = *val;
    return 0;
}

int snd_pcm_hw_params_set_buffer_size_near(snd_pcm_t *pcm, snd_pcm_hw_params_t *params, snd_pcm_uframes_t *val)
{
    (void)params;
    pcm->buffer = *val;
    return 0;
}

int snd_pcm_hw_params(snd_pcm_t *pcm, snd_pcm_hw_params_t *params)
{
    (void)params;
    pcm->state = FK_PREPARED;
    return 0;
}

int snd_pcm_get_params(snd_pcm_t *pcm, snd_pcm_uframes_t *buffer_size, snd_pcm_uframes_t *period_size)
{
    *buffer_size = pcm->buffer;
    *period_size = pcm->period;
    return 0;
}

int snd_pcm_sw_params_current(snd_pcm_t *pcm, snd_pcm_sw_params_t *params)
{
    params->start_threshold = pcm->start_threshold;
    return 0;
}

int snd_pcm_sw_params_set_avail_min(snd_pcm_t *pcm, snd_pcm_sw_params_t *params, snd_pcm_uframes_t val)
{
    (void)pcm; (void)params; (void)val;
    return 0;
}

int snd_pcm_sw_params_set_start_threshold(snd_pcm_t *pcm, snd_pcm_sw_params_t *params, snd_pcm_uframes_t val)
{
    (void)pcm;
    params->start_threshold = val;
    return 0;
}

int snd_pcm_sw_params(snd_pcm_t *pcm, snd_pcm_sw_params_t *params)
{
    pcm->start_threshold = params->start_threshold;
    return 0;
}

int snd_pcm_drop(snd_pcm_t *pcm)
{
    pcm->state = FK_OPEN;
    return 0;
}

int snd_pcm_start(snd_pcm_t *pcm)
{
    if (pcm->state != FK_PREPARED) {
        return -EBADFD;
    }
    pcm->state = FK_RUNNING;
    pcm->start_dev = fk_dev_time;
    pcm->start_hw = pcm->hw;
    return 0;
}

int snd_pcm_prepare(snd_pcm_t *pcm)
{
    pcm->state = FK_PREPARED;
    if (pcm->capture) {
        pcm->hw = pcm->appl; /* data not read is lost */
    } else {
        pcm->appl = pcm->hw; /* queue emptied */
    }
    return 0;
}

snd_pcm_sframes_t snd_pcm_avail(snd_pcm_t *pcm)
{
    if (pcm->state == FK_XRUN) {
        return -EPIPE;
    }
    if (pcm->capture) {
        return (snd_pcm_sframes_t)(pcm->hw - pcm->appl);
    }
    return (snd_pcm_sframes_t)(pcm->buffer - (pcm->appl - pcm->hw));
}

snd_pcm_sframes_t snd_pcm_readi(snd_pcm_t *pcm, void *buffer, snd_pcm_uframes_t size)
{
    int16_t *b = (int16_t *)buffer;
    snd_pcm_uframes_t i;
    unsigned int c;
    if (!pcm->capture) {
        return -EBADFD;
    }
    if (pcm->state == FK_XRUN) {
        return -EPIPE;
    }
    if (pcm->state != FK_RUNNING || pcm->hw - pcm->appl < size) {
        return -EAGAIN;
    }
    for (i = 0; i < size; i++) {
        unsigned long long g = pcm->start_dev + (pcm->appl + i - pcm->start_hw);
        for (c = 0; c < pcm->channels; c++) {
            b[i * pcm->channels + c] = fk_cap_value(g, c);
        }
    }
    pcm->appl += size;
    return (snd_pcm_sframes_t)size;
}

snd_pcm_sframes_t snd_pcm_writei(snd_pcm_t *pcm, const void *buffer, snd_pcm_uframes_t size)
{
    if (pcm->capture) {
        return -EBADFD;
    }
    if (pcm->state == FK_XRUN) {
        return -EPIPE;
    }
    if (pcm->buffer - (pcm->appl - pcm->hw) < size) {
        return -EAGAIN;
    }
    memcpy(&fk_wlog[pcm->appl * pcm->channels], buffer, size * pcm->channels * sizeof(int16_t));
    pcm->appl += size;
    if (pcm->state == FK_PREPARED && pcm->appl - pcm->hw >= pcm->start_threshold) {
        pcm->state = FK_RUNNING;
    }
    return (snd_pcm_sframes_t)size;
}

const char *snd_strerror(int errnum)
{
    return strerror(errnum < 0 ? -errnum : errnum);
}

/* ---------------- checks ---------------- */

#define F 480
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

static void reset_card(void)
{
    fk_dev_time = 0;
    fk_rate_offered = 0;
    fk_nplayed = 0;
    fk_underrun_events = 0;
}

/* device frames during call k when the card clock is `ppm` parts per million off */
static unsigned long long frames_in_call(int k, long ppm)
{
    long double a = (long double)F * (1.0L + (long double)ppm * 1e-6L);
    return (unsigned long long)((long double)(k + 1) * a) - (unsigned long long)((long double)k * a);
}

static snd_pcm_t *pcm_of(void)
{
    int k;
    for (k = FK_MAX - 1; k >= 0; k--) {
        if (fk_open_pcms[k] != NULL) {
            return fk_open_pcms[k];
        }
    }
    return NULL;
}

/* capture for n calls; card clock off by ppm; `stall_at` >= 0: the model misses `stall` frames of time before that
 * call. Checks the data of every frame read against the device frame numbers. */
static void capture_run(const char *name, int n, long ppm, int stall_at, int stall)
{
    int16_t out[F];
    int32_t ov = 0, st;
    int k, n0 = 0, n1 = 0, n2 = 0, nerr = 0, cont_err = 0, restarted = 0;
    long last = -1;
    unsigned long long maxleft = 0;
    int h;

    reset_card();
    h = o1_alsa_open("fake", 1, 48000, 1, F);
    CHECK(h >= 0, "%s: open gave %d", name, h);
    if (h < 0) {
        return;
    }
    for (k = 0; k < n; k++) {
        if (k == stall_at) {
            fake_advance((unsigned long long)stall * F);
        }
        memset(out, 0x55, sizeof out);
        st = o1_alsa_read(h, out, &ov);
        if (st == 0) {
            n0++;
            if (k == stall_at) {
                restarted = 1; /* overrun: the stream was restarted, the next frame starts afresh */
            } else if (k > 0 && ppm >= 0) {
                cont_err++;    /* only a slower card may leave a call without a frame */
            }
        } else if (st == 1 || st == 2) {
            int i;
            long first = out[0];
            if (st == 1) {
                n1++;
            } else {
                n2++;
            }
            for (i = 1; i < F; i++) {
                if ((out[i] - out[i - 1] + 30000) % 30000 != 1) {
                    cont_err++;
                    break;
                }
            }
            if (last >= 0 && !restarted) {
                long d = (first - last + 30000) % 30000;
                if (st == 1 && d != 1) {
                    cont_err++; /* a frame read without a drop must follow the previous one */
                }
                if (st == 2 && ((d - 1) % F != 0 || d == 1)) {
                    cont_err++; /* a drop skips whole frames */
                }
            }
            restarted = 0;
            last = out[F - 1];
            {
                snd_pcm_t *p = pcm_of();
                if (p->hw - p->appl > maxleft) {
                    maxleft = p->hw - p->appl;
                }
            }
        } else {
            nerr++;
        }
        fake_advance(frames_in_call(k, ppm));
    }
    printf("%s: calls %d, status 1: %d, status 2: %d, status 0: %d, errors %d, overruns %d, data errors %d, "
           "largest backlog after a read %llu samples\n", name, n, n1, n2, n0, nerr, (int)ov, cont_err, maxleft);
    CHECK(nerr == 0 && cont_err == 0, "%s: errors or broken data", name);
    CHECK(maxleft < 2 * F, "%s: backlog %llu >= two frames", name, maxleft);
    if (stall_at < 0) {
        CHECK(ov == n2, "%s: overruns %d != drops %d", name, (int)ov, n2);
    }
    if (ppm == 0 && stall_at < 0) {
        CHECK(n0 == 1 && n2 == 0 && ov == 0, "%s: want one start call, then a frame every call", name);
    }
    if (ppm > 0) {
        CHECK(n2 > 0 && n0 == 1, "%s: a faster card must cause drops and no empty calls", name);
    }
    if (ppm < 0) {
        CHECK(n2 == 0 && n0 > 1 && ov == 0, "%s: a slower card must cause empty calls and no drops", name);
    }
    if (stall_at >= 0) {
        CHECK(ov == 1, "%s: the stall must count one overrun, got %d", name, (int)ov);
    }
    o1_alsa_close(h);
}

/* playback for n calls; card clock off by ppm. Frame k carries samples (k*F + i) % 30000 + 1 (never 0). */
static void playback_run(const char *name, int n, long ppm)
{
    int16_t in[F];
    int32_t ur = 0, st;
    int k, n0 = 0, n1 = 0, n2 = 0, nerr = 0, bad = 0, h;
    unsigned long i, zeros_lead = 0, played_frames = 0, gaps = 0;

    reset_card();
    h = o1_alsa_open("fake", 0, 48000, 1, F);
    CHECK(h >= 0, "%s: open gave %d", name, h);
    if (h < 0) {
        return;
    }
    for (k = 0; k < n; k++) {
        int j;
        for (j = 0; j < F; j++) {
            in[j] = (int16_t)(((unsigned long)k * F + (unsigned long)j) % 30000u + 1u);
        }
        st = o1_alsa_write(h, in, &ur);
        if (st == 0) {
            n0++;
        } else if (st == 1) {
            n1++;
        } else if (st == 2) {
            n2++;
        } else {
            nerr++;
        }
        fake_advance(frames_in_call(k, ppm));
    }
    /* played log: 2 frames of silence first; afterwards runs of sent samples; silence only after an underrun */
    while (zeros_lead < fk_nplayed && fk_plog[zeros_lead] == 0) {
        zeros_lead++;
    }
    for (i = zeros_lead; i + 1 < fk_nplayed; i++) {
        int16_t a = fk_plog[i], b = fk_plog[i + 1];
        if (a != 0 && b != 0 && (b - a + 30000) % 30000 != 1) {
            if ((b - a - 1 + 30000) % 30000 % F != 0) {
                bad++; /* jumps must skip whole dropped frames */
            }
            gaps++;
        }
        if (a != 0 && b == 0) {
            gaps++;
        }
    }
    for (i = 0; i < fk_nplayed; i++) {
        played_frames += fk_plog[i] != 0;
    }
    printf("%s: calls %d, status 1: %d, status 2: %d, status 0: %d, errors %d, underruns %d, card underruns %lu, "
           "leading silence %lu samples, breaks in the played sequence %lu, bad jumps %d\n", name, n, n1, n2, n0, nerr,
           (int)ur, fk_underrun_events, zeros_lead, gaps, bad);
    CHECK(nerr == 0 && bad == 0, "%s: errors or broken sequence", name);
    CHECK(zeros_lead == 2 * F, "%s: leading silence %lu, want %d", name, zeros_lead, 2 * F);
    CHECK(ur == n0 + n2, "%s: underruns %d != drops %d + restarts %d", name, (int)ur, n0, n2);
    CHECK(fk_underrun_events == (unsigned long)n2 || fk_underrun_events == (unsigned long)n2 + 1,
          "%s: card underruns %lu vs restarts %d", name, fk_underrun_events, n2);
    if (ppm == 0) {
        CHECK(n1 == n && gaps == 0 && fk_underrun_events == 0, "%s: want every frame played in order", name);
    }
    if (ppm > 0) {
        CHECK(n2 > 0 && n0 == 0, "%s: a faster card must cause underruns, no drops", name);
    }
    if (ppm < 0) {
        CHECK(n0 > 0 && n2 == 0, "%s: a slower card must cause drops, no underruns", name);
    }
    o1_alsa_close(h);
}

static void stereo_check(void)
{
    enum { FS = 4 };
    int16_t out[FS * 2], in[FS * 2];
    int32_t cnt, st;
    int h, i, ok = 1;

    reset_card();
    h = o1_alsa_open("fake", 1, 48000, 2, FS);
    o1_alsa_read(h, out, &cnt); /* starts the stream */
    fake_advance(FS);
    st = o1_alsa_read(h, out, &cnt);
    for (i = 0; i < FS; i++) { /* column-major: column 0 = channel 0, column 1 = channel 1 */
        ok &= out[i] == fk_cap_value((unsigned long long)i, 0) && out[i + FS] == fk_cap_value((unsigned long long)i, 1);
    }
    printf("stereo capture: status %d, layout %s\n", (int)st, ok ? "column per channel" : "WRONG");
    CHECK(st == 1 && ok, "stereo capture layout");
    o1_alsa_close(h);

    reset_card();
    h = o1_alsa_open("fake", 0, 48000, 2, FS);
    for (i = 0; i < FS; i++) {
        in[i] = (int16_t)(100 + i);
        in[i + FS] = (int16_t)(200 + i);
    }
    st = o1_alsa_write(h, in, &cnt);
    ok = 1;
    for (i = 0; i < FS; i++) { /* after 2 frames of silence, interleaved L R L R */
        ok &= fk_wlog[(2 * FS + i) * 2] == 100 + i && fk_wlog[(2 * FS + i) * 2 + 1] == 200 + i;
    }
    printf("stereo playback: status %d, interleaving %s\n", (int)st, ok ? "right" : "WRONG");
    CHECK(st == 1 && ok, "stereo playback interleaving");
    o1_alsa_close(h);
}

static void error_checks(void)
{
    int16_t buf[F];
    int32_t cnt = 7;
    int h;

    reset_card();
    h = o1_alsa_open("nodevice", 1, 48000, 1, F);
    printf("unknown device: open %d\n", h);
    CHECK(h == -ENOENT, "unknown device should give -ENOENT");
    fk_rate_offered = 44100;
    h = o1_alsa_open("fake", 1, 48000, 1, F);
    printf("card runs 44100 Hz only, 48000 asked: open %d\n", h);
    CHECK(h == -EINVAL, "rate mismatch should give -EINVAL");
    fk_rate_offered = 0;
    CHECK(o1_alsa_open("fake", 1, 48000, 0, F) == -EINVAL, "0 channels accepted");
    CHECK(o1_alsa_read(-5, buf, &cnt) == -5 && cnt == 0, "read with a failed handle");
    h = o1_alsa_open("fake", 1, 48000, 1, F);
    CHECK(o1_alsa_write(h, buf, &cnt) == -EBADF, "write on a capture handle");
    o1_alsa_close(h);
    o1_alsa_close(h); /* second close is harmless */
}

int main(void)
{
    capture_run("capture, same clock", 2000, 0, -1, 0);
    capture_run("capture, card 1 % fast", 2000, 10000, -1, 0);
    capture_run("capture, card 1 % slow", 2000, -10000, -1, 0);
    capture_run("capture, card 200 ppm fast", 20000, 200, -1, 0);
    capture_run("capture, model stalls 20 frames at call 500", 2000, 0, 500, 20);
    playback_run("playback, same clock", 2000, 0);
    playback_run("playback, card 1 % fast", 2000, 10000);
    playback_run("playback, card 1 % slow", 2000, -10000);
    stereo_check();
    error_checks();
    if (fails != 0) {
        printf("ALSA LOGIC CHECK FAILED (%d)\n", fails);
        return 1;
    }
    printf("ALSA LOGIC CHECK PASSED\n");
    return 0;
}
