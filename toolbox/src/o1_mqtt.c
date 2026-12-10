/*
 * o1_mqtt.c - MQTT 3.1.1 client for the O1 Simulink blocks (see o1_mqtt.h).
 *
 * Blocks with the same host, port and client ID share one connection. Each connection has a network thread
 * (SCHED_OTHER, all signals blocked) that resolves the broker's name, connects without blocking, sends CONNECT,
 * SUBSCRIBE, the queued PUBLISH packets and PINGREQ, parses what the broker sends as a byte stream (any message size,
 * constant memory), and reconnects after 0.25 s, doubling to at most 4 s. The blocks' step functions only touch the
 * queues and buffers below, under the connection's mutex.
 *
 * Sessions are clean (CleanSession = 1, 3.1.2.4): after a reconnect the subscriptions are sent again, QoS 1 messages
 * not yet acknowledged are sent again with DUP set (3.3.1.1, 4.4), and QoS 0 messages still queued are dropped.
 * Messages offered while not connected are dropped (the step reports why). Will messages and QoS 2 are not used.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#if defined(__linux__)
#define _GNU_SOURCE
#endif
#include "o1_mqtt.h"

#include <string.h>

/* ---- topic names and filters (4.7); plain C, so on every host ---- */

int32_t o1_mqtt_topic_valid(const char *s, int32_t is_filter)
{
    size_t n, i;
    if (s == NULL) {
        return 0;
    }
    n = strlen(s);
    if (n == 0 || n > O1_MQTT_MAX_TOPIC) {
        return 0;
    }
    for (i = 0; i < n; i++) {
        unsigned char ch = (unsigned char)s[i];
        if (ch < 32 || ch > 126) {
            return 0;
        }
        if (ch == '+' || ch == '#') {
            /* names have no wildcards (4.7.1); in a filter a wildcard fills its level and # comes last */
            if (!is_filter || (i > 0 && s[i - 1] != '/') || (i + 1 < n && s[i + 1] != '/') ||
                (ch == '#' && i + 1 != n)) {
                return 0;
            }
        }
    }
    return 1;
}

int32_t o1_mqtt_topic_matches(const char *f, const char *t)
{
    if (f == NULL || t == NULL) {
        return 0;
    }
    if (t[0] == '$' && (f[0] == '+' || f[0] == '#')) {
        return 0; /* 4.7.2 */
    }
    for (;;) {
        if (*f == '#') {
            return 1; /* this level and all below (4.7.1.2) */
        }
        if (*f == '+') {
            while (*t != 0 && *t != '/') { /* any one level, also an empty one (4.7.1.3) */
                t++;
            }
            f++;
        } else {
            while (*f != 0 && *f != '/') {
                if (*f != *t) {
                    return 0;
                }
                f++;
                t++;
            }
            if (*t != 0 && *t != '/') {
                return 0;
            }
        }
        if (*f == 0) {
            return *t == 0;
        }
        if (*t == 0) {
            return strcmp(f, "/#") == 0; /* "a/#" also matches "a" (4.7.1.2) */
        }
        f++;
        t++;
    }
}

#if defined(__linux__) || defined(__APPLE__)

#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#define O1_MQTT_MAX_CONN 8 /* allocated when first used (about 150 KiB each) */
#define O1_MQTT_MAX_PUB 32
#define O1_MQTT_MAX_SUB 32
#define O1_MQTT_STR 256       /* host, client ID, user name and password: at most 255 bytes */
#define O1_MQTT_RESERVE 8192  /* send-buffer room kept free for control packets (PUBACK, SUBSCRIBE, PINGREQ) */
#define O1_MQTT_WBUF (O1_MQTT_MAX_PAYLOAD + O1_MQTT_MAX_TOPIC + 16 + 2 * O1_MQTT_RESERVE)
#define O1_MQTT_CHUNK 4096
#define O1_MQTT_CONNECT_TIMEOUT 3.0 /* s, TCP connect */
#define O1_MQTT_CONNACK_TIMEOUT 5.0 /* s, CONNECT to CONNACK */
#define O1_MQTT_BACKOFF_MIN 0.25
#define O1_MQTT_BACKOFF_MAX 4.0
#define O1_MQTT_FLUSH_TIME 1.0 /* s at close: send queued messages, wait for PUBACKs */
#define O1_MQTT_STOP_WAIT 3    /* s at close until the network thread has ended */

#if defined(MSG_NOSIGNAL)
#define O1_MQTT_SEND_FLAGS MSG_NOSIGNAL
#else
#define O1_MQTT_SEND_FLAGS 0 /* macOS without MSG_NOSIGNAL: SO_NOSIGPIPE on the socket */
#endif

/* control packet types (2.2.1) */
enum { T_CONNECT = 1, T_CONNACK = 2, T_PUBLISH = 3, T_PUBACK = 4, T_SUBSCRIBE = 8, T_SUBACK = 9, T_UNSUBACK = 11,
       T_PINGREQ = 12, T_PINGRESP = 13, T_DISCONNECT = 14 };
enum { PH_IDLE, PH_TCP, PH_CONNACK, PH_UP };    /* connection phase (network thread) */
enum { Q_FREE, Q_QUEUED, Q_INFLIGHT, Q_DONE };   /* publisher queue entry */
enum { S_NEED, S_WAIT, S_OK, S_REFUSED };        /* subscription */
enum { R_TYPE, R_LEN, R_SMALL, R_TOPICLEN, R_TOPIC, R_PID, R_PAYLOAD }; /* stream parser */

typedef struct {
    int used, closed, conn, qos, retain;
    char topic[O1_MQTT_MAX_TOPIC + 1];
    uint32_t topic_len, n;
    uint8_t *q; /* O1_MQTT_QUEUE x n bytes */
    uint8_t st[O1_MQTT_QUEUE], dup[O1_MQTT_QUEUE];
    uint16_t pid[O1_MQTT_QUEUE];
    uint32_t head, count; /* ring of entries, oldest first */
    uint32_t dropped;
} o1_mqtt_pub_t;

typedef struct {
    int used, closed, conn, qos, state;
    char filter[O1_MQTT_MAX_TOPIC + 1];
    uint32_t filter_len, n;
    uint16_t pid;
    uint8_t *latest; /* n bytes: the newest message, cut or zero-padded */
    int32_t latest_len;
    uint32_t received, seen;
} o1_mqtt_sub_t;

