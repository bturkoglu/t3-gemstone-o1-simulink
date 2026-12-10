/*
 * o1_gpio.c - GPIO lines of the T3 Gemstone O1 through libgpiod (1.6 API, LGPL, linked dynamically).
 *
 * Lines are found by name (gpiochip numbers on the O1 are not stable across kernels). Consumer label of every
 * requested line: "o1-simulink" (visible with gpioinfo while the model runs).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#include "o1_gpio.h"

#if defined(__linux__)

#include <errno.h>
#include <gpiod.h>

#include "o1_safe.h"
#include <stdio.h>
#include <string.h>

#define O1_GPIO_MAX 32
#define O1_GPIO_CONSUMER "o1-simulink"

static struct gpiod_line *o1_lines[O1_GPIO_MAX];
static char o1_safe_keys[O1_GPIO_MAX][64]; /* "" = no safe value registered (see o1_gpio_set_safe) */
static int o1_safe_vals[O1_GPIO_MAX];

int32_t o1_gpio_open(const char *line_name, int32_t output, int32_t initial_value)
{
    struct gpiod_line *line;
    int h, rc;

    for (h = 0; h < O1_GPIO_MAX && o1_lines[h] != NULL; h++) {
    }
    if (h == O1_GPIO_MAX) {
        return -ENOSPC;
    }
    errno = 0;
    line = gpiod_line_find(line_name);
    if (line == NULL) {
        rc = errno != 0 ? -errno : -ENOENT;
        fprintf(stderr, "o1_gpio: no GPIO line named \"%s\"%s%s\n", line_name, errno != 0 ? ": " : "",
                errno != 0 ? strerror(errno) : "");
        return rc;
    }
    if (output) {
        rc = gpiod_line_request_output(line, O1_GPIO_CONSUMER, initial_value != 0);
    } else {
        rc = gpiod_line_request_input(line, O1_GPIO_CONSUMER);
    }
    if (rc != 0) {
        rc = -errno;
        fprintf(stderr, "o1_gpio: cannot request \"%s\" (%s)\n", line_name, strerror(errno));
        gpiod_line_close_chip(line);
        return rc;
    }
    o1_lines[h] = line;
    o1_safe_keys[h][0] = 0;
    return h;
}

int32_t o1_gpio_set_safe(int32_t handle, int32_t value)
{
    char chip[48];
    int rc;
    if (handle < 0 || handle >= O1_GPIO_MAX || o1_lines[handle] == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    snprintf(chip, sizeof chip, "/dev/%s", gpiod_chip_name(gpiod_line_get_chip(o1_lines[handle])));
    rc = o1_safe_add_gpio(chip, gpiod_line_offset(o1_lines[handle]), value != 0);
    if (rc == 0) {
        snprintf(o1_safe_keys[handle], sizeof o1_safe_keys[handle], "%s:%u", chip, gpiod_line_offset(o1_lines[handle]));
        o1_safe_vals[handle] = value != 0;
    }
    return rc;
}

int32_t o1_gpio_write(int32_t handle, int32_t value)
{
    if (handle < 0 || handle >= O1_GPIO_MAX || o1_lines[handle] == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    return gpiod_line_set_value(o1_lines[handle], value != 0) == 0 ? 0 : -errno;
}

int32_t o1_gpio_read(int32_t handle)
{
    int v;
    if (handle < 0 || handle >= O1_GPIO_MAX || o1_lines[handle] == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    v = gpiod_line_get_value(o1_lines[handle]);
    return v < 0 ? -errno : v;
}

void o1_gpio_close(int32_t handle)
{
    if (handle >= 0 && handle < O1_GPIO_MAX && o1_lines[handle] != NULL) {
        if (o1_safe_keys[handle][0] != 0) {
            gpiod_line_set_value(o1_lines[handle], o1_safe_vals[handle]);
        }
        gpiod_line_release(o1_lines[handle]);
        gpiod_line_close_chip(o1_lines[handle]);
        o1_lines[handle] = NULL;
        if (o1_safe_keys[handle][0] != 0) {
            o1_safe_remove(o1_safe_keys[handle]);
            o1_safe_keys[handle][0] = 0;
        }
    }
}

#else /* not Linux: host test builds only */

int32_t o1_gpio_open(const char *line_name, int32_t output, int32_t initial_value)
{
    (void)line_name; (void)output; (void)initial_value;
    return -1;
}

int32_t o1_gpio_write(int32_t handle, int32_t value)
{
    (void)value;
    return handle < 0 ? handle : -1;
}

int32_t o1_gpio_read(int32_t handle)
{
    return handle < 0 ? handle : -1;
}

int32_t o1_gpio_set_safe(int32_t handle, int32_t value)
{
    (void)value;
    return handle < 0 ? handle : -1;
}

void o1_gpio_close(int32_t handle)
{
    (void)handle;
}

#endif
