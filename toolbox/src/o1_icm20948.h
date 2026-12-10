/*
 * o1_icm20948.h - ICM-20948 accelerometer, gyroscope and temperature over Linux spidev (T3 Gemstone O1 IMU).
 * Used by the o1.IMU Simulink block. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_ICM20948_H
#define O1_ICM20948_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens and configures the sensor. Returns a handle (>= 0) or a negative error code.
 *   dev            spidev node, e.g. "/dev/spidev0.3"
 *   spi_hz         SPI clock in Hz (the block keeps it at or below 7 MHz)
 *   accel_fs_sel   0..3 = +-2, 4, 8, 16 g          gyro_fs_sel  0..3 = +-250, 500, 1000, 2000 deg/s
 *   accel_dlpf     0..7 = on-chip low-pass setting, -1 = bypassed (FCHOICE = 0); same for gyro_dlpf
 *   rate_div       sample rate divider: output rate 1125/(1 + rate_div) Hz while the low-pass filter is on */
int32_t o1_imu_open(const char *dev, uint32_t spi_hz, int32_t accel_fs_sel, int32_t gyro_fs_sel,
                    int32_t accel_dlpf, int32_t gyro_dlpf, int32_t rate_div);

/* Reads one sample: acceleration in m/s^2, angular rate in rad/s (sensor axes), die temperature in degC.
 * Returns 0, or a negative error code (outputs then hold zeros). */
int32_t o1_imu_read(int32_t handle, double acc[3], double gyro[3], double *temp_c);

void o1_imu_close(int32_t handle);

/* For recorders: enable the raw-data-ready flag, then poll it. o1_imu_read_raw_if_ready returns 1 and the raw
 * big-endian-decoded words (accel x, y, z, gyro x, y, z, temperature) when a new sample is ready, 0 when not yet,
 * or a negative error code. Scales convert raw words to m/s^2 and rad/s. */
int32_t o1_imu_enable_drdy(int32_t handle);
int32_t o1_imu_read_raw_if_ready(int32_t handle, int16_t raw[7]);
double o1_imu_acc_scale(int32_t handle);
double o1_imu_gyro_scale(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
