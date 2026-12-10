/*
 * o1_gpio.h - GPIO lines of the T3 Gemstone O1 through libgpiod (1.6 API), looked up by line name ("GPIO17").
 * Used by the o1.DigitalOutput and o1.DigitalInput Simulink blocks.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_GPIO_H
#define O1_GPIO_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Requests a line by name. output: 1 = output (starting at initial_value), 0 = input. Inputs keep the pull
 * resistor set by the device tree: on the O1 (kernel 6.12.24-ti) bias requests through the GPIO interface have no
 * effect (checked on 9 header pins), so none is offered. Returns a handle (>= 0) or a negative error code. */
int32_t o1_gpio_open(const char *line_name, int32_t output, int32_t initial_value);

/* Sets an output line (value != 0 -> high). Returns 0 or a negative error code. */
int32_t o1_gpio_write(int32_t handle, int32_t value);

/* Reads a line: 0 or 1, or a negative error code. */
int32_t o1_gpio_read(int32_t handle);

/* Output lines: the level (0/1) the line goes to when the program stops or ends in any other way (crash, kill -9,
 * through the o1_safe guardian). Without it the line keeps its last level. Returns 0 or a negative error code. */
int32_t o1_gpio_set_safe(int32_t handle, int32_t value);

/* Sets the safe level if one was given, then releases the line. */
void o1_gpio_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
