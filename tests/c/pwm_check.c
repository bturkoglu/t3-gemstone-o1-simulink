/*
 * pwm_check.c - board test of toolbox/src/o1_pwm.c without Simulink. Run as root, or as a member of group gpio once
 * board/61-o1-pwm.rules is installed (PWM sysfs export is root-only on the stock image):
 *   gcc -O2 -Wall -I ../../toolbox/src pwm_check.c ../../toolbox/src/o1_pwm.c -o pwm_check && sudo ./pwm_check [IN]
 * For GPIO12 (ECAP0) and GPIO13 (EPWM1 B) it checks what the kernel reports back after each change (period,
 * duty_cycle, enable), and that a pin without a PWM unit is refused.
 * Electrical check (optional): wire the PWM pin under test to an input pin and give that input's name as IN
 * (e.g. GPIO27, one pin at a time is wired: the test asks for GPIO12 only). Then the input must show both levels at
 * duty 0.5, only 0 at duty 0 and only 1 at duty 1. Without IN the electrical part is skipped and said so.
 * (Reading a PWM pin through its own GPIO input register does not work on the O1: it always reads 1.)
 * MIT license.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "o1_pwm.h"

static const char *dev_of(const char *pin)
{
    return strcmp(pin, "GPIO12") == 0 ? "23100000.pwm" : "23010000.pwm";
}

static long long attr(const char *pin, int ch, const char *name)
{
    char cmd[256];
    long long v = -1;
    snprintf(cmd, sizeof cmd, "for c in /sys/class/pwm/pwmchip*; do [ \"$(basename $(readlink -f $c/device))\" = %s ] "
             "&& cat $c/pwm%d/%s; done", dev_of(pin), ch, name);
    FILE *p = popen(cmd, "r");
    if (p != NULL) {
        if (fscanf(p, "%lld", &v) != 1) v = -1;
        pclose(p);
    }
    return v;
}

static int level(const char *pin)
{
    char cmd[96];
    int v = -1;
    snprintf(cmd, sizeof cmd, "gpioget $(gpiofind %s) 2>/dev/null", pin);
    FILE *p = popen(cmd, "r");
    if (p != NULL) {
        if (fscanf(p, "%d", &v) != 1) v = -1;
        pclose(p);
    }
    return v;
}

static void sample(const char *in, int n, int ms, int *zeros, int *ones)
{
    *zeros = *ones = 0;
    for (int i = 0; i < n; i++) {
        int v = level(in);
        if (v == 0) (*zeros)++;
        if (v == 1) (*ones)++;
        usleep((useconds_t)(ms * 1000 / n));
    }
}

static int kernel_says(const char *pin, int ch, long long period, long long duty)
{
    long long p = attr(pin, ch, "period"), d = attr(pin, ch, "duty_cycle"), e = attr(pin, ch, "enable");
    printf("  kernel: period %lld ns, duty_cycle %lld ns, enable %lld (expect %lld, %lld, 1)\n", p, d, e, period, duty);
    return p == period && d == duty && e == 1;
}

static int check(const char *pin, int ch, double hz, const char *in)
{
    const long long period = (long long)(1e9 / hz + 0.5);
    int z, o, ok = 1;
    int h = o1_pwm_open(pin, hz, 0.5);
    printf("%s at %.0f Hz: handle %d\n", pin, hz, h);
    if (h < 0) return 0;
    ok &= kernel_says(pin, ch, period, period / 2);
    if (in) {
        sample(in, 40, 2000, &z, &o);
        printf("  duty 0.5: input %s read 0 %d times, 1 %d times\n", in, z, o);
        ok &= z > 3 && o > 3;
    }
    o1_pwm_set(h, 0.0);
    ok &= kernel_says(pin, ch, period, 0);
    if (in) {
        usleep((useconds_t)(2e6 / hz));
        sample(in, 15, 600, &z, &o);
        printf("  duty 0:   input %s read 0 %d times, 1 %d times\n", in, z, o);
        ok &= o == 0 && z > 0;
    }
    o1_pwm_set(h, 1.0);
    ok &= kernel_says(pin, ch, period, period);
    if (in) {
        usleep((useconds_t)(2e6 / hz));
        sample(in, 15, 600, &z, &o);
        printf("  duty 1:   input %s read 0 %d times, 1 %d times\n", in, z, o);
        ok &= z == 0 && o > 0;
    }
    o1_pwm_close(h);
    return ok;
}

int main(int argc, char **argv)
{
    const char *in = argc > 1 ? argv[1] : NULL;
    setvbuf(stdout, NULL, _IONBF, 0);
    int bad = o1_pwm_open("GPIO17", 100, 0.5);
    printf("pin without PWM (GPIO17): %d (expect negative)\n", bad);
    int ok = bad < 0;
    ok &= check("GPIO12", 0, 2, in);
    ok &= check("GPIO13", 1, 5, NULL);
    if (!in) printf("electrical check skipped (no input pin wired to GPIO12 given)\n");
    printf(ok ? "PWM DRIVER CHECK PASSED\n" : "PWM DRIVER CHECK FAILED\n");
    return ok ? 0 : 1;
}
