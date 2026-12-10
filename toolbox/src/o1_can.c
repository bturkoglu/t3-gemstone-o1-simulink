/*
 * o1_can.c - SocketCAN raw sockets for the O1 Simulink blocks (see o1_can.h).
 * Linux: non-blocking raw sockets; each block has its own socket, so every Receive block sees every frame that passes
 * its own filter, including frames sent by Transmit blocks of the same program (SocketCAN's local loopback).
 * Other systems: stubs for host test builds.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_can.h"

#include <string.h>

#if defined(__linux__)

#include <errno.h>
#include <linux/can.h>
#include <linux/can/raw.h>
#include <net/if.h>
#include <stdio.h>
#include <sys/ioctl.h>
#include <sys/socket.h>
#include <unistd.h>

#define O1_CAN_MAX 16

typedef struct {
    int fd;
    int fd_frames;
} o1_can_t;

static o1_can_t o1_cans[O1_CAN_MAX];
static int o1_can_ready = 0;

static o1_can_t *o1_can_get(int32_t h)
{
    return (h >= 0 && h < O1_CAN_MAX && o1_can_ready && o1_cans[h].fd >= 0) ? &o1_cans[h] : NULL;
}

static int o1_can_fd_len_ok(uint32_t len)
{
    return len <= 8 || len == 12 || len == 16 || len == 20 || len == 24 || len == 32 || len == 48 || len == 64;
}

int32_t o1_can_open(const char *ifname, int32_t receive, int32_t filter, uint32_t filter_id, int32_t filter_extended,
                    int32_t fd_frames)
{
    struct sockaddr_can a;
    struct ifreq ifr;
    struct can_filter flt;
    size_t nlen;
    int h, s, rc, ifindex, on = 1;

    if (!o1_can_ready) {
        for (h = 0; h < O1_CAN_MAX; h++) {
            o1_cans[h].fd = -1;
        }
        o1_can_ready = 1;
    }
    nlen = ifname != NULL ? strlen(ifname) : 0;
    if (nlen == 0 || nlen >= IFNAMSIZ ||
        (receive && filter && filter_id > (filter_extended ? CAN_EFF_MASK : CAN_SFF_MASK))) {
        fprintf(stderr, "o1_can: invalid settings\n");
        return -EINVAL;
    }
    for (h = 0; h < O1_CAN_MAX && o1_cans[h].fd >= 0; h++) {
    }
    if (h == O1_CAN_MAX) {
        return -ENOSPC;
    }
    s = socket(PF_CAN, SOCK_RAW | SOCK_NONBLOCK | SOCK_CLOEXEC, CAN_RAW);
    if (s < 0) {
        rc = -errno;
        fprintf(stderr, "o1_can: no CAN socket (%s)\n", strerror(errno));
        return rc;
    }
    memset(&ifr, 0, sizeof ifr);
    memcpy(ifr.ifr_name, ifname, nlen + 1);
    if (ioctl(s, SIOCGIFINDEX, &ifr) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_can: no interface %s (%s)\n", ifname, strerror(errno));
        close(s);
        return rc;
    }
    ifindex = ifr.ifr_ifindex;
    if (ioctl(s, SIOCGIFFLAGS, &ifr) == 0 && !(ifr.ifr_flags & IFF_UP)) {
        fprintf(stderr, "o1_can: %s is down; bring it up with: sudo ip link set %s up type can bitrate <bit/s>\n",
                ifname, ifname);
    }
    if (fd_frames) {
        if (setsockopt(s, SOL_CAN_RAW, CAN_RAW_FD_FRAMES, &on, sizeof on) != 0) {
            rc = -errno;
            fprintf(stderr, "o1_can: no CAN FD support (%s)\n", strerror(errno));
            close(s);
            return rc;
        }
        if (!receive && ioctl(s, SIOCGIFMTU, &ifr) == 0 && ifr.ifr_mtu != CANFD_MTU) {
            fprintf(stderr, "o1_can: %s is not in CAN FD mode (MTU %d); set it with: sudo ip link set %s up type can "
                            "bitrate <bit/s> dbitrate <bit/s> fd on\n", ifname, ifr.ifr_mtu, ifname);
            close(s);
            return -EOPNOTSUPP;
        }
    }
    if (!receive) {
        rc = setsockopt(s, SOL_CAN_RAW, CAN_RAW_FILTER, NULL, 0); /* transmit only: take in nothing */
    } else {
        if (filter) {
            flt.can_id = filter_id | (filter_extended ? CAN_EFF_FLAG : 0);
            flt.can_mask = (filter_extended ? CAN_EFF_MASK : CAN_SFF_MASK) | CAN_EFF_FLAG | CAN_RTR_FLAG;
        } else {
            flt.can_id = 0;
            flt.can_mask = CAN_RTR_FLAG; /* every data frame, no remote frames */
        }
        rc = setsockopt(s, SOL_CAN_RAW, CAN_RAW_FILTER, &flt, sizeof flt);
    }
    if (rc != 0) {
        rc = -errno;
        close(s);
        return rc;
    }
    memset(&a, 0, sizeof a);
    a.can_family = AF_CAN;
    a.can_ifindex = ifindex;
    if (bind(s, (struct sockaddr *)&a, sizeof a) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_can: cannot bind to %s (%s)\n", ifname, strerror(errno));
        close(s);
        return rc;
    }
    o1_cans[h].fd = s;
    o1_cans[h].fd_frames = fd_frames != 0;
    return h;
}

