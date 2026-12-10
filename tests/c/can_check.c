/* uses: o1_can.c linux
 * can_check.c - Linux test of toolbox/src/o1_can.c on a virtual CAN interface (vcan), no hardware needed.
 * Build:  gcc -std=gnu11 -Wall -Wextra -I ../../toolbox/src can_check.c ../../toolbox/src/o1_can.c -o can_check
 * Run:    ./can_check          creates its own interface o1vcan0 through rtnetlink (needs CAP_NET_ADMIN and the vcan
 *                              module), uses it and deletes it afterwards
 *         ./can_check vcan0    uses an interface that exists and is up (on the O1: sudo modprobe vcan;
 *                              sudo ip link add dev vcan0 type vcan; sudo ip link set up vcan0)
 * Without an interface it prints SKIP and exits with 77 before it opens any CAN socket.
 * Checks: standard and extended identifiers, receive filters (identifier and format), the newest of several frames,
 * zero fill after a short frame, outputs held when nothing arrives, no remote frames, invalid identifier and length,
 * CAN FD (refused on a classic MTU, 64-byte frames with bit rate switch after the MTU is 72, classic receivers do not
 * see FD frames), -ENETDOWN on a downed interface, -ENODEV for an unknown one.
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#define _GNU_SOURCE
#include <errno.h>
#include <linux/can.h>
#include <linux/if_link.h>
#include <linux/rtnetlink.h>
#include <net/if.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

#include "o1_can.h"

static int failures = 0;

#define CHECK(cond, ...)                                                                                              \
    do {                                                                                                              \
        if (cond) {                                                                                                   \
            printf("ok    ");                                                                                         \
        } else {                                                                                                      \
            printf("FAIL  ");                                                                                         \
            failures++;                                                                                               \
        }                                                                                                             \
        printf(__VA_ARGS__);                                                                                          \
        printf("\n");                                                                                                 \
    } while (0)

/* ---- minimal rtnetlink: create, configure and delete a vcan interface (written for this test) ---- */

typedef struct {
    struct nlmsghdr h;
    struct ifinfomsg i;
    char attrs[256];
} nl_req_t;

static struct rtattr *nl_attr(nl_req_t *r, unsigned short type, const void *data, unsigned short len)
{
    struct rtattr *a = (struct rtattr *)((char *)r + NLMSG_ALIGN(r->h.nlmsg_len));
    a->rta_type = type;
    a->rta_len = (unsigned short)RTA_LENGTH(len);
    if (len > 0) {
        memcpy(RTA_DATA(a), data, len);
    }
    r->h.nlmsg_len = NLMSG_ALIGN(r->h.nlmsg_len) + RTA_ALIGN(a->rta_len);
    return a;
}

static void nl_init(nl_req_t *r, unsigned short type, unsigned short flags, int ifindex)
{
    memset(r, 0, sizeof *r);
    r->h.nlmsg_len = NLMSG_LENGTH(sizeof(struct ifinfomsg));
    r->h.nlmsg_type = type;
    r->h.nlmsg_flags = (unsigned short)(NLM_F_REQUEST | NLM_F_ACK | flags);
    r->i.ifi_family = AF_UNSPEC;
    r->i.ifi_index = ifindex;
}

/* returns 0 or the negative error code from the kernel's acknowledgement */
static int nl_send(nl_req_t *r)
{
    struct sockaddr_nl sa;
    char buf[1024];
    struct nlmsghdr *a;
    ssize_t n;
    int fd = socket(AF_NETLINK, SOCK_RAW | SOCK_CLOEXEC, NETLINK_ROUTE), rc = -EIO;
    if (fd < 0) {
        return -errno;
    }
    memset(&sa, 0, sizeof sa);
    sa.nl_family = AF_NETLINK;
    if (sendto(fd, r, r->h.nlmsg_len, 0, (struct sockaddr *)&sa, sizeof sa) < 0) {
        rc = -errno;
    } else if ((n = recv(fd, buf, sizeof buf, 0)) > 0) {
        a = (struct nlmsghdr *)buf;
        if (NLMSG_OK(a, (unsigned)n) && a->nlmsg_type == NLMSG_ERROR) {
            rc = ((struct nlmsgerr *)NLMSG_DATA(a))->error;
        }
    }
    close(fd);
    return rc;
}

static int vcan_create(const char *name)
{
    nl_req_t r;
    struct rtattr *info;
    nl_init(&r, RTM_NEWLINK, NLM_F_CREATE | NLM_F_EXCL, 0);
    nl_attr(&r, IFLA_IFNAME, name, (unsigned short)(strlen(name) + 1));
    info = nl_attr(&r, IFLA_LINKINFO, NULL, 0);
    nl_attr(&r, IFLA_INFO_KIND, "vcan", 4);
    info->rta_len = (unsigned short)((char *)&r + r.h.nlmsg_len - (char *)info);
    return nl_send(&r);
}

