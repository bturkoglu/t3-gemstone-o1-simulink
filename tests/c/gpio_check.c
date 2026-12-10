/*
 * gpio_check.c - board test of toolbox/src/o1_gpio.c without Simulink, with nothing wired to the pins.
 *   gcc -O2 -Wall -I ../../toolbox/src gpio_check.c ../../toolbox/src/o1_gpio.c -lgpiod -o gpio_check && ./gpio_check
 * Checks: an unknown line name is refused; an output line (GPIO17) set high and low shows "out hi"/"out lo" in the
 * kernel's GPIO view (needs passwordless sudo to read debugfs); an unconnected input (GPIO27) reads the same value
 * as gpioget (1: the device tree's pull-up). A full input test needs a wire from an output pin to an input pin.
 * MIT license.
 */
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "o1_gpio.h"

static int kernel_view(const char *name, char *out, size_t n)
{
    char cmd[160];
    snprintf(cmd, sizeof cmd, "sudo -n grep -w '%s' /sys/kernel/debug/gpio", name);
    FILE *p = popen(cmd, "r");
    if (p == NULL || fgets(out, (int)n, p) == NULL) {
        if (p) pclose(p);
        out[0] = 0;
        return -1;
    }
    pclose(p);
    out[strcspn(out, "\n")] = 0;
    return 0;
}

int main(void)
{
    char v[256];
    int ok = 1, h, r_drv = -9, r_tool = -9;

    h = o1_gpio_open("NO_SUCH_LINE", 1, 0);
    printf("unknown line: %d (expect negative)\n", h);
    ok &= h < 0;

    h = o1_gpio_open("GPIO17", 1, 0);
    printf("GPIO17 output handle: %d\n", h);
    ok &= h >= 0;
    if (h >= 0) {
        o1_gpio_write(h, 1);
        usleep(1000);
        kernel_view("GPIO17", v, sizeof v);
        printf("after high: %s\n", v);
        ok &= strstr(v, "out hi") != NULL;
        o1_gpio_write(h, 0);
        usleep(1000);
        kernel_view("GPIO17", v, sizeof v);
        printf("after low:  %s\n", v);
        ok &= strstr(v, "out lo") != NULL;
        o1_gpio_close(h);
    }

    h = o1_gpio_open("GPIO27", 0, 0);
    if (h >= 0) {
        r_drv = o1_gpio_read(h);
        o1_gpio_close(h);
    }
    FILE *p = popen("gpioget $(gpiofind GPIO27)", "r");
    if (p != NULL) {
        if (fscanf(p, "%d", &r_tool) != 1) r_tool = -9;
        pclose(p);
    }
    printf("GPIO27 input, unconnected: block driver reads %d, gpioget reads %d (expect equal)\n", r_drv, r_tool);
    ok &= r_drv >= 0 && r_drv == r_tool;

    printf(ok ? "GPIO DRIVER CHECK PASSED\n" : "GPIO DRIVER CHECK FAILED\n");
    return ok ? 0 : 1;
}