typedef struct {
    int used, users, leaked;
    /* settings */
    char host[O1_MQTT_STR], key_id[O1_MQTT_STR], id[O1_MQTT_STR], user[O1_MQTT_STR], pass[O1_MQTT_STR];
    int port, keepalive;
    /* shared with the blocks: under m */
    pthread_mutex_t m;
    pthread_cond_t done_cv;
    pthread_t th;
    int stop, exited, wake_pending;
    int32_t status;
    int pubs[O1_MQTT_MAX_PUB], npub, subs[O1_MQTT_MAX_SUB], nsub;
    int wake[2]; /* pipe: o1_mqtt_publish and close wake the network thread */
    /* network thread only */
    int fd, phase, naddr, ai, last_err, rr;
    struct sockaddr_storage addr[4];
    socklen_t addrlen[4];
    double t_phase, t_retry, backoff, t_tx, t_rx, t_ping;
    uint16_t next_pid;
    uint8_t wbuf[O1_MQTT_WBUF];
    size_t wlen, woff;
    int rs, rtype, rqos, rlenbytes;
    uint32_t rrem, rmult, rleft, rgot, topic_len, topic_got, payload_len, payload_got;
    uint16_t rpid;
    uint8_t small[16];
    char topic[O1_MQTT_MAX_TOPIC + 1];
    uint8_t payload[O1_MQTT_MAX_PAYLOAD];
    uint8_t chunk[O1_MQTT_CHUNK];
} o1_mqtt_conn_t;

static o1_mqtt_conn_t *o1_mqtt_conns[O1_MQTT_MAX_CONN];
static o1_mqtt_pub_t o1_mqtt_pubs[O1_MQTT_MAX_PUB];
static o1_mqtt_sub_t o1_mqtt_subs[O1_MQTT_MAX_SUB];

static double mono(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

static void note(const o1_mqtt_conn_t *c, const char *fmt, ...)
{
    va_list ap;
    char msg[512];
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    fprintf(stderr, "o1_mqtt: %s port %d: %s\n", c->host, c->port, msg);
}

static void wake_thread(o1_mqtt_conn_t *c)
{
    char b = 1;
    ssize_t r = write(c->wake[1], &b, 1); /* non-blocking pipe; a full pipe already wakes the thread */
    (void)r;
}

static size_t wroom(o1_mqtt_conn_t *c)
{
    if (c->woff > 0) {
        memmove(c->wbuf, c->wbuf + c->woff, c->wlen - c->woff);
        c->wlen -= c->woff;
        c->woff = 0;
    }
    return O1_MQTT_WBUF - c->wlen;
}

static void put8(o1_mqtt_conn_t *c, unsigned v)
{
    c->wbuf[c->wlen++] = (uint8_t)v;
}

static void put16(o1_mqtt_conn_t *c, unsigned v)
{
    put8(c, (v >> 8) & 0xFF);
    put8(c, v & 0xFF);
}

static void putbytes(o1_mqtt_conn_t *c, const void *p, size_t n)
{
    memcpy(c->wbuf + c->wlen, p, n);
    c->wlen += n;
}

static void putstr(o1_mqtt_conn_t *c, const char *s) /* UTF-8 string: 2-byte length, then the bytes (1.5.3) */
{
    size_t n = strlen(s);
    put16(c, (unsigned)n);
    putbytes(c, s, n);
}

static void puthdr(o1_mqtt_conn_t *c, unsigned b0, uint32_t rem) /* fixed header, Remaining Length (2.2.3) */
{
    put8(c, b0);
    do {
        unsigned d = rem % 128;
        rem /= 128;
        put8(c, rem > 0 ? d | 128 : d);
    } while (rem > 0);
}

static size_t pktsize(uint32_t rem)
{
    return 1 + (rem < 128 ? 1 : rem < 16384 ? 2 : rem < 2097152 ? 3 : 4) + rem;
}

/* ---- queues (all under c->m) ---- */

static void pop_done(o1_mqtt_pub_t *p)
{
    while (p->count > 0 && p->st[p->head] == Q_DONE) {
        p->st[p->head] = Q_FREE;
        p->head = (p->head + 1) % O1_MQTT_QUEUE;
        p->count--;
    }
}

static int pid_in_use(const o1_mqtt_conn_t *c, uint16_t id)
{
    int i;
    uint32_t k;
    for (i = 0; i < c->npub; i++) {
        const o1_mqtt_pub_t *p = &o1_mqtt_pubs[c->pubs[i]];
        for (k = 0; k < p->count; k++) {
            uint32_t j = (p->head + k) % O1_MQTT_QUEUE;
            if (p->pid[j] == id && p->st[j] != Q_DONE) {
                return 1;
            }
        }
    }
    for (i = 0; i < c->nsub; i++) {
        const o1_mqtt_sub_t *s = &o1_mqtt_subs[c->subs[i]];
        if (s->state == S_WAIT && s->pid == id) {
            return 1;
        }
    }
    return 0;
}

static uint16_t new_pid(o1_mqtt_conn_t *c) /* non-zero and not in use (2.3.1) */
{
    for (;;) {
        uint16_t id = c->next_pid++;
        if (c->next_pid == 0) {
            c->next_pid = 1;
        }
        if (id != 0 && !pid_in_use(c, id)) {
            return id;
        }
    }
}

/* ---- connection state (network thread) ---- */

static void set_status(o1_mqtt_conn_t *c, int32_t st, int requeue)
{
    int i;
    uint32_t k;
    pthread_mutex_lock(&c->m);
    c->status = st;
    if (requeue) {
        for (i = 0; i < c->nsub; i++) {
            o1_mqtt_subs[c->subs[i]].state = S_NEED;
        }
        for (i = 0; i < c->npub; i++) {
            o1_mqtt_pub_t *p = &o1_mqtt_pubs[c->pubs[i]];
            for (k = 0; k < p->count; k++) {
                uint32_t j = (p->head + k) % O1_MQTT_QUEUE;
                if (p->st[j] == Q_INFLIGHT) {
                    p->st[j] = Q_QUEUED; /* sent again with DUP after the reconnect */
                    p->dup[j] = 1;
                } else if (p->st[j] == Q_QUEUED && p->qos == 0) {
                    p->st[j] = Q_DONE;
                    p->dropped++;
                }
            }
            pop_done(p);
        }
    }
    pthread_mutex_unlock(&c->m);
}

/* Closes the socket and schedules the next attempt. Prints the reason when the status changes. */
static void conn_down(o1_mqtt_conn_t *c, int32_t st, const char *fmt, ...)
{
    double now = mono();
    int32_t old;
    char msg[400];
    va_list ap;
    va_start(ap, fmt);
    vsnprintf(msg, sizeof msg, fmt, ap);
    va_end(ap);
    if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    pthread_mutex_lock(&c->m);
    old = c->status;
    pthread_mutex_unlock(&c->m);
    set_status(c, st, c->phase == PH_UP);
    if (old != st) {
        note(c, "%s; retrying", msg);
    }
    c->phase = PH_IDLE;
    c->naddr = 0;
    c->wlen = c->woff = 0;
    c->rs = R_TYPE;
    c->t_ping = 0;
    c->t_retry = now + c->backoff;
    c->backoff = c->backoff * 2 > O1_MQTT_BACKOFF_MAX ? O1_MQTT_BACKOFF_MAX : c->backoff * 2;
}

static void tcp_up(o1_mqtt_conn_t *c, double now) /* TCP connected: send CONNECT (3.1) */
{
    int one = 1;
    uint32_t rem;
    unsigned flags = 0x02; /* CleanSession */
    setsockopt(c->fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof one);
    c->phase = PH_CONNACK;
    c->t_phase = now;
    c->rs = R_TYPE;
    c->wlen = c->woff = 0;
    rem = 10 + 2 + (uint32_t)strlen(c->id);
    if (c->user[0] != 0) {
        flags |= 0x80; /* 3.1.2.8 */
        rem += 2 + (uint32_t)strlen(c->user);
        if (c->pass[0] != 0) {
            flags |= 0x40; /* 3.1.2.9 */
            rem += 2 + (uint32_t)strlen(c->pass);
        }
    }
    puthdr(c, T_CONNECT << 4, rem);
    putstr(c, "MQTT"); /* protocol name and level 4 (3.1.2.1, 3.1.2.2) */
    put8(c, 4);
    put8(c, flags);
    put16(c, (unsigned)c->keepalive); /* 3.1.2.10 */
    putstr(c, c->id);
    if (flags & 0x80) {
        putstr(c, c->user);
    }
    if (flags & 0x40) {
        putstr(c, c->pass);
    }
}

static void conn_try(o1_mqtt_conn_t *c, double now)
{
    for (;;) {
        int fd, one = 1;
        if (c->naddr == 0) { /* resolve again on each round: the address of a name may change */
            struct addrinfo hints, *res = NULL, *r;
            char port[8];
            int rc;
            memset(&hints, 0, sizeof hints);
            hints.ai_family = AF_UNSPEC;
            hints.ai_socktype = SOCK_STREAM;
            snprintf(port, sizeof port, "%d", c->port);
            rc = getaddrinfo(c->host, port, &hints, &res);
            if (rc != 0) {
                conn_down(c, O1_MQTT_UNREACHABLE, "cannot resolve the name (%s)", gai_strerror(rc));
                return;
            }
            for (r = res; r != NULL && c->naddr < 4; r = r->ai_next) {
                if (r->ai_addrlen <= sizeof c->addr[0]) {
                    memcpy(&c->addr[c->naddr], r->ai_addr, r->ai_addrlen);
                    c->addrlen[c->naddr] = (socklen_t)r->ai_addrlen;
                    c->naddr++;
                }
            }
            freeaddrinfo(res);
            c->ai = 0;
            c->last_err = 0;
        }
        if (c->ai >= c->naddr) {
            conn_down(c, O1_MQTT_UNREACHABLE, "not reachable (%s)",
                      c->last_err ? strerror(c->last_err) : "no address");
            return;
        }
        fd = socket(c->addr[c->ai].ss_family, SOCK_STREAM, 0);
        if (fd < 0) {
            c->last_err = errno;
            c->ai++;
            continue;
        }
        fcntl(fd, F_SETFD, FD_CLOEXEC);
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK);
#if defined(SO_NOSIGPIPE)
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
#endif
        (void)one;
        c->fd = fd;
        if (connect(fd, (struct sockaddr *)&c->addr[c->ai], c->addrlen[c->ai]) == 0) {
            tcp_up(c, now);
            return;
        }
        if (errno == EINPROGRESS || errno == EINTR) {
            c->phase = PH_TCP;
            c->t_phase = now;
            return;
        }
        c->last_err = errno;
        close(fd);
        c->fd = -1;
        c->ai++;
    }
}

