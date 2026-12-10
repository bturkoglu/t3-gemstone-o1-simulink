/* uses: o1_mqtt.c arg=dir
 * mqtt_check.c - test of toolbox/src/o1_mqtt.c against tests/py/mqtt_test_broker.py on 127.0.0.1; no board, Linux or
 * macOS, needs python3 (skipped without it). Build and run from tests/c:
 *   cc -std=gnu11 -Wall -Wextra -I ../../toolbox/src mqtt_check.c ../../toolbox/src/o1_mqtt.c -o mqtt_check
 *   ./mqtt_check <empty folder for the broker logs>
 * The broker writes one line per packet it receives, so the checks also see what went over the wire, and it closes a
 * client on any packet that breaks MQTT 3.1.1 (no ERROR line may appear). Free TCP ports in 25200-25299.
 * Checks: topic rules and matching (examples of spec 4.7), invalid settings, blocks sharing one connection, round
 * trip, zero-padding and truncation with the length output, newest message and count, wildcards, QoS 1 both ways,
 * 65536- and 200000-byte messages, a topic longer than the driver keeps, retained message, user name and password,
 * keep-alive PINGREQ, loss of a frozen broker, broker stopped and started again (reconnect, subscriptions sent
 * again), QoS 1 messages sent again with DUP, full queue, broker not running, clean DISCONNECT at close, and the
 * longest publish or receive call (they must never wait for the network).
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.
 */
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <signal.h>
#include <stdarg.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "o1_mqtt.h"

static int failures = 0;
static double max_call = 0;
static const char *dir = ".";
static char script[4096];
static int nlog = 0;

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
        fflush(stdout);                                                                                               \
    } while (0)

