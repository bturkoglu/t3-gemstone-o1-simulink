/*
 * o1_pwm.c - PWM outputs of the T3 Gemstone O1 through the Linux PWM sysfs interface (/sys/class/pwm).
 *
 * The PWM chip is found by its device (e.g. 23100000.pwm for ECAP0), not by its pwmchipN number, which depends on
 * probe order. The duty cycle file stays open, so a change costs one write.
 *
 * Safe stop: a sysfs PWM channel keeps its last duty cycle after the program has died. Every open channel is
 * registered with the o1_safe guardian process (o1_safe.c) with its safe duty cycle (0 unless o1_pwm_set_safe sets
 * another, e.g. the 1000 us idle pulse of an ESC), which it writes if the program ends without o1_pwm_close: crash,
 * kill -9. o1_pwm_close itself first holds the safe duty cycle for 50 ms, then switches the channel off.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#include "o1_pwm.h"

#if defined(__linux__)

#include "o1_safe.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <stdio.h>
#include <string.h>
#include <time.h>
#include <unistd.h>

#define O1_PWM_MAX 8

typedef struct {
    const char *pin;
    const char *device; /* basename of /sys/class/pwm/pwmchipN/device */
    int channel;
} o1_pwm_pin_t;

static const o1_pwm_pin_t o1_pwm_pins[] = {
    {"GPIO12", "23100000.pwm", 0}, /* ECAP0 */
    {"GPIO16", "23110000.pwm", 0}, /* ECAP1 */
    {"GPIO18", "23120000.pwm", 0}, /* ECAP2 */
    {"GPIO5", "23000000.pwm", 0},  /* EPWM0 A */
    {"GPIO14", "23000000.pwm", 1}, /* EPWM0 B */
    {"GPIO6", "23010000.pwm", 0},  /* EPWM1 A */
    {"GPIO13", "23010000.pwm", 1}, /* EPWM1 B */
};

typedef struct {
    int used;
    char dir[PATH_MAX];  /* /sys/class/pwm/pwmchipN */
    int channel;
    int duty_fd;
    long long period_ns;
    long long duty_ns;
    long long safe_ns;
    char duty_path[256];
} o1_pwm_t;

static o1_pwm_t o1_pwms[O1_PWM_MAX];

static int o1_pwm_write_file(const char *path, const char *text)
{
    int fd = open(path, O_WRONLY | O_CLOEXEC), rc = 0;
    if (fd < 0) {
        return -errno;
    }
    if (write(fd, text, strlen(text)) < 0) {
        rc = -errno;
    }
    close(fd);
    return rc;
}

static int o1_pwm_attr(const o1_pwm_t *p, const char *attr, long long value)
{
    char path[PATH_MAX + 64], text[32];
    snprintf(path, sizeof path, "%s/pwm%d/%s", p->dir, p->channel, attr);
    snprintf(text, sizeof text, "%lld", value);
    return o1_pwm_write_file(path, text);
}

/* /sys/class/pwm/pwmchipN whose device link ends in `device` */
static int o1_pwm_find_chip(const char *device, char *dir, size_t n)
{
    DIR *d = opendir("/sys/class/pwm");
    struct dirent *e;
    int found = 0;
    if (d == NULL) {
        return -errno;
    }
    while (!found && (e = readdir(d)) != NULL) {
        char link[PATH_MAX], target[PATH_MAX];
        ssize_t len;
        if (strncmp(e->d_name, "pwmchip", 7) != 0) {
            continue;
        }
        snprintf(link, sizeof link, "/sys/class/pwm/%s/device", e->d_name);
        len = readlink(link, target, sizeof target - 1);
        if (len <= 0) {
            continue;
        }
        target[len] = 0;
        const char *base = strrchr(target, '/');
        base = base ? base + 1 : target;
        if (strcmp(base, device) == 0) {
            snprintf(dir, n, "/sys/class/pwm/%s", e->d_name);
            found = 1;
        }
    }
    closedir(d);
    return found ? 0 : -ENODEV;
}