static void tcp_failed(o1_mqtt_conn_t *c, double now, int err) /* this address failed: try the next one */
{
    close(c->fd);
    c->fd = -1;
    c->phase = PH_IDLE;
    c->last_err = err;
    c->ai++;
    conn_try(c, now);
}

/* ---- sending (network thread) ---- */

static void flush_out(o1_mqtt_conn_t *c, double now)
{
    while (c->fd >= 0 && c->woff < c->wlen) {
        ssize_t r = send(c->fd, c->wbuf + c->woff, c->wlen - c->woff, O1_MQTT_SEND_FLAGS);
        if (r > 0) {
            c->woff += (size_t)r;
            c->t_tx = now;
        } else if (r < 0 && errno == EINTR) {
            continue;
        } else if (r < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
            break;
        } else {
            conn_down(c, O1_MQTT_LOST, "connection lost (%s)", r < 0 ? strerror(errno) : "send returned 0");
            return;
        }
    }
    if (c->woff == c->wlen) {
        c->woff = c->wlen = 0;
    }
}

static int put_publish(o1_mqtt_conn_t *c, o1_mqtt_pub_t *p, uint32_t j) /* 3.3; under c->m */
{
    uint32_t rem = 2 + p->topic_len + (p->qos ? 2u : 0u) + p->n;
    if (wroom(c) < pktsize(rem) + O1_MQTT_RESERVE) {
        return 0;
    }
    if (p->qos && p->pid[j] == 0) {
        p->pid[j] = new_pid(c);
    }
    puthdr(c, (T_PUBLISH << 4) | (p->dup[j] ? 0x08u : 0u) | ((unsigned)p->qos << 1) | (unsigned)p->retain, rem);
    put16(c, p->topic_len);
    putbytes(c, p->topic, p->topic_len);
    if (p->qos) {
        put16(c, p->pid[j]);
    }
    putbytes(c, p->q + (size_t)j * p->n, p->n);
    p->st[j] = p->qos ? Q_INFLIGHT : Q_DONE;
    pop_done(p);
    return 1;
}

static void fill(o1_mqtt_conn_t *c, double now) /* phase PH_UP: SUBSCRIBE, PUBLISH, PINGREQ */
{
    int i, more = 1;
    pthread_mutex_lock(&c->m);
    for (i = 0; i < c->nsub; i++) {
        o1_mqtt_sub_t *s = &o1_mqtt_subs[c->subs[i]];
        uint32_t rem = 2 + 2 + s->filter_len + 1;
        if (s->closed || s->state != S_NEED || wroom(c) < pktsize(rem)) {
            continue;
        }
        s->pid = new_pid(c);
        s->state = S_WAIT;
        puthdr(c, (T_SUBSCRIBE << 4) | 0x02, rem); /* reserved flags 0010 (3.8.1) */
        put16(c, s->pid);
        put16(c, s->filter_len);
        putbytes(c, s->filter, s->filter_len);
        put8(c, (unsigned)s->qos);
    }
    while (more) { /* one message per publisher per round, so that no block starves the others */
        more = 0;
        for (i = 0; i < c->npub; i++) {
            o1_mqtt_pub_t *p = &o1_mqtt_pubs[c->pubs[(c->rr + i) % c->npub]];
            uint32_t k;
            for (k = 0; k < p->count; k++) {
                uint32_t j = (p->head + k) % O1_MQTT_QUEUE;
                if (p->st[j] == Q_QUEUED) {
                    more |= put_publish(c, p, j);
                    break;
                }
            }
        }
        c->rr++;
    }
    pthread_mutex_unlock(&c->m);
    /* keep-alive (3.1.2.10): PINGREQ after 3/4 of it without sending or receiving */
    if (c->keepalive > 0 && c->t_ping == 0 &&
        (now - c->t_tx >= 0.75 * c->keepalive || now - c->t_rx >= 0.75 * c->keepalive) && wroom(c) >= 2) {
        puthdr(c, T_PINGREQ << 4, 0);
        c->t_ping = now;
    }
}