static double now(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

static void msleep(int ms)
{
    struct timespec t = {ms / 1000, (long)(ms % 1000) * 1000000L};
    nanosleep(&t, NULL);
}

/* ---- timed calls of the step functions ---- */

static int32_t pub(int32_t h, const void *d, uint32_t n)
{
    double t0 = now();
    int32_t st = o1_mqtt_publish(h, d, n);
    double dt = now() - t0;
    if (dt > max_call) max_call = dt;
    return st;
}

static int32_t rcv(int32_t h, void *d, uint32_t n, int32_t *len, int32_t *cnt)
{
    double t0 = now();
    int32_t st = o1_mqtt_receive(h, d, n, len, cnt);
    double dt = now() - t0;
    if (dt > max_call) max_call = dt;
    return st;
}

/* receive until the status is want or timeout; returns the last status. Messages read here are dropped. */
static int32_t wait_status(int32_t h, uint32_t n, int32_t want, double timeout)
{
    static uint8_t buf[O1_MQTT_MAX_PAYLOAD];
    int32_t st = -100, len = 0, cnt;
    double t0 = now();
    while (now() - t0 < timeout) {
        st = rcv(h, buf, n, &len, &cnt);
        if (st == want) break;
        msleep(2);
    }
    return st;
}

/* receive until at least `want` messages have arrived in total or timeout; returns the total count */
static int32_t wait_count(int32_t h, void *d, uint32_t n, int32_t *len, int32_t want, double timeout)
{
    int32_t total = 0, cnt;
    double t0 = now();
    while (now() - t0 < timeout) {
        rcv(h, d, n, len, &cnt);
        total += cnt;
        if (total >= want) break;
        msleep(2);
    }
    return total;
}

/* ---- broker process and its log ---- */

static char *slurp(const char *path)
{
    FILE *f = fopen(path, "rb");
    char *s;
    long n;
    if (f == NULL) return NULL;
    fseek(f, 0, SEEK_END);
    n = ftell(f);
    fseek(f, 0, SEEK_SET);
    s = (char *)malloc((size_t)n + 1);
    if (s == NULL) { fclose(f); return NULL; }
    n = (long)fread(s, 1, (size_t)n, f);
    s[n] = 0;
    fclose(f);
    return s;
}

/* number of log lines that contain every one of the given words (NULL-terminated list) */
static int lines(const char *path, ...)
{
    const char *words[8];
    int nw = 0, count = 0;
    va_list ap;
    char *s = slurp(path), *line, *save = NULL;
    va_start(ap, path);
    while (nw < 8 && (words[nw] = va_arg(ap, const char *)) != NULL) nw++;
    va_end(ap);
    if (s == NULL) return 0;
    for (line = strtok_r(s, "\n", &save); line != NULL; line = strtok_r(NULL, "\n", &save)) {
        int i, all = 1;
        for (i = 0; i < nw && all; i++) all = strstr(line, words[i]) != NULL;
        count += all;
    }
    free(s);
    return count;
}

static int wait_lines(int n, double timeout, const char *path, const char *w1, const char *w2, const char *w3)
{
    double t0 = now();
    int c = 0;
    while (now() - t0 < timeout) {
        c = lines(path, w1, w2, w3, (const char *)NULL);
        if (c >= n) break;
        msleep(10);
    }
    return c;
}

/* starts the broker; port 0 = first free one in 25200-25299. Returns its pid (-77: no python3), sets *port and log */
static pid_t broker_start(int port, int *port_out, char *log, size_t logsize, const char *opt1, const char *opt2,
                          const char *opt3)
{
    char portarg[32];
    const char *argv[16];
    int k = 0, st;
    pid_t pid;
    double t0;
    snprintf(log, logsize, "%s/broker%d.log", dir, ++nlog);
    snprintf(portarg, sizeof portarg, "%d", port);
    argv[k++] = "python3";
    argv[k++] = script;
    argv[k++] = "--log";
    argv[k++] = log;
    argv[k++] = port ? "--port" : "--port-range";
    argv[k++] = port ? portarg : "25200-25299";
    if (opt1) argv[k++] = opt1;
    if (opt2) argv[k++] = opt2;
    if (opt3) argv[k++] = opt3;
    argv[k] = NULL;
    pid = fork();
    if (pid == 0) {
        int fd = open("/dev/null", O_RDWR);
        if (fd >= 0) { dup2(fd, 0); dup2(fd, 1); }
        execvp("python3", (char *const *)argv);
        _exit(127);
    }
    if (pid < 0) return -1;
    t0 = now();
    while (now() - t0 < 30) {
        char *s = slurp(log);
        int p = 0;
        if (s != NULL && sscanf(s, "PORT %d", &p) == 1) {
            free(s);
            *port_out = p;
            return pid;
        }
        free(s);
        if (waitpid(pid, &st, WNOHANG) == pid) return WIFEXITED(st) && WEXITSTATUS(st) == 127 ? -77 : -1;
        msleep(20);
    }
    kill(pid, SIGKILL);
    waitpid(pid, &st, 0);
    return -1;
}

static void broker_stop(pid_t pid)
{
    int st;
    if (pid > 0) {
        kill(pid, SIGCONT);
        kill(pid, SIGTERM);
        waitpid(pid, &st, 0);
    }
}

/* ---- a plain MQTT publisher with a blocking socket, independent of the driver ---- */

static int send_all(int fd, const uint8_t *p, size_t n)
{
    while (n > 0) {
        ssize_t r = send(fd, p, n, 0);
        if (r <= 0) return -1;
        p += r;
        n -= (size_t)r;
    }
    return 0;
}

static size_t hdr(uint8_t *b, unsigned b0, uint32_t rem)
{
    size_t k = 0;
    b[k++] = (uint8_t)b0;
    do {
        unsigned d = rem % 128;
        rem /= 128;
        b[k++] = (uint8_t)(rem ? d | 128 : d);
    } while (rem);
    return k;
}

static int raw_publish(int port, const char *topic, const uint8_t *payload, uint32_t n)
{
    static const uint8_t conn_pkt[] = {0x10, 15, 0, 4, 'M', 'Q', 'T', 'T', 4, 2, 0, 10, 0, 3, 'r', 'a', 'w'};
    static const uint8_t disc[] = {0xE0, 0};
    uint8_t h[16], ack[4];
    struct sockaddr_in a;
    size_t tl = strlen(topic), k;
    int fd = socket(AF_INET, SOCK_STREAM, 0), ok = -1;
    memset(&a, 0, sizeof a);
    a.sin_family = AF_INET;
    a.sin_port = htons((uint16_t)port);
    a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (fd < 0 || connect(fd, (struct sockaddr *)&a, sizeof a) != 0) goto out;
    if (send_all(fd, conn_pkt, sizeof conn_pkt) || recv(fd, ack, 4, MSG_WAITALL) != 4 || ack[3] != 0) goto out;
    k = hdr(h, 0x30, (uint32_t)(2 + tl + n));
    h[k++] = (uint8_t)(tl >> 8);
    h[k++] = (uint8_t)tl;
    if (send_all(fd, h, k) || send_all(fd, (const uint8_t *)topic, tl) || send_all(fd, payload, n)) goto out;
    if (send_all(fd, disc, sizeof disc)) goto out;
    ok = 0;
out:
    if (fd >= 0) close(fd);
    return ok;
}

/* ---- the test ---- */

static void fill_pattern(uint8_t *b, uint32_t n, unsigned k)
{
    uint32_t i;
    for (i = 0; i < n; i++) b[i] = (uint8_t)(i * 7u + k);
}

static int is_pattern(const uint8_t *b, uint32_t n, unsigned k)
{
    uint32_t i;
    for (i = 0; i < n; i++)
        if (b[i] != (uint8_t)(i * 7u + k)) return 0;
    return 1;
}

static int all_zero(const uint8_t *b, uint32_t n)
{
    uint32_t i;
    for (i = 0; i < n; i++)
        if (b[i] != 0) return 0;
    return 1;
}

static void topic_rules(void)
{
    static const struct { const char *f, *t; int m; } M[] = {
        {"sport/tennis/player1/#", "sport/tennis/player1", 1},          /* 4.7.1.2 */
        {"sport/tennis/player1/#", "sport/tennis/player1/ranking", 1},
        {"sport/tennis/player1/#", "sport/tennis/player1/score/wimbledon", 1},
        {"sport/#", "sport", 1},
        {"#", "sport/tennis", 1},
        {"sport/tennis/+", "sport/tennis/player1", 1},                  /* 4.7.1.3 */
        {"sport/tennis/+", "sport/tennis/player1/tournament", 0},
        {"sport/+", "sport", 0},
        {"sport/+", "sport/", 1},
        {"+/+", "/finance", 1},
        {"/+", "/finance", 1},
        {"+", "/finance", 0},
        {"#", "$SYS/broker", 0},                                        /* 4.7.2 */
        {"+/monitor/Clients", "$SYS/monitor/Clients", 0},
        {"$SYS/#", "$SYS/monitor/Clients", 1},
        {"$SYS/monitor/+", "$SYS/monitor/Clients", 1},
        {"a/b", "a/b", 1},
        {"a/b", "a/bc", 0},
        {"a/bc", "a/b", 0},
        {"a/+/c", "a/x/c", 1},
        {"a/+/c", "a/x/y/c", 0},
    };
    static const struct { const char *s; int filter, ok; } V[] = {
        {"sport/tennis/#", 1, 1}, {"sport/tennis#", 1, 0}, {"sport/tennis/#/ranking", 1, 0}, {"+", 1, 1},
        {"sport+", 1, 0}, {"+/tennis/#", 1, 1}, {"sport/+/player1", 1, 1}, {"#", 1, 1}, {"a/+", 0, 0},
        {"a/#", 0, 0}, {"a/b", 0, 1}, {"", 0, 0}, {"", 1, 0}, {"a\tb", 0, 0}, {"/", 0, 1},
    };
    unsigned i;
    int bad = 0;
    for (i = 0; i < sizeof M / sizeof M[0]; i++) {
        if (o1_mqtt_topic_matches(M[i].f, M[i].t) != M[i].m) {
            printf("      filter \"%s\" topic \"%s\": got %d\n", M[i].f, M[i].t, !M[i].m);
            bad++;
        }
    }
    CHECK(bad == 0, "topic matching: %u cases of spec 4.7 (wildcards, $ topics)", (unsigned)(sizeof M / sizeof M[0]));
    bad = 0;
    for (i = 0; i < sizeof V / sizeof V[0]; i++) {
        if (o1_mqtt_topic_valid(V[i].s, V[i].filter) != V[i].ok) {
            printf("      \"%s\" (filter %d): got %d\n", V[i].s, V[i].filter, !V[i].ok);
            bad++;
        }
    }
    CHECK(bad == 0, "topic name and filter rules: %u cases", (unsigned)(sizeof V / sizeof V[0]));
}

static void invalid_settings(void)
{
    char long_topic[1100];
    int32_t r[9];
    memset(long_topic, 'a', sizeof long_topic - 1);
    long_topic[sizeof long_topic - 1] = 0;
    r[0] = o1_mqtt_publisher_open("127.0.0.1", 25299, "x", 10, "", "", "a/+", 0, 0, 4);
    r[1] = o1_mqtt_subscriber_open("127.0.0.1", 25299, "x", 10, "", "", "a/#/b", 0, 4);
    r[2] = o1_mqtt_publisher_open("127.0.0.1", 25299, "x", 10, "", "", "a", 2, 0, 4);
    r[3] = o1_mqtt_publisher_open("127.0.0.1", 25299, "x", 10, "", "", "a", 0, 0, 0);
    r[4] = o1_mqtt_subscriber_open("127.0.0.1", 25299, "x", 10, "", "", "a", 0, O1_MQTT_MAX_PAYLOAD + 1);
    r[5] = o1_mqtt_publisher_open("", 25299, "x", 10, "", "", "a", 0, 0, 4);
    r[6] = o1_mqtt_publisher_open("127.0.0.1", 0, "x", 10, "", "", "a", 0, 0, 4);
    r[7] = o1_mqtt_publisher_open("127.0.0.1", 25299, "x", 10, "", "secret", "a", 0, 0, 4);
    r[8] = o1_mqtt_publisher_open("127.0.0.1", 25299, "x", 10, "", "", long_topic, 0, 0, 4);
    CHECK(r[0] == -2 && r[1] == -2 && r[2] == -2 && r[3] == -2 && r[4] == -2 && r[5] == -2 && r[6] == -2 &&
          r[7] == -2 && r[8] == -2,
          "invalid settings give -2 (wildcard in a name, bad filter, QoS 2, 0 and 65537 bytes, no host, port 0, "
          "password without user, 1099-byte topic)");
}

int main(int argc, char *argv[])
{
    static uint8_t a[O1_MQTT_MAX_PAYLOAD], b[O1_MQTT_MAX_PAYLOAD], big[200000];
    char logA[4096], logA2[4096], logB[4096], logB2[4096], logC[4096], logD[4096], defid[64];
    int portA = 0, portB = 0, portC = 0, portD = 0, tmp, i, n;
    int32_t S1, S2, S3, S4, S5, S6, S7, S8, S9, Sbad, Sgood, P1, P2, P3, P4, P5, P6, P7, P8, P9, st, len, cnt;
    pid_t A, B, C, D;
    const char *slash = strrchr(__FILE__, '/');
    double t0, t;

    if (argc > 1) dir = argv[1];
    if (slash) snprintf(script, sizeof script, "%.*s/../py/mqtt_test_broker.py", (int)(slash - __FILE__), __FILE__);
    else snprintf(script, sizeof script, "../py/mqtt_test_broker.py");
    signal(SIGPIPE, SIG_IGN);

    topic_rules();
    invalid_settings();

    A = broker_start(0, &portA, logA, sizeof logA, NULL, NULL, NULL);
    if (A == -77) {
        printf("SKIP: python3 not found (needed for the test broker)\n");
        return 77;
    }
    if (A < 0) {
        printf("FAIL: cannot start the test broker %s\n", script);
        return 1;
    }
    printf("broker A on port %d (%s)\n", portA, logA);

    /* ---- blocks on one connection, round trip ---- */
    S1 = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 10, "", "", "t/a", 0, 16);
    P1 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "t/a", 0, 0, 16);
    P2 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "t/a", 0, 0, 4);
    S2 = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 10, "", "", "t/+", 0, 8);
    S3 = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 10, "", "", "t/#", 0, 16);
    tmp = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 11, "", "", "t/z", 0, 4);
    CHECK(S1 >= 0 && P1 >= 0 && P2 >= 0 && S2 >= 0 && S3 >= 0, "open 3 Subscribe and 2 Publish blocks");
    CHECK(tmp == -2, "a block with the same address, port and client ID but another keep-alive gives -2");
    t0 = now();
    st = wait_status(S1, 16, 1, 5);
    t = now() - t0;
    CHECK(st == 1 && wait_status(S2, 8, 1, 2) == 1 && wait_status(S3, 16, 1, 2) == 1,
          "all subscribed (status 1) after %.3f s", t);
    CHECK(lines(logA, "CONNECT id=o1", (const char *)NULL) == 1 && lines(logA, "SUBSCRIBE", (const char *)NULL) == 3,
          "one CONNECT (generated client ID o1...) and 3 SUBSCRIBE on the shared connection");
    {
        char *s = slurp(logA), *p = s ? strstr(s, "CONNECT id=") : NULL;
        defid[0] = 0;
        if (p) sscanf(p + 11, "%63s", defid);
        free(s);
        printf("      generated client ID: %s (%zu characters)\n", defid, strlen(defid));
        CHECK(strlen(defid) >= 3 && strlen(defid) <= 23, "generated client ID has 1..23 characters (3.1.3.1)");
    }
    fill_pattern(a, 16, 1);
    st = pub(P1, a, 16);
    memset(b, 0, 16);
    len = -1;
    n = wait_count(S1, b, 16, &len, 1, 3);
    CHECK(st == 1 && n == 1 && len == 16 && is_pattern(b, 16, 1), "round trip: 16 bytes back unchanged, length 16");
    memset(b, 0, 16);
    n = wait_count(S2, b, 8, &len, 1, 1);
    CHECK(n == 1 && len == 16 && is_pattern(b, 8, 1), "\"t/+\" with 8 bytes: first 8 bytes, length 16 (truncated)");
    wait_count(S3, b, 16, &len, 1, 1);

    /* ---- zero-padding, newest message ---- */
    {
        uint8_t four[4] = {9, 8, 7, 6};
        st = pub(P2, four, 4);
        n = wait_count(S1, b, 16, &len, 1, 3);
        CHECK(st == 1 && n == 1 && len == 4 && memcmp(b, four, 4) == 0 && all_zero(b + 4, 12),
              "a 4-byte message on 16 bytes: zero after its end, length 4");
        wait_count(S2, b, 8, &len, 1, 1);
        wait_count(S3, b, 16, &len, 1, 1);
    }
    for (i = 11; i <= 20; i++) {
        fill_pattern(a, 16, (unsigned)i);
        st = pub(P1, a, 16);
        if (st != 1) break;
    }
    n = wait_count(S3, b, 16, &len, 10, 5); /* every match is copied in one go, so S1 has them too */
    st = rcv(S1, b, 16, &len, &cnt);
    CHECK(i == 21 && n == 10 && cnt == 10 && is_pattern(b, 16, 20) && len == 16,
          "10 messages between two receives: count 10, data = the newest (got count %d)", (int)cnt);
    memset(a, 0xEE, 16);
    memcpy(a, b, 16);
    len = 99;
    st = rcv(S1, b, 16, &len, &cnt);
    CHECK(st == 1 && cnt == 0 && memcmp(a, b, 16) == 0 && len == 99, "no new message: count 0, data and length held");
    wait_count(S2, b, 8, &len, 10, 1);

    /* ---- wildcards ---- */
    P3 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "t/a/b", 0, 0, 16);
    P4 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "t", 0, 0, 16);
    fill_pattern(a, 16, 3);
    pub(P3, a, 16);
    n = wait_count(S3, b, 16, &len, 1, 3);
    msleep(100);
    {
        int32_t c1, c2;
        rcv(S1, b, 16, &len, &c1);
        rcv(S2, b, 8, &len, &c2);
        CHECK(n == 1 && c1 == 0 && c2 == 0, "\"t/a/b\" reaches t/# only (not t/a, not t/+)");
        pub(P4, a, 16);
        n = wait_count(S3, b, 16, &len, 1, 3);
        msleep(100);
        rcv(S1, b, 16, &len, &c1);
        rcv(S2, b, 8, &len, &c2);
        CHECK(n == 1 && c1 == 0 && c2 == 0, "\"t\" reaches t/# (parent level) only");
    }

    /* ---- QoS 1 both ways ---- */
    S4 = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 10, "", "", "q/#", 1, 8);
    P5 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "q/x", 1, 0, 8);
    CHECK(wait_status(S4, 8, 1, 5) == 1, "QoS 1 subscription granted");
    for (i = 0; i < 5; i++) {
        fill_pattern(a, 8, (unsigned)(40 + i));
        pub(P5, a, 8);
        n = wait_count(S4, b, 8, &len, 1, 3);
        if (n != 1 || !is_pattern(b, 8, (unsigned)(40 + i))) break;
    }
    CHECK(i == 5, "5 QoS 1 messages, each received");
    CHECK(wait_lines(5, 3, logA, "topic=q/x qos=1 dup=0", NULL, NULL) == 5,
          "broker got 5 PUBLISH QoS 1 with packet identifiers");
    {
        char needle[96];
        snprintf(needle, sizeof needle, "PUBACK id=%s ", defid);
        CHECK(wait_lines(5, 3, logA, needle, NULL, NULL) >= 5, "client sent PUBACK for the 5 QoS 1 deliveries");
    }

    /* ---- large messages, long topic ---- */
    S5 = o1_mqtt_subscriber_open("127.0.0.1", portA, "", 10, "", "", "big/#", 0, O1_MQTT_MAX_PAYLOAD);
    P6 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "big/a", 0, 0, O1_MQTT_MAX_PAYLOAD);
    wait_status(S5, O1_MQTT_MAX_PAYLOAD, 1, 5);
    fill_pattern(a, O1_MQTT_MAX_PAYLOAD, 5);
    st = pub(P6, a, O1_MQTT_MAX_PAYLOAD);
    n = wait_count(S5, b, O1_MQTT_MAX_PAYLOAD, &len, 1, 5);
    CHECK(st == 1 && n == 1 && len == 65536 && is_pattern(b, O1_MQTT_MAX_PAYLOAD, 5),
          "65536-byte message through the driver both ways");
    fill_pattern(big, sizeof big, 6);
    raw_publish(portA, "big/raw", big, sizeof big);
    n = wait_count(S5, b, O1_MQTT_MAX_PAYLOAD, &len, 1, 5);
    CHECK(n == 1 && len == 200000 && memcmp(b, big, O1_MQTT_MAX_PAYLOAD) == 0,
          "200000-byte message from another client: first 65536 bytes, length 200000");
    {
        char t1500[1600];
        memset(t1500, 'x', sizeof t1500);
        memcpy(t1500, "big/", 4);
        t1500[1500] = 0;
        raw_publish(portA, t1500, big, 10);
        raw_publish(portA, "big/after", big + 1, 3);
        n = wait_count(S5, b, O1_MQTT_MAX_PAYLOAD, &len, 1, 5);
        msleep(200);
        rcv(S5, b, O1_MQTT_MAX_PAYLOAD, &len, &cnt);
        CHECK(n == 1 && cnt == 0 && len == 3 && memcmp(b, big + 1, 3) == 0 && all_zero(b + 3, 100),
              "a 1500-byte topic name is skipped, the next message arrives");
    }

    /* ---- retained message ---- */
    P7 = o1_mqtt_publisher_open("127.0.0.1", portA, "", 10, "", "", "r/state", 0, 1, 8);
    fill_pattern(a, 8, 7);
    pub(P7, a, 8);
    CHECK(wait_lines(1, 3, logA, "topic=r/state qos=0 dup=0 retain=1", NULL, NULL) == 1, "retain flag sent");
    S6 = o1_mqtt_subscriber_open("127.0.0.1", portA, "late", 10, "", "", "r/#", 0, 8);
    n = wait_count(S6, b, 8, &len, 1, 5);
    CHECK(n == 1 && len == 8 && is_pattern(b, 8, 7), "a later subscriber (own connection) gets the retained message");

    /* ---- keep-alive ---- */
    S7 = o1_mqtt_subscriber_open("localhost", portA, "ka", 1, "", "", "ka/none", 0, 4);
    CHECK(wait_status(S7, 4, 1, 5) == 1, "\"localhost\" (name lookup, IPv6 then IPv4 if both listed) connects");
    t0 = now();
    while (now() - t0 < 3.0) {
        st = rcv(S7, b, 4, &len, &cnt);
        if (st != 1) break;
        msleep(10);
    }
    n = lines(logA, "PINGREQ id=ka", (const char *)NULL);
    CHECK(st == 1 && n >= 3, "keep-alive 1 s, 3 s without traffic: %d PINGREQ, still connected", n);
    kill(A, SIGSTOP);
    t0 = now();
    while (now() - t0 < 6.0 && (st = rcv(S7, b, 4, &len, &cnt)) == 1) msleep(5);
    t = now() - t0;
    CHECK(st == -4, "broker frozen (SIGSTOP): status -4 after %.2f s (keep-alive 1 s)", t);
    kill(A, SIGCONT);
    st = wait_status(S7, 4, 1, 15);
    CHECK(st == 1, "broker resumed: reconnected");

    /* ---- broker stopped and started again ---- */
    broker_stop(A);
    t0 = now();
    while (now() - t0 < 5 && (st = rcv(S1, b, 16, &len, &cnt)) == 1) msleep(1);
    t = now() - t0;
    CHECK(st == -4 || st == -3, "broker stopped: Subscribe status %d after %.3f s", (int)st, t);
    {
        uint32_t d0 = o1_mqtt_dropped(P1);
        int32_t pst = 1, none_sent = 1;
        t0 = now();
        n = 0;
        while (now() - t0 < 1.5) { /* 1 ms steps while the broker is away */
            fill_pattern(a, 16, 50);
            pst = pub(P1, a, 16);
            if (pst > 0) none_sent = 0;
            rcv(S1, b, 16, &len, &cnt);
            n++;
            msleep(1);
        }
        CHECK(none_sent && (pst == -3 || pst == -4) && o1_mqtt_dropped(P1) - d0 == (uint32_t)n,
              "broker away: %d publish calls give status %d, all counted as dropped", n, (int)pst);
    }
    A = broker_start(portA, &tmp, logA2, sizeof logA2, NULL, NULL, NULL);
    t0 = now();
    st = wait_status(S1, 16, 1, 10);
    t = now() - t0;
    CHECK(A > 0 && st == 1 && wait_status(S2, 8, 1, 3) == 1 && wait_status(S3, 16, 1, 3) == 1 &&
              wait_status(S4, 8, 1, 3) == 1,
          "broker started again: subscribed again after %.2f s", t);
    CHECK(lines(logA2, "SUBSCRIBE id=", (const char *)NULL) >= 5 && lines(logA2, "filter=t/+", (const char *)NULL) == 1,
          "subscriptions sent again after the reconnect");
    fill_pattern(a, 16, 60);
    pub(P1, a, 16);
    n = wait_count(S1, b, 16, &len, 1, 3);
    CHECK(n == 1 && is_pattern(b, 16, 60), "round trip after the reconnect");

    /* ---- QoS 1: no PUBACK, full queue, sent again with DUP after a reconnect ---- */
    B = broker_start(0, &portB, logB, sizeof logB, "--no-puback", NULL, NULL);
    P8 = o1_mqtt_publisher_open("127.0.0.1", portB, "q1", 10, "", "", "d/x", 1, 0, 8);
    S8 = o1_mqtt_subscriber_open("127.0.0.1", portB, "q1", 10, "", "", "d/none", 0, 4);
    CHECK(B > 0 && wait_status(S8, 4, 1, 5) == 1, "broker B (no PUBACK) on port %d", portB);
    for (i = 0; i < (int)O1_MQTT_QUEUE; i++) {
        fill_pattern(a, 8, (unsigned)i);
        if (pub(P8, a, 8) != 1) break;
    }
    fill_pattern(a, 8, 99);
    st = pub(P8, a, 8);
    CHECK(i == (int)O1_MQTT_QUEUE && st == -7 && o1_mqtt_dropped(P8) == 1,
          "%d QoS 1 messages wait for PUBACK; the next one: status -7, dropped", i);
    CHECK(wait_lines(32, 5, logB, "topic=d/x qos=1 dup=0", NULL, NULL) == 32, "broker B got all 32 (dup=0)");
    broker_stop(B);
    B = broker_start(portB, &tmp, logB2, sizeof logB2, NULL, NULL, NULL);
    n = wait_lines(32, 10, logB2, "topic=d/x qos=1 dup=1", NULL, NULL);
    CHECK(n == 32, "after the reconnect the 32 unacknowledged messages are sent again with DUP=1");
    {
        char *s1 = slurp(logB), *s2 = slurp(logB2);
        int ok = s1 != NULL && s2 != NULL;
        for (i = 0; i < 32 && ok; i++) { /* the line of message i in each log: same identifier and payload */
            char hex[17], needle[96], *p;
            int pid = 0, j;
            fill_pattern(a, 8, (unsigned)i);
            for (j = 0; j < 8; j++) snprintf(hex + 2 * j, 3, "%02x", a[j]);
            snprintf(needle, sizeof needle, "len=8 payload=%s", hex);
            p = strstr(s1, needle);
            while (p && p > s1 && strncmp(p, "pid=", 4) != 0) p--;
            ok = p != NULL && sscanf(p, "pid=%d", &pid) == 1 && pid > 0;
            snprintf(needle, sizeof needle, "dup=1 retain=0 pid=%d len=8 payload=%s", pid, hex);
            ok = ok && strstr(s2, needle) != NULL;
        }
        free(s1);
        free(s2);
        CHECK(ok, "each one with the packet identifier and payload it had the first time");
    }
    t0 = now();
    while (now() - t0 < 5) {
        fill_pattern(a, 8, 100);
        if ((st = pub(P8, a, 8)) == 1) break;
        msleep(5);
    }
    CHECK(st == 1, "acknowledged by the new broker: the queue accepts messages again");

    /* ---- user name and password ---- */
    C = broker_start(0, &portC, logC, sizeof logC, "--user", "u1", "--password=pw1");
    Sbad = o1_mqtt_subscriber_open("127.0.0.1", portC, "bad", 10, "u1", "wrong", "c/#", 0, 4);
    Sgood = o1_mqtt_subscriber_open("127.0.0.1", portC, "good", 10, "u1", "pw1", "c/#", 0, 4);
    CHECK(C > 0 && wait_status(Sbad, 4, -5, 5) == -5, "wrong password: status -5 (CONNACK 4)");
    CHECK(wait_status(Sgood, 4, 1, 5) == 1 && lines(logC, "CONNECT id=good", "user=u1", (const char *)NULL) == 1,
          "right user name and password: status 1");

    /* ---- broker not running ---- */
    D = broker_start(0, &portD, logD, sizeof logD, NULL, NULL, NULL);
    broker_stop(D); /* its port is now free and nothing listens there */
    S9 = o1_mqtt_subscriber_open("127.0.0.1", portD, "none", 10, "", "", "n/#", 0, 4);
    P9 = o1_mqtt_publisher_open("127.0.0.1", portD, "none", 10, "", "", "n/x", 0, 0, 4);
    {
        int32_t sst = 0, pst = 0;
        double first = -1, worst_here = 0;
        t0 = now();
        n = 0;
        while (now() - t0 < 2.0) {
            double c0 = now();
            pst = pub(P9, a, 4);
            sst = rcv(S9, b, 4, &len, &cnt);
            if (now() - c0 > worst_here) worst_here = now() - c0;
            if (first < 0 && sst == -3) first = now() - t0;
            n++;
            msleep(1);
        }
        CHECK(sst == -3 && pst == -3 && o1_mqtt_dropped(P9) == (uint32_t)n,
              "no broker on port %d: status -3 after %.3f s, %d messages dropped", portD, first, n);
        CHECK(worst_here < 0.01, "no broker: longest publish + receive pair %.1f us", worst_here * 1e6);
    }

    /* ---- close: messages still queued go out, then DISCONNECT ---- */
    fill_pattern(a, 16, 70);
    pub(P1, a, 16);
    t0 = now();
    o1_mqtt_subscriber_close(S1);
    o1_mqtt_subscriber_close(S2);
    o1_mqtt_subscriber_close(S3);
    o1_mqtt_subscriber_close(S4);
    o1_mqtt_subscriber_close(S5);
    o1_mqtt_publisher_close(P2);
    o1_mqtt_publisher_close(P3);
    o1_mqtt_publisher_close(P4);
    o1_mqtt_publisher_close(P5);
    o1_mqtt_publisher_close(P6);
    o1_mqtt_publisher_close(P7);
    o1_mqtt_publisher_close(P1);
    t = now() - t0;
    {
        char needle[96];
        snprintf(needle, sizeof needle, "DISCONNECT id=%s", defid);
        CHECK(lines(logA2, needle, (const char *)NULL) == 1 &&
                  lines(logA2, "topic=t/a", "payload=46", (const char *)NULL) == 1,
              "last block closed: queued message sent, then DISCONNECT (%.3f s)", t);
    }
    st = o1_mqtt_receive(S1, b, 16, &len, &cnt);
    CHECK(st == -2 && o1_mqtt_publish(P1, a, 16) == -2, "closed handles give -2");
    o1_mqtt_subscriber_close(S6);
    o1_mqtt_subscriber_close(S7);
    o1_mqtt_publisher_close(P8);
    o1_mqtt_subscriber_close(S8);
    o1_mqtt_subscriber_close(Sbad);
    o1_mqtt_subscriber_close(Sgood);
    t0 = now();
    o1_mqtt_publisher_close(P9);
    o1_mqtt_subscriber_close(S9);
    t = now() - t0;
    CHECK(t < 0.5, "closing a connection that never came up takes %.3f s", t);
    CHECK(lines(logA2, "DISCONNECT id=late", (const char *)NULL) == 1 &&
              lines(logA2, "DISCONNECT id=ka", (const char *)NULL) == 1 &&
              lines(logB2, "DISCONNECT id=q1", (const char *)NULL) == 1 &&
              lines(logC, "DISCONNECT id=good", (const char *)NULL) == 1,
          "every connection that was up ended with DISCONNECT");
    {
        const char *logs[] = {logA, logA2, logB, logB2, logC};
        int errors = 0;
        for (i = 0; i < 5; i++) errors += lines(logs[i], "ERROR", (const char *)NULL);
        CHECK(errors == 0, "no protocol error reported by the broker in any log");
    }
    broker_stop(A);
    broker_stop(B);
    broker_stop(C);

    printf("longest publish or receive call: %.1f us\n", max_call * 1e6);
    CHECK(max_call < 0.05, "no publish or receive call waited for the network (bound 50 ms)");
    printf("%s: %d failure(s)\n", failures ? "FAILED" : "PASSED", failures);
    return failures ? 1 : 0;
}
