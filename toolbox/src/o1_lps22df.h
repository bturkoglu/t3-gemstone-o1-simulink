/*
 * o1_lps22df.h - LPS22DF barometer of the T3 Gemstone O1 over Linux spidev, for the o1.Barometer Simulink block.
 *
 * The part is an STMicroelectronics LPS22DFTR on SPI (https://docs.t3gemstone.org/en/boards/o1/introduction). It answers
 * on /dev/spidev0.1, CS1 of the controller that has the ICM-20948 on CS3; WHO_AM_I reads 0xB4 (docs/design-notes.md).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_LPS22DF_H
#define O1_LPS22DF_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens, resets and starts the sensor in continuous mode, then waits for its first sample (at most two sensor
 * periods). Returns a handle (>= 0) or a negative error code (-ENODEV: no LPS22DF answers).
 *   dev      spidev node, e.g. "/dev/spidev0.1"     spi_hz   SPI clock in Hz, at most 10 MHz
 *   odr      1..8 = 1, 4, 10, 25, 50, 75, 100, 200 Hz
 *   avg      averaging code 0..5 or 7 = 4, 8, 16, 32, 64, 128 or 512 samples; 512 allows at most 25 Hz, 128 at most
 *            75 Hz, 64 at most 100 Hz
 *   lowpass  0 = off, 1 = bandwidth ODR/4, 2 = ODR/9 (pressure only) */
int32_t o1_lps22df_open(const char *dev, uint32_t spi_hz, int32_t odr, int32_t avg, int32_t lowpass);

/* Reads the newest sample: pressure in Pa, temperature in degC. Returns 0 when the sensor made a new pressure sample
 * since the last read, 1 when not (the values are those of the last sample), or a negative error code (outputs then
 * hold zeros). */
int32_t o1_lps22df_read(int32_t handle, double *pressure_pa, double *temp_c);

/* Puts the sensor in power-down and closes the device. */
void o1_lps22df_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
