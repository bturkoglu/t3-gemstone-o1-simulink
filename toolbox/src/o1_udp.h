/*
 * o1_udp.h - UDP send and receive for the O1 Simulink blocks (o1.UDPSend, o1.UDPReceive); used for
 * hardware-in-the-loop runs with a plant model on the host computer. Data travel as raw bytes in the board's byte
 * order (little endian), the same layout as MathWorks' UDP Send/Receive blocks with little-endian byte order.
 * Plain POSIX sockets, so the same code also runs in host test builds.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#ifndef O1_UDP_H
#define O1_UDP_H

#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Opens a non-blocking UDP socket bound to local_port (0 = any free port). remote_ip ("" = none, receive only) and
 * remote_port give the destination of o1_udp_send. Returns a handle (>= 0) or a negative error code. */
int32_t o1_udp_open(int32_t local_port, const char *remote_ip, int32_t remote_port);

/* Sends one datagram of nbytes. Never blocks: a full socket buffer drops the datagram (-EAGAIN). Returns 0 or a
 * negative error code. */
int32_t o1_udp_send(int32_t handle, const void *data, uint32_t nbytes);

/* Reads every datagram waiting, without blocking, and copies the newest one of exactly nbytes into data (data is left
 * as it was when none arrived). *age_s = seconds since the last such datagram (-1 before the first one). Returns
 * the number of datagrams of the right size read in this call, or a negative error code. Datagrams of another size
 * are dropped and counted in o1_udp_wrong_size. */
int32_t o1_udp_receive(int32_t handle, void *data, uint32_t nbytes, double *age_s);

/* Number of datagrams dropped for having the wrong size since the socket was opened. */
uint32_t o1_udp_wrong_size(int32_t handle);

void o1_udp_close(int32_t handle);

#ifdef __cplusplus
}
#endif

#endif
