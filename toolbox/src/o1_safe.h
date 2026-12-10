/*
 * o1_safe.h - puts outputs into a safe state when a program ends in any way: normal stop, crash, or kill -9.
 *
 * A Linux PWM channel keeps running at its last duty cycle after the program that set it has died, and a GPIO line
 * keeps its last level. With motors on the PWM outputs that is dangerous. o1_safe starts a small guardian process
 * that waits on a pipe from the program; when the program ends without having released an output (the pipe closes),
 * the guardian writes that output's safe value and exits. Drivers register an output when they open it and remove
 * it again after they have put it into its safe state on a normal close.
 *
 * Call o1_safe_start() early in main (before other threads start); the register calls start it on first use
 * otherwise. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_SAFE_H
#define O1_SAFE_H

#ifdef __cplusplus
extern "C" {
#endif

/* Starts the guardian process (once per program). Returns 0 or a negative error code. */
int o1_safe_start(void);

/* If the program ends without o1_safe_remove(path): write `text` to the file `path` (e.g. a PWM duty_cycle file). */
int o1_safe_add_file(const char *path, const char *text);

/* If the program ends without o1_safe_remove(chip_path:offset): drive line `offset` of GPIO chip `chip_path`
 * (e.g. /dev/gpiochip2) to `value`. Linux only. */
int o1_safe_add_gpio(const char *chip_path, unsigned offset, int value);

/* Forgets an entry added before: `key` is the path given to o1_safe_add_file, or "chip_path:offset". */
int o1_safe_remove(const char *key);

#ifdef __cplusplus
}
#endif

#endif
