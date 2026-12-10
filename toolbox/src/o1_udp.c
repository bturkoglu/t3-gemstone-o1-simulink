/*
 * o1_udp.c - non-blocking UDP datagrams for the O1 Simulink blocks (see o1_udp.h).
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_udp.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define O1_UDP_MAX 16
#define O1_UDP_BUF 65536

typedef struct {
    int fd;
    int has_remote;
    struct sockaddr_in remote;
    struct timespec last;
    int have_last;
    uint32_t wrong_size;
    unsigned char buf[O1_UDP_BUF]; /* per socket: blocks in different rate threads never share it */
} o1_udp_t;

static o1_udp_t o1_udps[O1_UDP_MAX];
static int o1_udp_ready = 0;

static o1_udp_t *o1_udp_get(int32_t h)
{
    return (h >= 0 && h < O1_UDP_MAX && o1_udps[h].fd >= 0) ? &o1_udps[h] : NULL;
}

int32_t o1_udp_open(int32_t local_port, const char *remote_ip, int32_t remote_port)
{
    struct sockaddr_in a;
    int h, fd, one = 1, rc;
    if (!o1_udp_ready) {
        for (h = 0; h < O1_UDP_MAX; h++) {
            o1_udps[h].fd = -1;
        }
        o1_udp_ready = 1;
    }
    if (local_port < 0 || local_port > 65535 || remote_port < 0 || remote_port > 65535) {
        return -EINVAL;
    }
    for (h = 0; h < O1_UDP_MAX && o1_udps[h].fd >= 0; h++) {
    }
    if (h == O1_UDP_MAX) {
        return -ENOSPC;
    }
    memset(&o1_udps[h], 0, sizeof o1_udps[h]);
    o1_udps[h].fd = -1;
    if (remote_ip != NULL && remote_ip[0] != 0) {
        o1_udps[h].remote.sin_family = AF_INET;
        o1_udps[h].remote.sin_port = htons((uint16_t)remote_port);
        if (inet_pton(AF_INET, remote_ip, &o1_udps[h].remote.sin_addr) != 1) {
            fprintf(stderr, "o1_udp: \"%s\" is not an IPv4 address\n", remote_ip);
            return -EINVAL;
        }
        o1_udps[h].has_remote = 1;
    }
    fd = socket(AF_INET, SOCK_DGRAM, 0);
    if (fd < 0) {
        return -errno;
    }
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    if (fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK) != 0) {
        rc = -errno;
        close(fd);
        return rc;
    }
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_addr.s_addr = htonl(INADDR_ANY);
    a.sin_port = htons((uint16_t)local_port);
    if (bind(fd, (struct sockaddr *)&a, sizeof a) != 0) {
        rc = -errno;
        fprintf(stderr, "o1_udp: cannot bind UDP port %d (%s)\n", (int)local_port, strerror(errno));
        close(fd);
        return rc;
    }
    o1_udps[h].fd = fd;
    return h;
}

int32_t o1_udp_send(int32_t handle, const void *data, uint32_t nbytes)
{
    o1_udp_t *u = o1_udp_get(handle);
    ssize_t r;
    if (u == NULL) {
        return handle < 0 ? handle : -EBADF;
    }
    if (!u->has_remote) {
        return -EDESTADDRREQ;
    }
    r = sendto(u->fd, data, nbytes, 0, (const struct sockaddr *)&u->remote, sizeof u->remote);
    return r == (ssize_t)nbytes ? 0 : (r < 0 ? -errno : -EIO);
}

int32_t o1_udp_receive(int32_t handle, void *data, uint32_t nbytes, double *age_s)
{
    o1_udp_t *u = o1_udp_get(handle);
    struct timespec now;
    int32_t n = 0;
    if (u == NULL) {
        if (age_s) *age_s = -1.0;
        return handle < 0 ? handle : -EBADF;
    }
    if (nbytes > O1_UDP_BUF) {
        return -EMSGSIZE;
    }
    for (;;) {
        ssize_t r = recv(u->fd, u->buf, O1_UDP_BUF, 0);
        if (r < 0) {
            if (errno == EINTR) {
                continue;
            }
            if (errno != EAGAIN && errno != EWOULDBLOCK) {
                return -errno;
            }
            break;
        }
        if ((uint32_t)r == nbytes) {
            memcpy(data, u->buf, nbytes);
            n++;
        } else {
            u->wrong_size++;
        }
    }
    clock_gettime(CLOCK_MONOTONIC, &now);
    if (n > 0) {
        u->last = now;
        u->have_last = 1;
    }
    if (age_s) {
        *age_s = u->have_last ? (double)(now.tv_sec - u->last.tv_sec) + 1e-9 * (double)(now.tv_nsec - u->last.tv_nsec)
                              : -1.0;
    }
    return n;
}

uint32_t o1_udp_wrong_size(int32_t handle)
{
    o1_udp_t *u = o1_udp_get(handle);
    return u ? u->wrong_size : 0;
}

void o1_udp_close(int32_t handle)
{
    o1_udp_t *u = o1_udp_get(handle);
    if (u != NULL) {
        close(u->fd);
        u->fd = -1;
    }
}