static int flushed(o1_mqtt_conn_t *c) /* nothing left to send or to be acknowledged */
{
    int i, empty = c->woff == c->wlen;
    pthread_mutex_lock(&c->m);
    for (i = 0; i < c->npub && empty; i++) {
        empty = o1_mqtt_pubs[c->pubs[i]].count == 0;
    }
    pthread_mutex_unlock(&c->m);
    return empty;
}

/* ---- receiving (network thread) ---- */

static void deliver(o1_mqtt_conn_t *c) /* a complete PUBLISH: copy to every matching subscriber, then PUBACK */
{
    int i;
    uint32_t kept = c->payload_got < O1_MQTT_MAX_PAYLOAD ? c->payload_got : O1_MQTT_MAX_PAYLOAD;
    if (c->topic_len <= O1_MQTT_MAX_TOPIC) {
        c->topic[c->topic_len] = 0;
        pthread_mutex_lock(&c->m);
        for (i = 0; i < c->nsub; i++) {
            o1_mqtt_sub_t *s = &o1_mqtt_subs[c->subs[i]];
            if (!s->closed && o1_mqtt_topic_matches(s->filter, c->topic)) {
                uint32_t m = kept < s->n ? kept : s->n;
                memcpy(s->latest, c->payload, m);
                memset(s->latest + m, 0, s->n - m);
                s->latest_len = c->payload_len > 0x7FFFFFFFu ? 0x7FFFFFFF : (int32_t)c->payload_len;
                s->received++;
            }
        }
        pthread_mutex_unlock(&c->m);
    }
    if (c->rqos == 1) { /* 3.3.4; room is kept by the read size limit */
        puthdr(c, T_PUBACK << 4, 2);
        put16(c, c->rpid);
    }
}

static const char *connack_text(int rc) /* 3.2.2.3 */
{
    switch (rc) {
    case 1: return "unacceptable protocol version";
    case 2: return "client identifier rejected";
    case 3: return "server unavailable";
    case 4: return "bad user name or password";
    case 5: return "not authorised";
    default: return "unknown code";
    }
}

/* A complete packet other than PUBLISH. Returns 0, -1 (protocol error) or 1 (connection closed here). */
static int handle_small(o1_mqtt_conn_t *c, double now)
{
    int i;
    uint16_t id = c->rgot >= 2 ? (uint16_t)((c->small[0] << 8) | c->small[1]) : 0;
    switch (c->rtype >> 4) {
    case T_CONNACK:
        if (c->phase != PH_CONNACK || c->rgot != 2) {
            return -1;
        }
        if (c->small[1] != 0) {
            conn_down(c, O1_MQTT_REFUSED, "the broker refused the connection (CONNACK %d: %s)", c->small[1],
                      connack_text(c->small[1]));
            return 1;
        }
        c->phase = PH_UP;
        c->backoff = O1_MQTT_BACKOFF_MIN;
        c->t_ping = 0;
        set_status(c, O1_MQTT_OK, 0);
        note(c, "connected as %s", c->id);
        return 0;
    case T_PUBACK: /* 3.4 */
        if (c->rgot != 2) {
            return -1;
        }
        pthread_mutex_lock(&c->m);
        for (i = 0; i < c->npub; i++) {
            o1_mqtt_pub_t *p = &o1_mqtt_pubs[c->pubs[i]];
            uint32_t k;
            for (k = 0; k < p->count; k++) {
                uint32_t j = (p->head + k) % O1_MQTT_QUEUE;
                if (p->st[j] == Q_INFLIGHT && p->pid[j] == id) {
                    p->st[j] = Q_DONE;
                }
            }
            pop_done(p);
        }
        pthread_mutex_unlock(&c->m);
        return 0;
    case T_SUBACK: /* 3.9: one return code, as each SUBSCRIBE has one filter */
        if (c->rgot < 3) {
            return -1;
        }
    {
        int refused = -1;
        pthread_mutex_lock(&c->m);
        for (i = 0; i < c->nsub; i++) {
            o1_mqtt_sub_t *s = &o1_mqtt_subs[c->subs[i]];
            if (s->state == S_WAIT && s->pid == id) {
                s->state = c->small[2] == 0x80 ? S_REFUSED : S_OK;
                if (s->state == S_REFUSED) {
                    refused = c->subs[i];
                }
            }
        }
        pthread_mutex_unlock(&c->m);
        if (refused >= 0) { /* filter is fixed while the block is open */
            note(c, "the broker refused the subscription to %s", o1_mqtt_subs[refused].filter);
        }
        return 0;
    }
    case T_UNSUBACK:
        return c->rgot == 2 ? 0 : -1;
    case T_PINGRESP:
        c->t_ping = 0;
        (void)now;
        return c->rgot == 0 ? 0 : -1;
    default:
        return -1;
    }
}

static int packet_start(o1_mqtt_conn_t *c, double now)
{
    int type = c->rtype >> 4, flags = c->rtype & 15;
    c->t_rx = now;
    if (c->phase == PH_CONNACK && type != T_CONNACK) {
        return -1; /* the first packet from the server is CONNACK (3.2) */
    }
    c->rleft = c->rrem;
    c->rgot = 0;
    if (type == T_PUBLISH) {
        c->rqos = (flags >> 1) & 3;
        if (c->rqos > 1 || c->rrem < 2) {
            return -1; /* never more than the QoS 1 asked for in SUBSCRIBE (3.8.4) */
        }
        c->rs = R_TOPICLEN;
        return 0;
    }
    if (flags != 0 || c->rrem > sizeof c->small) {
        return -1; /* 2.2.2 */
    }
    if (c->rleft == 0) {
        c->rs = R_TYPE;
        return handle_small(c, now);
    }
    c->rs = R_SMALL;
    return 0;
}

static void payload_start(o1_mqtt_conn_t *c)
{
    c->payload_len = c->rleft;
    c->payload_got = 0;
    if (c->rleft == 0) {
        deliver(c);
        c->rs = R_TYPE;
    } else {
        c->rs = R_PAYLOAD;
    }
}

