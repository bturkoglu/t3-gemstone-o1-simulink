/*
 * o1_spi.h - full-duplex SPI transfers through Linux spidev, for the o1.SPITransfer Simulink block.
 *
 * On the O1 the 40-pin header has SPI-MCU0: MOSI GPIO10 (pin 19), MISO GPIO9 (pin 21), SCLK GPIO11 (pin 23),
 * CS0 GPIO8 (pin 24) = /dev/spidev0.0 and CS2 GPIO7 (pin 26) = /dev/spidev0.2
 * (https://docs.t3gemstone.org/en/boards/o1/peripherals/introduction). On the same controller the LPS22DF barometer is
 * /dev/spidev0.1 and the ICM-20948 IMU /dev/spidev0.3 (docs/design-notes.md).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_SPI_H
#define O1_SPI_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens a spidev node and sets mode (0..3), clock in Hz and bits per word (8, 16 or 32). Mode is a setting of the
 * device node, so blocks on the same node must use the same mode. Returns a handle (>= 0) or a negative error code. */
int32_t o1_spi_open(const char *dev, int32_t mode, uint32_t speed_hz, int32_t bits_per_word);

/* One transfer of n bytes with chip select held low throughout: tx goes out while rx comes in. With 16 or 32 bits
 * per word, n must be a multiple of 2 or 4 and each word is in the board's (little endian) byte order. rx is changed
 * only when the transfer succeeds. Returns 0 or a negative error code. */
int32_t o1_spi_transfer(int32_t handle, const uint8_t *tx, uint8_t *rx, uint32_t n);

void o1_spi_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