static void o1_pwm_sleep_ms(long ms)
{
    struct timespec t = {ms / 1000, (ms % 1000) * 1000000L};
    nanosleep(&t, NULL);
}

int32_t o1_pwm_open(const char *pin_name, double frequency_hz, double duty)
{
    const o1_pwm_pin_t *pin = NULL;
    o1_pwm_t *p;
    char path[PATH_MAX + 64], text[16];
    unsigned i;
    int h, rc, tries;

    for (i = 0; i < sizeof o1_pwm_pins / sizeof o1_pwm_pins[0]; i++) {
        if (strcmp(pin_name, o1_pwm_pins[i].pin) == 0) {
            pin = &o1_pwm_pins[i];
        }
    }
    if (pin == NULL) {
        fprintf(stderr, "o1_pwm: %s has no PWM unit (GPIO5, 6, 12, 13, 14, 16 or 18)\n", pin_name);
        return -EINVAL;
    }
    if (!(frequency_hz > 0.0) || frequency_hz > 1e8) {
        return -EINVAL;
    }
    for (h = 0; h < O1_PWM_MAX && o1_pwms[h].used; h++) {
    }
    if (h == O1_PWM_MAX) {
        return -ENOSPC;
    }
    p = &o1_pwms[h];
    memset(p, 0, sizeof *p);
    p->duty_fd = -1;
    p->channel = pin->channel;
    rc = o1_pwm_find_chip(pin->device, p->dir, sizeof p->dir);
    if (rc != 0) {
        fprintf(stderr, "o1_pwm: no PWM chip %s for %s; enable its overlay in /boot/uEnv.txt\n", pin->device, pin_name);
        return rc;
    }
    /* export unless already exported (then a user without write access to export can still use it), then wait
     * for the channel directory and its permissions */
    snprintf(path, sizeof path, "%s/pwm%d", p->dir, p->channel);
    rc = 0;
    if (access(path, F_OK) != 0) {
        snprintf(path, sizeof path, "%s/export", p->dir);
        snprintf(text, sizeof text, "%d", p->channel);
        rc = o1_pwm_write_file(path, text);
    }
    if (rc != 0 && rc != -EBUSY) {
        fprintf(stderr, "o1_pwm: cannot export %s channel %d (%s)%s\n", p->dir, p->channel, strerror(-rc),
                rc == -EACCES ? "; PWM needs root or the udev rule board/61-o1-pwm.rules" : "");
        return rc;
    }
    snprintf(path, sizeof path, "%s/pwm%d/duty_cycle", p->dir, p->channel);
    for (tries = 0; tries < 100; tries++) { /* up to 1 s for udev */
        p->duty_fd = open(path, O_WRONLY | O_CLOEXEC);
        if (p->duty_fd >= 0) {
            break;
        }
        o1_pwm_sleep_ms(10);
    }
    if (p->duty_fd < 0) {
        rc = -errno;
        fprintf(stderr, "o1_pwm: cannot open %s (%s)\n", path, strerror(errno));
        return rc;
    }
    if (strlen(path) >= sizeof p->duty_path) {   /* sysfs paths are short; refuse rather than register a cut path */
        close(p->duty_fd);
        p->duty_fd = -1;
        return -ENAMETOOLONG;
    }
    memcpy(p->duty_path, path, strlen(path) + 1);
    p->used = 1;
    if (duty < 0.0) duty = 0.0;
    if (duty > 1.0) duty = 1.0;
    p->period_ns = (long long)(1e9 / frequency_hz + 0.5);
    /* the duty cycle may never exceed the period: lower it before changing the period */
    if ((rc = o1_pwm_attr(p, "enable", 0)) != 0 && rc != -EINVAL) {
        goto fail;
    }
    if ((rc = o1_pwm_attr(p, "duty_cycle", 0)) != 0 || (rc = o1_pwm_attr(p, "period", p->period_ns)) != 0) {
        fprintf(stderr, "o1_pwm: %s cannot run at %.6g Hz (%s)\n", pin_name, frequency_hz, strerror(-rc));
        goto fail;
    }
    p->safe_ns = 0;
    if ((rc = o1_safe_add_file(p->duty_path, "0")) != 0) {
        fprintf(stderr, "o1_pwm: cannot start the safe-stop guardian (%s)\n", strerror(-rc));
        goto fail;
    }
    p->duty_ns = -1;
    if ((rc = o1_pwm_set(h, duty)) != 0 || (rc = o1_pwm_attr(p, "enable", 1)) != 0) {
        goto fail;
    }
    return h;

fail:
    o1_pwm_close(h);
    return rc;
}