/* Parses n received bytes. Returns 0, -1 (protocol error) or 1 (connection closed here). */
static int parse(o1_mqtt_conn_t *c, const uint8_t *b, size_t n, double now)
{
    size_t i = 0, k, keep;
    int rc;
    while (i < n) {
        switch (c->rs) {
        case R_TYPE:
            c->rtype = b[i++];
            c->rrem = 0;
            c->rmult = 1;
            c->rlenbytes = 0;
            c->rs = R_LEN;
            break;
        case R_LEN: /* 2.2.3 */
            c->rrem += (uint32_t)(b[i] & 127) * c->rmult;
            c->rmult *= 128;
            c->rlenbytes++;
            if (b[i++] & 128) {
                if (c->rlenbytes == 4) {
                    return -1;
                }
                break;
            }
            rc = packet_start(c, now);
            if (rc != 0) {
                return rc;
            }
            break;
        case R_SMALL:
            k = n - i < c->rleft ? n - i : c->rleft;
            memcpy(c->small + c->rgot, b + i, k);
            c->rgot += (uint32_t)k;
            c->rleft -= (uint32_t)k;
            i += k;
            if (c->rleft == 0) {
                c->rs = R_TYPE;
                rc = handle_small(c, now);
                if (rc != 0) {
                    return rc;
                }
            }
            break;
        case R_TOPICLEN:
        case R_PID:
            c->small[c->rgot++] = b[i++];
            c->rleft--;
            if (c->rgot == 2) {
                uint16_t v = (uint16_t)((c->small[0] << 8) | c->small[1]);
                if (c->rs == R_TOPICLEN) {
                    if (v == 0 || v + (c->rqos ? 2u : 0u) > c->rleft) {
                        return -1; /* 3.3.2.1, 4.7.3 */
                    }
                    c->topic_len = v;
                    c->topic_got = 0;
                    c->rs = R_TOPIC;
                } else {
                    if (v == 0) {
                        return -1;
                    }
                    c->rpid = v;
                    payload_start(c);
                }
            }
            break;
        case R_TOPIC:
            k = n - i < c->topic_len - c->topic_got ? n - i : c->topic_len - c->topic_got;
            keep = c->topic_got < O1_MQTT_MAX_TOPIC ? O1_MQTT_MAX_TOPIC - c->topic_got : 0;
            if (keep > 0) { /* a longer name matches no filter of these blocks: only counted */
                memcpy(c->topic + c->topic_got, b + i, k < keep ? k : keep);
            }
            c->topic_got += (uint32_t)k;
            c->rleft -= (uint32_t)k;
            i += k;
            if (c->topic_got == c->topic_len) {
                if (c->rqos) {
                    c->rgot = 0;
                    c->rs = R_PID;
                } else {
                    payload_start(c);
                }
            }
            break;
        case R_PAYLOAD:
            k = n - i < c->rleft ? n - i : c->rleft;
            keep = c->payload_got < O1_MQTT_MAX_PAYLOAD ? O1_MQTT_MAX_PAYLOAD - c->payload_got : 0;
            if (keep > 0) { /* bytes beyond the largest block size are skipped */
                memcpy(c->payload + c->payload_got, b + i, k < keep ? k : keep);
            }
            c->payload_got += (uint32_t)k;
            c->rleft -= (uint32_t)k;
            i += k;
            if (c->rleft == 0) {
                deliver(c);
                c->rs = R_TYPE;
            }
            break;
        default:
            return -1;
        }
    }
    return 0;
}

static void read_in(o1_mqtt_conn_t *c, double now)
{
    int round;
    for (round = 0; round < 16 && c->fd >= 0; round++) {
        /* a QoS 1 PUBLISH of 7 bytes or more brings a 4-byte PUBACK: read only what the send buffer can answer */
        size_t room = wroom(c), want;
        ssize_t r;
        int rc;
        if (room < 128) {
            return;
        }
        want = (room - 64) * 7 / 4;
        if (want > O1_MQTT_CHUNK) {
            want = O1_MQTT_CHUNK;
        }
        r = recv(c->fd, c->chunk, want, 0);
        if (r == 0) {
            conn_down(c, O1_MQTT_LOST, "connection closed by the broker");
            return;
        }
        if (r < 0) {
            if (errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR) {
                conn_down(c, O1_MQTT_LOST, "connection lost (%s)", strerror(errno));
            }
            return;
        }
        rc = parse(c, c->chunk, (size_t)r, now);
        if (rc < 0) {
            conn_down(c, O1_MQTT_LOST, "protocol error in a packet from the broker");
            return;
        }
        if (rc > 0 || (size_t)r < want) {
            return;
        }
    }
}

/* ---- network thread ---- */

static void disconnect(o1_mqtt_conn_t *c) /* 3.14, then let the broker close first so that no data is lost */
{
    double t0 = mono();
    struct pollfd pf;
    if (wroom(c) >= 2) {
        puthdr(c, T_DISCONNECT << 4, 0);
    }
    while (c->fd >= 0 && c->woff < c->wlen && mono() - t0 < 0.2) {
        flush_out(c, mono());
        pf.fd = c->fd;
        pf.events = POLLOUT;
        if (c->fd >= 0 && c->woff < c->wlen) {
            poll(&pf, 1, 20);
        }
    }
    if (c->fd < 0) {
        return;
    }
    shutdown(c->fd, SHUT_WR);
    while (mono() - t0 < 0.5) {
        ssize_t r;
        pf.fd = c->fd;
        pf.events = POLLIN;
        if (poll(&pf, 1, 20) <= 0) {
            continue;
        }
        r = recv(c->fd, c->chunk, sizeof c->chunk, 0);
        if (r == 0 || (r < 0 && errno != EAGAIN && errno != EINTR)) {
            break;
        }
    }
    close(c->fd);
    c->fd = -1;
}