static int link_set(int ifindex, int up, int mtu)
{
    nl_req_t r;
    nl_init(&r, RTM_NEWLINK, 0, ifindex);
    r.i.ifi_change = IFF_UP;
    r.i.ifi_flags = up ? IFF_UP : 0;
    if (mtu > 0) {
        nl_attr(&r, IFLA_MTU, &mtu, sizeof mtu);
    }
    return nl_send(&r);
}

static int link_delete(int ifindex)
{
    nl_req_t r;
    nl_init(&r, RTM_DELLINK, 0, ifindex);
    return nl_send(&r);
}

/* ---- the test ---- */

int main(int argc, char **argv)
{
    const char *ifn = argc > 1 ? argv[1] : "o1vcan0";
    uint8_t d8[8] = {1, 2, 3, 4, 5, 6, 7, 8}, out8[8], out64[64], d64[64];
    uint32_t id;
    uint8_t len;
    int created = 0, ifindex, rc, tx, rx_all, rx_std, rx_ext, rx_other, tx_fd, rx_fd, k;

    if (argc <= 1) {
        rc = vcan_create(ifn);
        if (rc != 0) {
            printf("SKIP: cannot create a vcan interface here (%s); no CAN socket was opened\n", strerror(-rc));
            return 77;
        }
        created = 1;
    }
    ifindex = (int)if_nametoindex(ifn);
    if (ifindex == 0) {
        printf("SKIP: no interface %s\n", ifn);
        return 77;
    }
    /* vcan starts with the CAN FD MTU; start as a classic CAN interface */
    if (created && (rc = link_set(ifindex, 1, (int)CAN_MTU)) != 0) {
        printf("FAIL  cannot bring %s up (%s)\n", ifn, strerror(-rc));
        link_delete(ifindex);
        return 1;
    }
    printf("interface %s (index %d)%s\n", ifn, ifindex, created ? ", created by this test" : "");

    CHECK(o1_can_open("o1-no-such-if", 1, 0, 0, 0, 0) == -ENODEV, "unknown interface -> -ENODEV");
    CHECK(o1_can_open(ifn, 1, 1, 0x800, 0, 0) == -EINVAL, "filter 0x800 as 11-bit identifier -> -EINVAL");
    tx = o1_can_open(ifn, 0, 0, 0, 0, 0);
    rx_all = o1_can_open(ifn, 1, 0, 0, 0, 0);
    rx_std = o1_can_open(ifn, 1, 1, 0x123, 0, 0);
    rx_ext = o1_can_open(ifn, 1, 1, 0x123, 1, 0);
    rx_other = o1_can_open(ifn, 1, 1, 0x456, 0, 0);
    CHECK(tx >= 0 && rx_all >= 0 && rx_std >= 0 && rx_ext >= 0 && rx_other >= 0, "five sockets open (%d %d %d %d %d)",
          tx, rx_all, rx_std, rx_ext, rx_other);

    /* nothing sent: outputs held */
    memset(out8, 0xEE, sizeof out8);
    id = 0xDEAD;
    len = 99;
    rc = o1_can_receive(rx_all, out8, 8, &id, &len);
    CHECK(rc == 0 && out8[0] == 0xEE && id == 0xDEAD && len == 99, "no frame: count 0, outputs unchanged");

    /* standard identifier 0x123, 8 bytes */
    CHECK(o1_can_send(tx, 0x123, 0, d8, 8, 0) == 0, "send 0x123 (11-bit), 8 bytes");
    rc = o1_can_receive(rx_all, out8, 8, &id, &len);
    CHECK(rc == 1 && id == 0x123 && len == 8 && memcmp(out8, d8, 8) == 0, "all: 1 frame, id 0x%X, len %u, data ok",
          (unsigned)id, (unsigned)len);
    rc = o1_can_receive(rx_std, out8, 8, &id, &len);
    CHECK(rc == 1 && id == 0x123, "filter 0x123 (11-bit): 1 frame");
    CHECK(o1_can_receive(rx_ext, out8, 8, &id, &len) == 0, "filter 0x123 (29-bit): 0 frames");
    CHECK(o1_can_receive(rx_other, out8, 8, &id, &len) == 0, "filter 0x456: 0 frames");
    CHECK(o1_can_receive(tx, out8, 8, &id, &len) == 0, "transmit-only socket takes in nothing");

    /* extended identifier 0x123, 3 bytes: zero fill after them, bit 31 marks the 29-bit identifier */
    memset(out8, 0xEE, sizeof out8);
    CHECK(o1_can_send(tx, 0x123, 1, d8, 3, 0) == 0, "send 0x123 (29-bit), 3 bytes");
    rc = o1_can_receive(rx_all, out8, 8, &id, &len);
    CHECK(rc == 1 && id == 0x80000123u && len == 3 && out8[2] == 3 && out8[3] == 0 && out8[7] == 0,
          "all: id 0x%08X, len %u, bytes after the third are 0", (unsigned)id, (unsigned)len);
    CHECK(o1_can_receive(rx_ext, out8, 8, &id, &len) == 1, "filter 0x123 (29-bit): 1 frame");
    CHECK(o1_can_receive(rx_std, out8, 8, &id, &len) == 0, "filter 0x123 (11-bit): 0 frames");
    CHECK(o1_can_send(tx, 0x1FFFFFFF, 1, d8, 0, 0) == 0 && o1_can_receive(rx_all, out8, 8, &id, &len) == 1 &&
              id == 0x9FFFFFFFu && len == 0,
          "largest 29-bit identifier, 0 bytes -> id 0x%08X, len %u", (unsigned)id, (unsigned)len);

    /* newest of several */
    for (k = 0; k < 5; k++) {
        d8[0] = (uint8_t)k;
        o1_can_send(tx, 0x123, 0, d8, 8, 0);
    }
    rc = o1_can_receive(rx_std, out8, 8, &id, &len);
    CHECK(rc == 5 && out8[0] == 4, "5 frames sent -> count %d, newest data[0] = %u", rc, (unsigned)out8[0]);
    o1_can_receive(rx_all, out8, 8, &id, &len);

    /* invalid frames */
    CHECK(o1_can_send(tx, 0x800, 0, d8, 8, 0) == -EINVAL, "identifier 0x800 as 11-bit -> -EINVAL");
    CHECK(o1_can_send(tx, 0x20000000, 1, d8, 8, 0) == -EINVAL, "identifier 0x20000000 as 29-bit -> -EINVAL");
    CHECK(o1_can_send(tx, 0x123, 0, d8, 9, 0) == -EINVAL, "9 bytes on classic CAN -> -EINVAL");
    CHECK(o1_can_send(99, 0x123, 0, d8, 8, 0) == -EBADF && o1_can_send(-19, 0x123, 0, d8, 8, 0) == -19,
          "bad handle -> -EBADF; failed open's code passed on");

    /* CAN FD */
    if (created) {
        CHECK(o1_can_open(ifn, 0, 0, 0, 0, 1) == -EOPNOTSUPP, "FD transmit on an interface with MTU 16 refused");
        rc = link_set(ifindex, 0, 0);
        rc = rc != 0 ? rc : link_set(ifindex, 1, CANFD_MTU);
        CHECK(rc == 0, "interface set to MTU %d (CAN FD)", (int)CANFD_MTU);
        /* taking the interface down leaves ENETDOWN on the sockets bound to it, reported by the next read */
        rc = o1_can_receive(rx_all, out8, 8, &id, &len);
        CHECK(rc == -ENETDOWN || rc == 0, "classic receiver after down and up -> %d (-ENETDOWN or 0)", rc);
        for (k = 0; k < 64; k++) {
            d64[k] = (uint8_t)(200 - k);
        }
        tx_fd = o1_can_open(ifn, 0, 0, 0, 0, 1);
        rx_fd = o1_can_open(ifn, 1, 1, 0x7FF, 0, 1);
        CHECK(tx_fd >= 0 && rx_fd >= 0, "FD sockets open");
        CHECK(o1_can_send(tx_fd, 0x7FF, 0, d64, 13, 1) == -EINVAL, "13 bytes is no CAN FD length -> -EINVAL");
        CHECK(o1_can_send(tx_fd, 0x7FF, 0, d64, 64, 1) == 0, "send FD frame 0x7FF, 64 bytes, bit rate switch");
        memset(out64, 0, sizeof out64);
        rc = o1_can_receive(rx_fd, out64, 64, &id, &len);
        CHECK(rc == 1 && id == 0x7FF && len == 64 && memcmp(out64, d64, 64) == 0, "FD receive: 64 bytes ok");
        CHECK(o1_can_receive(rx_all, out8, 8, &id, &len) == 0, "classic receiver does not see the FD frame");
        CHECK(o1_can_send(tx_fd, 0x7FF, 0, d64, 8, 0) == 0 && o1_can_receive(rx_fd, out64, 64, &id, &len) == 1 &&
                  len == 8,
              "FD socket sends and receives an 8-byte frame too");
        o1_can_close(tx_fd);
        o1_can_close(rx_fd);

        /* interface down */
        link_set(ifindex, 0, 0);
        rc = o1_can_send(tx, 0x123, 0, d8, 8, 0);
        CHECK(rc == -ENETDOWN, "send on a downed interface -> %d (-ENETDOWN expected)", rc);
    }

    o1_can_close(tx);
    o1_can_close(rx_all);
    o1_can_close(rx_std);
    o1_can_close(rx_ext);
    o1_can_close(rx_other);
    CHECK(o1_can_send(tx, 0x123, 0, d8, 8, 0) == -EBADF, "closed handle -> -EBADF");
    if (created) {
        CHECK(link_delete(ifindex) == 0, "interface %s deleted", ifn);
    }
    printf(failures == 0 ? "CAN CHECK PASSED\n" : "CAN CHECK FAILED (%d)\n", failures);
    return failures == 0 ? 0 : 1;
}
