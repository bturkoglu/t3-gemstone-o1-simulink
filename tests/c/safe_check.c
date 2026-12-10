/* uses: o1_safe.c arg=dir
 * Host or board test of src/o1_safe.c: a child registers two fake output files, then ends in five ways (kill -9,
 * segfault, exit without releasing, normal release, killed after starting another program); the guardian must write the
 * safe values (or leave released ones alone). Build: cc -Wall -I ../../toolbox/src safe_check.c ../../toolbox/src/o1_safe.c
 * Run: ./a.out <empty folder>. Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license. */
#include "o1_safe.h"
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

static void put(const char *p, const char *t) { FILE *f = fopen(p, "w"); fputs(t, f); fclose(f); }
static void get(const char *p, char *b, size_t n) { FILE *f = fopen(p, "r"); size_t k = fread(b, 1, n - 1, f); b[k] = 0; fclose(f); }

int main(int argc, char **argv)
{
    (void)argc; setvbuf(stdout, NULL, _IONBF, 0);
    const char *dir = argv[1];
    const char *modes[] = {"kill9", "segv", "exit_no_remove", "normal_remove", "exec_child"};
    int fails = 0;
    for (int k = 0; k < 5; k++) {
        char a[512], b[512], buf[64];
        snprintf(a, sizeof a, "%s/%s_a", dir, modes[k]);
        snprintf(b, sizeof b, "%s/%s_b", dir, modes[k]);
        put(a, "running"); put(b, "running");
        pid_t pid = fork();
        if (pid == 0) {
            if (o1_safe_start() != 0) _exit(90);
            o1_safe_add_file(a, "1000000");
            o1_safe_add_file(b, "2500000");
            o1_safe_add_file(b, "0");              /* re-registration replaces the safe value */
            if (k == 4) {                           /* a program started by this one must not keep the pipe */
                if (fork() == 0) { execl("/bin/sleep", "sleep", "3", (char *)NULL); _exit(1); }
                raise(SIGKILL);
            }
            if (k == 3) { put(a, "closed"); o1_safe_remove(a); put(b, "closed"); o1_safe_remove(b); exit(0); }
            if (k == 2) exit(0);
            if (k == 1) { volatile int *z = NULL; *z = 1; }
            raise(SIGKILL);
            _exit(0);
        }
        int st; waitpid(pid, &st, 0);
        usleep(300000);                             /* the guardian acts on end of file */
        char ra[64], rb[64];
        get(a, ra, sizeof ra); get(b, rb, sizeof rb);
        const char *wa = k == 3 ? "closed" : "1000000", *wb = k == 3 ? "closed" : "0";
        int ok = strcmp(ra, wa) == 0 && strcmp(rb, wb) == 0;
        fails += !ok;
        printf("%-15s a=%-8s b=%-8s %s\n", modes[k], ra, rb, ok ? "PASS" : "FAIL");
        (void)buf;
    }
    return fails != 0;
}