static void *conn_main(void *arg)
{
    o1_mqtt_conn_t *c = (o1_mqtt_conn_t *)arg;
    int stopping = 0;
    double flush_until = 0;
    for (;;) {
        struct pollfd pf[2];
        int nfd = 1, timeout_ms, stop;
        double now = mono(), due = now + 1.0;
        char drain[64];

        pthread_mutex_lock(&c->m);
        stop = c->stop;
        pthread_mutex_unlock(&c->m);
        if (stop && !stopping) {
            stopping = 1;
            flush_until = now + O1_MQTT_FLUSH_TIME;
        }
        if (stopping && (c->phase != PH_UP || now >= flush_until || flushed(c))) {
            break;
        }
        if (c->phase == PH_IDLE && !stopping && now >= c->t_retry) {
            conn_try(c, now);
        }
        if (c->phase == PH_TCP && now - c->t_phase > O1_MQTT_CONNECT_TIMEOUT) {
            tcp_failed(c, now, ETIMEDOUT);
        } else if (c->phase == PH_CONNACK && now - c->t_phase > O1_MQTT_CONNACK_TIMEOUT) {
            conn_down(c, O1_MQTT_UNREACHABLE, "no CONNACK within %.0f s", O1_MQTT_CONNACK_TIMEOUT);
        } else if (c->phase == PH_UP && c->keepalive > 0 && c->t_ping > 0 && now - c->t_ping > c->keepalive) {
            conn_down(c, O1_MQTT_LOST, "no PINGRESP within the keep-alive time (%d s)", c->keepalive);
        }
        if (c->phase == PH_UP) {
            fill(c, now);
        }
        if (c->phase >= PH_CONNACK && c->woff < c->wlen) {
            flush_out(c, now);
        }

        pf[0].fd = c->wake[0];
        pf[0].events = POLLIN;
        pf[0].revents = 0;
        if (c->fd >= 0) {
            pf[1].fd = c->fd;
            pf[1].revents = 0;
            pf[1].events = 0;
            if (c->phase == PH_TCP) {
                pf[1].events = POLLOUT;
            } else {
                if (O1_MQTT_WBUF - (c->wlen - c->woff) >= 128) {
                    pf[1].events |= POLLIN;
                }
                if (c->woff < c->wlen) {
                    pf[1].events |= POLLOUT;
                }
            }
            nfd = 2;
        }
        if (c->phase == PH_IDLE && !stopping) {
            due = c->t_retry;
        } else if (c->phase == PH_TCP) {
            due = c->t_phase + O1_MQTT_CONNECT_TIMEOUT;
        } else if (c->phase == PH_CONNACK) {
            due = c->t_phase + O1_MQTT_CONNACK_TIMEOUT;
        } else if (c->phase == PH_UP && c->keepalive > 0) {
            due = c->t_ping > 0 ? c->t_ping + c->keepalive
                                : (c->t_tx < c->t_rx ? c->t_tx : c->t_rx) + 0.75 * c->keepalive;
        }
        if (stopping && flush_until < due) {
            due = flush_until;
        }
        timeout_ms = due <= now ? 0 : due - now > 1.0 ? 1000 : (int)((due - now) * 1000.0) + 1;
        if (poll(pf, (nfds_t)nfd, timeout_ms) <= 0) {
            continue;
        }
        if (pf[0].revents & POLLIN) {
            while (read(c->wake[0], drain, sizeof drain) > 0) {
            }
            pthread_mutex_lock(&c->m);
            c->wake_pending = 0;
            pthread_mutex_unlock(&c->m);
        }
        if (nfd == 2 && pf[1].revents != 0 && c->fd == pf[1].fd) {
            now = mono();
            if (c->phase == PH_TCP) {
                int err = 0;
                socklen_t len = sizeof err;
                getsockopt(c->fd, SOL_SOCKET, SO_ERROR, &err, &len);
                if (err == 0 && !(pf[1].revents & (POLLERR | POLLHUP))) {
                    tcp_up(c, now);
                } else {
                    tcp_failed(c, now, err ? err : ECONNREFUSED);
                }
            } else {
                if (pf[1].revents & (POLLIN | POLLHUP | POLLERR)) {
                    read_in(c, now);
                }
                if (c->fd >= 0 && (pf[1].revents & POLLOUT)) {
                    flush_out(c, now);
                }
            }
        }
    }
    if (c->phase == PH_UP) {
        disconnect(c);
    } else if (c->fd >= 0) {
        close(c->fd);
        c->fd = -1;
    }
    pthread_mutex_lock(&c->m);
    c->exited = 1;
    pthread_cond_broadcast(&c->done_cv);
    pthread_mutex_unlock(&c->m);
    return NULL;
}

/* ---- opening and closing (model initialize and terminate) ---- */

static int text_ok(const char *s, int may_be_empty) /* printable ASCII, at most O1_MQTT_STR - 1 bytes */
{
    size_t i, n;
    if (s == NULL) {
        return 0;
    }
    n = strlen(s);
    if (n >= O1_MQTT_STR || (n == 0 && !may_be_empty)) {
        return 0;
    }
    for (i = 0; i < n; i++) {
        if ((unsigned char)s[i] < 32 || (unsigned char)s[i] > 126) {
            return 0;
        }
    }
    return 1;
}