int32_t o1_can_send(int32_t handle, uint32_t id, int32_t extended, const void *data, uint32_t len, int32_t brs)
{
    o1_can_t *c = o1_can_get(handle);
    struct canfd_frame f; /* the first CAN_MTU bytes have the layout of struct can_frame */
    size_t mtu;
    ssize_t r;
    if (c == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (id > (extended ? CAN_EFF_MASK : CAN_SFF_MASK) || (c->fd_frames ? !o1_can_fd_len_ok(len) : len > CAN_MAX_DLEN)) {
        return -EINVAL;
    }
    memset(&f, 0, sizeof f);
    f.can_id = id | (extended ? CAN_EFF_FLAG : 0);
    f.len = (uint8_t)len;
    if (c->fd_frames) {
        f.flags = brs ? CANFD_BRS : 0;
        mtu = CANFD_MTU;
    } else {
        mtu = CAN_MTU;
    }
    if (len > 0) {
        memcpy(f.data, data, len);
    }
    for (;;) {
        r = write(c->fd, &f, mtu);
        if (r < 0 && errno == EINTR) {
            continue;
        }
        break;
    }
    if (r < 0) {
        return -errno;
    }
    return r == (ssize_t)mtu ? 0 : -EIO;
}

int32_t o1_can_receive(int32_t handle, uint8_t *data, uint32_t data_size, uint32_t *id, uint8_t *len)
{
    o1_can_t *c = o1_can_get(handle);
    struct canfd_frame f, last;
    int32_t n = 0;
    ssize_t r;
    uint32_t k;
    if (c == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    memset(&last, 0, sizeof last);
    for (;;) {
        r = read(c->fd, &f, sizeof f);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            if (errno == EAGAIN || errno == EWOULDBLOCK) {
                break;
            }
            return -errno;
        }
        if (r != (ssize_t)CAN_MTU && r != (ssize_t)CANFD_MTU) {
            continue;
        }
        last = f;
        n++;
    }
    if (n > 0) {
        k = last.len < data_size ? last.len : data_size;
        memset(data, 0, data_size);
        memcpy(data, last.data, k);
        *id = (last.can_id & CAN_EFF_FLAG) ? ((last.can_id & CAN_EFF_MASK) | 0x80000000u)
                                           : (last.can_id & CAN_SFF_MASK);
        *len = last.len;
    }
    return n;
}

void o1_can_close(int32_t handle)
{
    o1_can_t *c = o1_can_get(handle);
    if (c != NULL) {
        close(c->fd);
        c->fd = -1;
    }
}

#else /* not Linux: host test builds only */

int32_t o1_can_open(const char *ifname, int32_t receive, int32_t filter, uint32_t filter_id, int32_t filter_extended,
                    int32_t fd_frames)
{
    (void)ifname; (void)receive; (void)filter; (void)filter_id; (void)filter_extended; (void)fd_frames;
    return -1;
}

int32_t o1_can_send(int32_t handle, uint32_t id, int32_t extended, const void *data, uint32_t len, int32_t brs)
{
    (void)id; (void)extended; (void)data; (void)len; (void)brs;
    return handle < 0 ? handle : -1;
}

int32_t o1_can_receive(int32_t handle, uint8_t *data, uint32_t data_size, uint32_t *id, uint8_t *len)
{
    (void)data; (void)data_size; (void)id; (void)len;
    return handle < 0 ? handle : -1;
}

void o1_can_close(int32_t handle)
{
    (void)handle;
}

#endif