int32_t o1_pwm_set(int32_t handle, double duty)
{
    o1_pwm_t *p;
    char text[32];
    long long ns;
    int len;

    if (handle < 0 || handle >= O1_PWM_MAX || !o1_pwms[handle].used) {
        return handle < 0 ? handle : -EBADF;
    }
    p = &o1_pwms[handle];
    if (!(duty > 0.0)) duty = 0.0; /* also NaN */
    if (duty > 1.0) duty = 1.0;
    ns = (long long)(duty * (double)p->period_ns + 0.5);
    if (ns == p->duty_ns) {
        return 0;
    }
    len = snprintf(text, sizeof text, "%lld", ns);
    if (pwrite(p->duty_fd, text, (size_t)len, 0) < 0) {
        return -errno;
    }
    p->duty_ns = ns;
    return 0;
}

int32_t o1_pwm_set_safe(int32_t handle, double duty)
{
    o1_pwm_t *p;
    char text[32];
    if (handle < 0 || handle >= O1_PWM_MAX || !o1_pwms[handle].used) {
        return handle < 0 ? handle : -EBADF;
    }
    p = &o1_pwms[handle];
    if (!(duty > 0.0)) duty = 0.0;
    if (duty > 1.0) duty = 1.0;
    p->safe_ns = (long long)(duty * (double)p->period_ns + 0.5);
    snprintf(text, sizeof text, "%lld", p->safe_ns);
    return o1_safe_add_file(p->duty_path, text);
}

void o1_pwm_close(int32_t handle)
{
    o1_pwm_t *p;
    char path[PATH_MAX + 64], text[32];
    int len;
    if (handle < 0 || handle >= O1_PWM_MAX || !o1_pwms[handle].used) {
        return;
    }
    p = &o1_pwms[handle];
    if (p->duty_fd >= 0 && p->duty_ns != p->safe_ns) { /* hold the safe value briefly (an ESC sees idle pulses) */
        len = snprintf(text, sizeof text, "%lld", p->safe_ns);
        if (pwrite(p->duty_fd, text, (size_t)len, 0) >= 0) {
            p->duty_ns = p->safe_ns;
            o1_pwm_sleep_ms(50);
        }
    }
    o1_pwm_attr(p, "enable", 0);
    if (p->duty_fd >= 0) {
        close(p->duty_fd);
    }
    snprintf(path, sizeof path, "%s/unexport", p->dir);
    snprintf(text, sizeof text, "%d", p->channel);
    o1_pwm_write_file(path, text);
    o1_safe_remove(p->duty_path);
    p->used = 0;
}

#else /* not Linux: host test builds only */

int32_t o1_pwm_open(const char *pin_name, double frequency_hz, double duty)
{
    (void)pin_name; (void)frequency_hz; (void)duty;
    return -1;
}

int32_t o1_pwm_set(int32_t handle, double duty)
{
    (void)duty;
    return handle < 0 ? handle : -1;
}

int32_t o1_pwm_set_safe(int32_t handle, double duty)
{
    (void)duty;
    return handle < 0 ? handle : -1;
}

void o1_pwm_close(int32_t handle)
{
    (void)handle;
}

#endif
