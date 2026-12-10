/*
 * o1_serial.h - serial ports (UARTs) of the T3 Gemstone O1 through termios, for the o1.SerialRead and o1.SerialWrite
 * Simulink blocks. Raw bytes, no flow control, never blocks.
 *
 * On the O1 the 40-pin header has UART-MAIN1 as /dev/ttyS3 (TX GPIO14 = pin 8, RX GPIO15 = pin 10); UART-MAIN6
 * (/dev/ttyS6) and UART-WKUP0 (/dev/ttyS0) need device tree overlays; /dev/ttyS2 is the Linux console (T3 docs,
 * https://docs.t3gemstone.org/en/boards/o1/peripherals/serial).
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_SERIAL_H
#define O1_SERIAL_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens a serial device in raw mode without blocking. baud: any rate the UART can make (set through termios2
 * BOTHER, so 100000 for SBUS works too); data_bits 5..8; parity 0 = none, 1 = odd, 2 = even; stop_bits 1 or 2.
 * Bytes waiting from before the open are discarded. A Read and a Write block on the same device share one open file:
 * a second open with the same settings returns the same handle, other settings give -EBUSY.
 * Returns a handle (>= 0) or a negative error code. */
int32_t o1_serial_open(const char *dev, int32_t baud, int32_t data_bits, int32_t parity, int32_t stop_bits);

/* Queues n bytes for sending without blocking. Returns 0 when all were queued, -EAGAIN when the output buffer was
 * full and the bytes were dropped in whole or in part, or another negative error code. */
int32_t o1_serial_write(int32_t handle, const void *data, uint32_t n);

/* Reads every byte waiting, without blocking, and cuts the byte stream into frames of frame_len bytes.
 * header_len > 0: a frame starts with the header_len bytes of header (counted in frame_len); bytes before a header
 *   are skipped, so the reader finds the frame boundaries again after a lost or extra byte.
 * header_len = 0: frames are consecutive pieces of frame_len bytes, counted from the first byte received after open.
 * mode 0 (newest): copies the newest complete frame into frame, drops the older complete ones and returns how many
 *   complete frames were found.
 * mode 1 (in order): copies the oldest complete frame into frame, keeps the rest for later calls and returns 1, or 0
 *   when no complete frame is waiting.
 * frame is left as it was when the return value is 0. Negative return value = error code (-EIO: the port hung up,
 * e.g. a USB adapter was unplugged). */
int32_t o1_serial_read_frame(int32_t handle, uint8_t *frame, uint32_t frame_len, const uint8_t *header,
                             uint32_t header_len, int32_t mode);

/* Bytes skipped while looking for a header since the open. */
uint32_t o1_serial_skipped(int32_t handle);

/* Lets queued output drain for at most 100 ms, discards the rest, and closes the device when its last user closes. */
void o1_serial_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
