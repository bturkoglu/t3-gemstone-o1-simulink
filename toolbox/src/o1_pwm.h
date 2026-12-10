/*
 * o1_pwm.h - PWM outputs of the T3 Gemstone O1 through the Linux PWM sysfs interface.
 * Used by the o1.PWM Simulink block. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 *
 * Pins and their PWM units (the board's device-tree overlay for the pin must be enabled in /boot/uEnv.txt):
 *   GPIO12 ECAP0, GPIO16 ECAP1, GPIO18 ECAP2, GPIO5 / GPIO14 EPWM0 A / B, GPIO6 / GPIO13 EPWM1 A / B.
 * Writing to /sys/class/pwm needs root or a udev rule that gives a group write access (see docs/design-notes.md).
 */
#ifndef O1_PWM_H
#define O1_PWM_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Exports the pin's PWM channel, sets the frequency (Hz) and the starting duty cycle (0..1) and enables it.
 * Returns a handle (>= 0) or a negative error code. */
int32_t o1_pwm_open(const char *pin_name, double frequency_hz, double duty);

/* Sets the duty cycle (0..1, clipped). Writes only when the value changes. Returns 0 or a negative error code. */
int32_t o1_pwm_set(int32_t handle, double duty);

/* Sets the duty cycle (0..1) the channel goes to when the program stops or ends in any other way (crash, kill -9);
 * 0 (no pulses) unless set. For an ESC, the idle pulse: 1000 us x frequency (0.4 at 400 Hz). Returns 0 or an error. */
int32_t o1_pwm_set_safe(int32_t handle, double duty);

/* Holds the safe duty cycle for 50 ms, then disables and unexports the channel. */
void o1_pwm_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
