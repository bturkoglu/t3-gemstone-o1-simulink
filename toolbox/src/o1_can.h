/*
 * o1_can.h - CAN frames through Linux SocketCAN (raw sockets), for the o1.CANTransmit and o1.CANReceive Simulink
 * blocks. Classic CAN and CAN FD data frames; remote and error frames are not passed on.
 *
 * The O1 has one CAN interface with a TCAN1462-Q1 CAN FD transceiver (https://docs.t3gemstone.org/en/boards/o1/introduction);
 * on image v2026.3 it is can0. The bit rate is set outside the program: sudo ip link set can0 up type can bitrate 500000.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#ifndef O1_CAN_H
#define O1_CAN_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens a raw CAN socket on interface ifname (e.g. "can0"), without blocking.
 * receive = 0: transmit only (the socket takes in no frames).
 * receive = 1: takes in data frames; with filter != 0 only those with identifier filter_id of the given format
 *   (filter_extended != 0: 29-bit, else 11-bit).
 * fd_frames != 0: CAN FD frames too (for transmit the interface must be in FD mode, MTU 72).
 * An interface that is down gives a warning on stderr, not an error: frames flow once it is up.
 * Returns a handle (>= 0) or a negative error code (-ENODEV: no such interface). */
int32_t o1_can_open(const char *ifname, int32_t receive, int32_t filter, uint32_t filter_id, int32_t filter_extended,
                    int32_t fd_frames);

/* Sends one data frame of len bytes (classic: 0..8; FD: 0..8, 12, 16, 20, 24, 32, 48, 64) without blocking.
 * extended != 0: 29-bit identifier. brs != 0 (FD only): data phase at the data bit rate. Returns 0, or a negative
 * error code (-ENOBUFS or -EAGAIN: transmit queue full, frame dropped; -ENETDOWN: interface down). */
int32_t o1_can_send(int32_t handle, uint32_t id, int32_t extended, const void *data, uint32_t len, int32_t brs);

/* Reads every frame waiting, without blocking, and copies the newest one: its data into data (data_size bytes,
 * zero-filled after len), its identifier into *id (bit 31 set for a 29-bit identifier, as in SocketCAN) and its
 * length into *len. Outputs are left as they were when no frame arrived. Returns the number of frames read in this
 * call, or a negative error code. */
int32_t o1_can_receive(int32_t handle, uint8_t *data, uint32_t data_size, uint32_t *id, uint8_t *len);

void o1_can_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
