/*
 * o1_safe.c - guardian process that puts outputs into their safe state when the program ends (see o1_safe.h).
 *
 * Protocol: fixed-size messages on a Unix socket pair, sent without SIGPIPE (a dead guardian must not kill the
 * program). The program keeps one end (close-on-exec, so programs it starts do not hold it); the guardian holds only
 * the other end and stdin/stdout/stderr. End of file means the program has ended: the guardian then applies every entry
 * still registered and exits. It ignores the terminal's SIGINT/SIGTERM/SIGHUP/SIGQUIT, so Ctrl-C on the program does
 * not take the guardian down before the program has stopped.
 *
 * Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license (see LICENSE).
 */
#include "o1_safe.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <stdio.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

#if defined(__linux__)
#include <linux/gpio.h>
#include <sys/ioctl.h>
#include <sys/prctl.h>
#endif

#define O1_SAFE_MAX 64
#define O1_SAFE_KEY 192

enum { O1_SAFE_FILE = 1, O1_SAFE_GPIO = 2, O1_SAFE_REMOVE = 3 };

typedef struct {
    int kind;
    unsigned offset;
    int value;
    char key[O1_SAFE_KEY];  /* file path, or "chip_path:offset" */
    char path[O1_SAFE_KEY]; /* file path or chip path */
    char text[32];
} o1_safe_msg_t;

static int o1_safe_fd = -1;
static pid_t o1_safe_owner = -1; /* pid that started the guardian (a forked child must not use the pipe) */

static void o1_safe_apply(const o1_safe_msg_t *m)
{
    if (m->kind == O1_SAFE_FILE) {
        int fd = open(m->path, O_WRONLY | O_TRUNC | O_CLOEXEC);
        if (fd >= 0) {
            if (write(fd, m->text, strlen(m->text)) < 0) {
                /* nothing more can be done from here */
            }
            close(fd);
        }
    }
#if defined(__linux__)
    else if (m->kind == O1_SAFE_GPIO) {
        int fd = open(m->path, O_RDONLY | O_CLOEXEC);
        if (fd >= 0) {
            struct gpiohandle_request req;
            memset(&req, 0, sizeof req);
            req.lineoffsets[0] = m->offset;
            req.lines = 1;
            req.flags = GPIOHANDLE_REQUEST_OUTPUT;
            req.default_values[0] = (unsigned char)(m->value != 0);
            strncpy(req.consumer_label, "o1-safe", sizeof req.consumer_label - 1);
            if (ioctl(fd, GPIO_GET_LINEHANDLE_IOCTL, &req) == 0) {
                close(req.fd); /* the line keeps the level after release */
            }
            close(fd);
        }
    }
#endif
}

static void o1_safe_guardian(int rd) __attribute__((noreturn));
static void o1_safe_guardian(int rd)
{
    static o1_safe_msg_t list[O1_SAFE_MAX];
    int n = 0, i;
    long fd, maxfd = sysconf(_SC_OPEN_MAX);

    if (maxfd < 0 || maxfd > 4096) {
        maxfd = 4096;
    }
    for (fd = 3; fd < maxfd; fd++) { /* keep nothing of the program's: sockets, device files, line requests */
        if (fd != rd) {
            close((int)fd);
        }
    }
    signal(SIGINT, SIG_IGN);
    signal(SIGTERM, SIG_IGN);
    signal(SIGHUP, SIG_IGN);
    signal(SIGQUIT, SIG_IGN);
    signal(SIGPIPE, SIG_IGN);
#if defined(__linux__)
    prctl(PR_SET_NAME, "o1_safe", 0, 0, 0);
#endif
    for (;;) {
        o1_safe_msg_t m;
        size_t got = 0;
        while (got < sizeof m) {
            ssize_t r = read(rd, (char *)&m + got, sizeof m - got);
            if (r > 0) {
                got += (size_t)r;
            } else if (r < 0 && errno == EINTR) {
                continue;
            } else {
                break;
            }
        }
        if (got < sizeof m) { /* end of file: the program has ended */
            if (n > 0) {
                for (i = 0; i < n; i++) {
                    o1_safe_apply(&list[i]);
                }
                fprintf(stderr, "o1_safe: program ended without releasing %d output(s); set to their safe values\n", n);
            }
            _exit(0);
        }
        m.key[O1_SAFE_KEY - 1] = 0;
        m.path[O1_SAFE_KEY - 1] = 0;
        m.text[sizeof m.text - 1] = 0;
        for (i = 0; i < n && strcmp(list[i].key, m.key) != 0; i++) {
        }
        if (m.kind == O1_SAFE_REMOVE) {
            if (i < n) {
                list[i] = list[--n];
            }
        } else if (i < n) {
            list[i] = m; /* same output registered again: newest safe value */
        } else if (n < O1_SAFE_MAX) {
            list[n++] = m;
        }
    }
}

int o1_safe_start(void)
{
    int p[2];
    pid_t pid;
    if (o1_safe_fd >= 0 && o1_safe_owner == getpid()) {
        return 0;
    }
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, p) != 0) {
        return -errno;
    }
#if defined(SO_NOSIGPIPE)
    {
        int one = 1;
        setsockopt(p[1], SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
    }
#endif
    pid = fork();
    if (pid < 0) {
        int e = errno;
        close(p[0]);
        close(p[1]);
        return -e;
    }
    if (pid == 0) {
        close(p[1]);
        o1_safe_guardian(p[0]);
    }
    close(p[0]);
    fcntl(p[1], F_SETFD, FD_CLOEXEC);
    o1_safe_fd = p[1];
    o1_safe_owner = getpid();
    return 0;
}

static int o1_safe_send(const o1_safe_msg_t *m)
{
    ssize_t r;
    int rc = o1_safe_start();
    if (rc != 0) {
        return rc;
    }
    do {
#if defined(MSG_NOSIGNAL)
        r = send(o1_safe_fd, m, sizeof *m, MSG_NOSIGNAL);
#else
        r = send(o1_safe_fd, m, sizeof *m, 0);
#endif
    } while (r < 0 && errno == EINTR);
    return r == (ssize_t)sizeof *m ? 0 : (r < 0 ? -errno : -EIO);
}

int o1_safe_add_file(const char *path, const char *text)
{
    o1_safe_msg_t m;
    if (strlen(path) >= O1_SAFE_KEY || strlen(text) >= sizeof m.text) {
        return -ENAMETOOLONG;
    }
    memset(&m, 0, sizeof m);
    m.kind = O1_SAFE_FILE;
    strcpy(m.key, path);
    strcpy(m.path, path);
    strcpy(m.text, text);
    return o1_safe_send(&m);
}

int o1_safe_add_gpio(const char *chip_path, unsigned offset, int value)
{
    o1_safe_msg_t m;
    if (strlen(chip_path) + 12 >= O1_SAFE_KEY) {
        return -ENAMETOOLONG;
    }
    memset(&m, 0, sizeof m);
    m.kind = O1_SAFE_GPIO;
    m.offset = offset;
    m.value = value;
    snprintf(m.key, sizeof m.key, "%s:%u", chip_path, offset);
    strcpy(m.path, chip_path);
    return o1_safe_send(&m);
}

int o1_safe_remove(const char *key)
{
    o1_safe_msg_t m;
    if (strlen(key) >= O1_SAFE_KEY) {
        return -ENAMETOOLONG;
    }
    if (o1_safe_fd < 0 || o1_safe_owner != getpid()) {
        return 0;
    }
    memset(&m, 0, sizeof m);
    m.kind = O1_SAFE_REMOVE;
    strcpy(m.key, key);
    return o1_safe_send(&m);
}