static void make_id(char *out, size_t size) /* "o1" + hostname letters and digits + pid: 1..23 of 0-9a-zA-Z */
{
    char h[64];
    size_t i, k = 2;
    memset(h, 0, sizeof h);
    gethostname(h, sizeof h - 1);
    snprintf(out, size, "o1");
    for (i = 0; h[i] != 0 && k < 12; i++) {
        char ch = h[i];
        if ((ch >= '0' && ch <= '9') || (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z')) {
            out[k++] = ch;
        }
    }
    snprintf(out + k, size - k, "%ld", (long)getpid() % 10000000L);
}

static int conn_acquire(const char *host, int32_t port, const char *client_id, int32_t keepalive,
                        const char *user, const char *pass)
{
    int i, rc;
    o1_mqtt_conn_t *c;
    pthread_mutexattr_t ma;
    pthread_attr_t a;
    sigset_t all, old;
    const char *why = NULL;
    if (!text_ok(host, 0) || strchr(host, ' ') != NULL) {
        why = "broker address: 1 to 255 printable characters without spaces";
    } else if (port < 1 || port > 65535) {
        why = "broker port: 1 to 65535";
    } else if (!text_ok(client_id, 1)) {
        why = "client ID: at most 255 printable characters";
    } else if (keepalive < 0 || keepalive > 65535) {
        why = "keep-alive: 0 to 65535 s";
    } else if (!text_ok(user, 1) || !text_ok(pass, 1)) {
        why = "user name and password: at most 255 printable characters each";
    } else if (user[0] == 0 && pass[0] != 0) {
        why = "a password needs a user name (3.1.2.9)";
    }
    if (why != NULL) {
        fprintf(stderr, "o1_mqtt: invalid broker settings: %s\n", why);
        return O1_MQTT_BAD_SETTINGS;
    }
    for (i = 0; i < O1_MQTT_MAX_CONN; i++) {
        c = o1_mqtt_conns[i];
        if (c != NULL && c->used && !c->leaked && c->users > 0 && c->port == port && strcmp(c->host, host) == 0 &&
            strcmp(c->key_id, client_id) == 0) {
            if (c->keepalive != keepalive || strcmp(c->user, user) != 0 || strcmp(c->pass, pass) != 0) {
                fprintf(stderr, "o1_mqtt: blocks on %s port %d with client ID \"%s\" share one connection and "
                                "need the same keep-alive, user name and password\n", host, (int)port, client_id);
                return O1_MQTT_BAD_SETTINGS;
            }
            c->users++;
            return i;
        }
    }
    for (i = 0; i < O1_MQTT_MAX_CONN && o1_mqtt_conns[i] != NULL; i++) {
    }
    if (i == O1_MQTT_MAX_CONN) {
        fprintf(stderr, "o1_mqtt: at most %d broker connections (different address, port or client ID)\n",
                O1_MQTT_MAX_CONN);
        return O1_MQTT_BAD_SETTINGS;
    }
    c = (o1_mqtt_conn_t *)calloc(1, sizeof *c);
    if (c == NULL) {
        fprintf(stderr, "o1_mqtt: out of memory\n");
        return O1_MQTT_BAD_SETTINGS;
    }
    snprintf(c->host, sizeof c->host, "%s", host);
    snprintf(c->key_id, sizeof c->key_id, "%s", client_id);
    snprintf(c->user, sizeof c->user, "%s", user);
    snprintf(c->pass, sizeof c->pass, "%s", pass);
    if (client_id[0] != 0) {
        snprintf(c->id, sizeof c->id, "%s", client_id);
    } else {
        make_id(c->id, sizeof c->id);
    }
    c->port = port;
    c->keepalive = keepalive;
    c->status = O1_MQTT_CONNECTING;
    c->fd = -1;
    c->phase = PH_IDLE;
    c->backoff = O1_MQTT_BACKOFF_MIN;
    c->next_pid = 1;
    c->t_tx = c->t_rx = mono();
    if (pipe(c->wake) != 0) {
        fprintf(stderr, "o1_mqtt: pipe failed (%s)\n", strerror(errno));
        free(c);
        return O1_MQTT_BAD_SETTINGS;
    }
    fcntl(c->wake[0], F_SETFL, fcntl(c->wake[0], F_GETFL) | O_NONBLOCK);
    fcntl(c->wake[1], F_SETFL, fcntl(c->wake[1], F_GETFL) | O_NONBLOCK);
    fcntl(c->wake[0], F_SETFD, FD_CLOEXEC);
    fcntl(c->wake[1], F_SETFD, FD_CLOEXEC);
    pthread_mutexattr_init(&ma);
    pthread_mutexattr_setprotocol(&ma, PTHREAD_PRIO_INHERIT); /* a real-time step never waits behind a low thread */
    pthread_mutex_init(&c->m, &ma);
    pthread_mutexattr_destroy(&ma);
    pthread_cond_init(&c->done_cv, NULL);
    /* normal priority set explicitly (never the real-time policy of the caller), small stack, no signals */
    pthread_attr_init(&a);
    pthread_attr_setstacksize(&a, 512 * 1024);
#if defined(__linux__)
    {
        struct sched_param sp;
        memset(&sp, 0, sizeof sp);
        pthread_attr_setinheritsched(&a, PTHREAD_EXPLICIT_SCHED);
        pthread_attr_setschedpolicy(&a, SCHED_OTHER);
        pthread_attr_setschedparam(&a, &sp);
    }
#endif
    sigfillset(&all);
    pthread_sigmask(SIG_SETMASK, &all, &old);
    rc = pthread_create(&c->th, &a, conn_main, c);
    pthread_sigmask(SIG_SETMASK, &old, NULL);
    pthread_attr_destroy(&a);
    if (rc != 0) {
        fprintf(stderr, "o1_mqtt: cannot start the network thread (%s)\n", strerror(rc));
        close(c->wake[0]);
        close(c->wake[1]);
        pthread_mutex_destroy(&c->m);
        pthread_cond_destroy(&c->done_cv);
        free(c);
        return O1_MQTT_BAD_SETTINGS;
    }
    c->used = 1;
    c->users = 1;
    o1_mqtt_conns[i] = c;
    return i;
}

static void conn_release(int ci)
{
    o1_mqtt_conn_t *c = o1_mqtt_conns[ci];
    struct timespec dl;
    int i, exited = 0, rc = 0;
    if (--c->users > 0) {
        return;
    }
    pthread_mutex_lock(&c->m);
    c->stop = 1;
    pthread_mutex_unlock(&c->m);
    wake_thread(c);
    clock_gettime(CLOCK_REALTIME, &dl);
    dl.tv_sec += O1_MQTT_STOP_WAIT;
    pthread_mutex_lock(&c->m);
    while (!c->exited && rc != ETIMEDOUT) {
        rc = pthread_cond_timedwait(&c->done_cv, &c->m, &dl);
    }
    exited = c->exited;
    pthread_mutex_unlock(&c->m);
    if (!exited) { /* e.g. stuck in a name lookup: leave it; the program is ending */
        note(c, "the network thread did not end within %d s; left running", O1_MQTT_STOP_WAIT);
        pthread_detach(c->th);
        c->leaked = 1;
        return;
    }
    pthread_join(c->th, NULL);
    close(c->wake[0]);
    close(c->wake[1]);
    pthread_mutex_destroy(&c->m);
    pthread_cond_destroy(&c->done_cv);
    for (i = 0; i < c->npub; i++) {
        o1_mqtt_pub_t *p = &o1_mqtt_pubs[c->pubs[i]];
        free(p->q);
        memset(p, 0, sizeof *p);
    }
    for (i = 0; i < c->nsub; i++) {
        o1_mqtt_sub_t *s = &o1_mqtt_subs[c->subs[i]];
        free(s->latest);
        memset(s, 0, sizeof *s);
    }
    free(c);
    o1_mqtt_conns[ci] = NULL;
}

static o1_mqtt_pub_t *pub_get(int32_t h)
{
    return (h >= 0 && h < O1_MQTT_MAX_PUB && o1_mqtt_pubs[h].used && !o1_mqtt_pubs[h].closed) ? &o1_mqtt_pubs[h]
                                                                                                : NULL;
}

static o1_mqtt_sub_t *sub_get(int32_t h)
{
    return (h >= 0 && h < O1_MQTT_MAX_SUB && o1_mqtt_subs[h].used && !o1_mqtt_subs[h].closed) ? &o1_mqtt_subs[h]
                                                                                                : NULL;
}

int32_t o1_mqtt_publisher_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                               const char *username, const char *password, const char *topic, int32_t qos,
                               int32_t retain, uint32_t nbytes)
{
    int h, ci;
    uint8_t *q;
    o1_mqtt_pub_t *p;
    o1_mqtt_conn_t *c;
    if (!o1_mqtt_topic_valid(topic, 0) || qos < 0 || qos > 1 || retain < 0 || retain > 1 || nbytes < 1 ||
        nbytes > O1_MQTT_MAX_PAYLOAD) {
        fprintf(stderr, "o1_mqtt: invalid publish settings (topic \"%s\", QoS %d, retain %d, %u bytes)\n",
                topic ? topic : "", (int)qos, (int)retain, (unsigned)nbytes);
        return O1_MQTT_BAD_SETTINGS;
    }
    for (h = 0; h < O1_MQTT_MAX_PUB && o1_mqtt_pubs[h].used; h++) {
    }
    if (h == O1_MQTT_MAX_PUB) {
        fprintf(stderr, "o1_mqtt: at most %d MQTT Publish blocks\n", O1_MQTT_MAX_PUB);
        return O1_MQTT_BAD_SETTINGS;
    }
    q = (uint8_t *)calloc(O1_MQTT_QUEUE, nbytes);
    if (q == NULL) {
        return O1_MQTT_BAD_SETTINGS;
    }
    ci = conn_acquire(host, port, client_id, keepalive_s, username, password);
    if (ci < 0) {
        free(q);
        return ci;
    }
    p = &o1_mqtt_pubs[h];
    memset(p, 0, sizeof *p);
    snprintf(p->topic, sizeof p->topic, "%s", topic);
    p->topic_len = (uint32_t)strlen(topic);
    p->qos = qos;
    p->retain = retain;
    p->n = nbytes;
    p->q = q;
    p->conn = ci;
    p->used = 1;
    c = o1_mqtt_conns[ci];
    pthread_mutex_lock(&c->m);
    c->pubs[c->npub++] = h;
    pthread_mutex_unlock(&c->m);
    return h;
}

