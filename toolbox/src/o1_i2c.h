/*
 * o1_i2c.h - I2C controller transfers through Linux i2c-dev (I2C_RDWR), for the o1.I2CRead and o1.I2CWrite
 * Simulink blocks. 7-bit addresses.
 *
 * On the O1 the 40-pin header has I2C-MCU0 as /dev/i2c-1 (SDA GPIO2 = pin 3, SCL GPIO3 = pin 5). On-board devices:
 * EEPROM on /dev/i2c-2 at 0x51, HDC2010 humidity sensor on /dev/i2c-3 at 0x41. The device files belong to group i2c
 * (https://docs.t3gemstone.org/en/boards/o1/peripherals/i2c).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_I2C_H
#define O1_I2C_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens /dev/i2c-<bus>. Blocks on the same bus share one open file.
 * Returns a handle (>= 0) or a negative error code. */
int32_t o1_i2c_open(int32_t bus);

/* Reads nbytes from the device at address. reg_bytes 1 or 2: first writes the register address (2 bytes: most
 * significant byte first), then reads with a repeated start; reg_bytes 0: plain read. big_endian != 0: the device
 * sends each element of elem_bytes most significant byte first, and the bytes are swapped into the board's (little
 * endian) order. data is changed only when the read succeeds. Returns 0 or a negative error code (a device that does
 * not answer gives -ENXIO or -EREMOTEIO, depending on the controller driver). */
int32_t o1_i2c_read(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, void *data, uint32_t nbytes,
                    uint32_t elem_bytes, int32_t big_endian);

/* Writes the register address (if reg_bytes > 0) followed by nbytes of data in one message. Byte order as above.
 * Returns 0 or a negative error code. */
int32_t o1_i2c_write(int32_t handle, int32_t address, int32_t reg, int32_t reg_bytes, const void *data, uint32_t nbytes,
                     uint32_t elem_bytes, int32_t big_endian);

/* Closes the bus when its last user closes. */
void o1_i2c_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