int32_t o1_mqtt_publish(int32_t handle, const void *data, uint32_t nbytes)
{
    o1_mqtt_pub_t *p = pub_get(handle);
    o1_mqtt_conn_t *c;
    int32_t st;
    int wake = 0;
    if (p == NULL) {
        return handle < 0 ? handle : O1_MQTT_BAD_SETTINGS;
    }
    if (data == NULL || nbytes != p->n) {
        return O1_MQTT_BAD_SETTINGS;
    }
    c = o1_mqtt_conns[p->conn];
    pthread_mutex_lock(&c->m);
    st = c->status;
    if (st == O1_MQTT_OK) {
        if (p->count >= O1_MQTT_QUEUE) {
            st = O1_MQTT_QUEUE_FULL;
        } else {
            uint32_t j = (p->head + p->count) % O1_MQTT_QUEUE;
            memcpy(p->q + (size_t)j * p->n, data, p->n);
            p->st[j] = Q_QUEUED;
            p->dup[j] = 0;
            p->pid[j] = 0;
            p->count++;
            if (!c->wake_pending) {
                c->wake_pending = 1;
                wake = 1;
            }
        }
    }
    if (st != O1_MQTT_OK) {
        p->dropped++;
    }
    pthread_mutex_unlock(&c->m);
    if (wake) {
        wake_thread(c);
    }
    return st;
}

uint32_t o1_mqtt_dropped(int32_t handle)
{
    o1_mqtt_pub_t *p = pub_get(handle);
    uint32_t n;
    if (p == NULL) {
        return 0;
    }
    pthread_mutex_lock(&o1_mqtt_conns[p->conn]->m);
    n = p->dropped;
    pthread_mutex_unlock(&o1_mqtt_conns[p->conn]->m);
    return n;
}

int32_t o1_mqtt_subscriber_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                                const char *username, const char *password, const char *filter, int32_t qos,
                                uint32_t nbytes)
{
    int h, ci;
    uint8_t *buf;
    o1_mqtt_sub_t *s;
    o1_mqtt_conn_t *c;
    if (!o1_mqtt_topic_valid(filter, 1) || qos < 0 || qos > 1 || nbytes < 1 || nbytes > O1_MQTT_MAX_PAYLOAD) {
        fprintf(stderr, "o1_mqtt: invalid subscribe settings (topic filter \"%s\", QoS %d, %u bytes)\n",
                filter ? filter : "", (int)qos, (unsigned)nbytes);
        return O1_MQTT_BAD_SETTINGS;
    }
    for (h = 0; h < O1_MQTT_MAX_SUB && o1_mqtt_subs[h].used; h++) {
    }
    if (h == O1_MQTT_MAX_SUB) {
        fprintf(stderr, "o1_mqtt: at most %d MQTT Subscribe blocks\n", O1_MQTT_MAX_SUB);
        return O1_MQTT_BAD_SETTINGS;
    }
    buf = (uint8_t *)calloc(1, nbytes);
    if (buf == NULL) {
        return O1_MQTT_BAD_SETTINGS;
    }
    ci = conn_acquire(host, port, client_id, keepalive_s, username, password);
    if (ci < 0) {
        free(buf);
        return ci;
    }
    s = &o1_mqtt_subs[h];
    memset(s, 0, sizeof *s);
    snprintf(s->filter, sizeof s->filter, "%s", filter);
    s->filter_len = (uint32_t)strlen(filter);
    s->qos = qos;
    s->n = nbytes;
    s->latest = buf;
    s->state = S_NEED;
    s->conn = ci;
    s->used = 1;
    c = o1_mqtt_conns[ci];
    pthread_mutex_lock(&c->m);
    c->subs[c->nsub++] = h;
    pthread_mutex_unlock(&c->m);
    wake_thread(c); /* already connected: subscribe now */
    return h;
}

int32_t o1_mqtt_receive(int32_t handle, void *data, uint32_t nbytes, int32_t *length, int32_t *count)
{
    o1_mqtt_sub_t *s = sub_get(handle);
    o1_mqtt_conn_t *c;
    uint32_t n;
    int32_t st;
    if (count != NULL) {
        *count = 0;
    }
    if (s == NULL) {
        return handle < 0 ? handle : O1_MQTT_BAD_SETTINGS;
    }
    if (data == NULL || nbytes != s->n) {
        return O1_MQTT_BAD_SETTINGS;
    }
    c = o1_mqtt_conns[s->conn];
    pthread_mutex_lock(&c->m);
    n = s->received - s->seen;
    if (n > 0) {
        memcpy(data, s->latest, s->n);
        if (length != NULL) {
            *length = s->latest_len;
        }
        s->seen = s->received;
    }
    st = c->status;
    if (st == O1_MQTT_OK) {
        st = s->state == S_OK ? O1_MQTT_OK : s->state == S_REFUSED ? O1_MQTT_SUB_REFUSED : O1_MQTT_CONNECTING;
    }
    pthread_mutex_unlock(&c->m);
    if (count != NULL) {
        *count = n > 0x7FFFFFFFu ? 0x7FFFFFFF : (int32_t)n;
    }
    return st;
}

void o1_mqtt_publisher_close(int32_t handle)
{
    o1_mqtt_pub_t *p = pub_get(handle);
    if (p != NULL) {
        o1_mqtt_conn_t *c = o1_mqtt_conns[p->conn];
        pthread_mutex_lock(&c->m);
        p->closed = 1; /* its queued messages are still sent */
        pthread_mutex_unlock(&c->m);
        conn_release(p->conn);
    }
}

void o1_mqtt_subscriber_close(int32_t handle)
{
    o1_mqtt_sub_t *s = sub_get(handle);
    if (s != NULL) {
        o1_mqtt_conn_t *c = o1_mqtt_conns[s->conn];
        pthread_mutex_lock(&c->m);
        s->closed = 1;
        pthread_mutex_unlock(&c->m);
        conn_release(s->conn);
    }
}

#else /* neither Linux nor macOS: stubs, so that host builds of a model with these blocks still link */

int32_t o1_mqtt_publisher_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                               const char *username, const char *password, const char *topic, int32_t qos,
                               int32_t retain, uint32_t nbytes)
{
    (void)host; (void)port; (void)client_id; (void)keepalive_s; (void)username; (void)password; (void)topic;
    (void)qos; (void)retain; (void)nbytes;
    return O1_MQTT_NO_DRIVER;
}

int32_t o1_mqtt_publish(int32_t handle, const void *data, uint32_t nbytes)
{
    (void)data; (void)nbytes;
    return handle < 0 ? handle : O1_MQTT_NO_DRIVER;
}

uint32_t o1_mqtt_dropped(int32_t handle)
{
    (void)handle;
    return 0;
}

int32_t o1_mqtt_subscriber_open(const char *host, int32_t port, const char *client_id, int32_t keepalive_s,
                                const char *username, const char *password, const char *filter, int32_t qos,
                                uint32_t nbytes)
{
    (void)host; (void)port; (void)client_id; (void)keepalive_s; (void)username; (void)password; (void)filter;
    (void)qos; (void)nbytes;
    return O1_MQTT_NO_DRIVER;
}

int32_t o1_mqtt_receive(int32_t handle, void *data, uint32_t nbytes, int32_t *length, int32_t *count)
{
    (void)data; (void)nbytes; (void)length;
    if (count != NULL) {
        *count = 0;
    }
    return handle < 0 ? handle : O1_MQTT_NO_DRIVER;
}

void o1_mqtt_publisher_close(int32_t handle)
{
    (void)handle;
}

void o1_mqtt_subscriber_close(int32_t handle)
{
    (void)handle;
}

#endif
