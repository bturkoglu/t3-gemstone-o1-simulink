/*
 * imu_check.c - board test of toolbox/src/o1_icm20948.c without Simulink.
 * Build and run on the O1 (board at rest):
 *   gcc -O2 -Wall -I ../../toolbox/src imu_check.c ../../toolbox/src/o1_icm20948.c -lm -o imu_check && ./imu_check
 * For each accelerometer range (+-2 g and +-16 g) it reads 1000 samples at 1 kHz and checks: |a| near 9.81 m/s^2,
 * gyro mean near zero, a plausible die temperature, samples that change (not a stuck register) and the read time.
 * MIT license.
 */
#include <math.h>
#include <stdio.h>
#include <time.h>

#include "o1_icm20948.h"

static double now_s(void)
{
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return (double)t.tv_sec + 1e-9 * (double)t.tv_nsec;
}

static int run(int accel_fs, const char *label)
{
    const int n = 1000;
    double a[3], g[3], temp, prev0 = 1e9, sum_norm = 0, sum_norm2 = 0, sum_g[3] = {0, 0, 0}, sum_t = 0, max_read = 0;
    int changed = 0, errors = 0, i, k, ok;
    int h = o1_imu_open("/dev/spidev0.3", 7000000, accel_fs, 3, 0, 0, 0);
    if (h < 0) {
        printf("%s: open failed (%d)\n", label, h);
        return 0;
    }
    struct timespec due;
    clock_gettime(CLOCK_MONOTONIC, &due);
    for (i = 0; i < n; i++) {
        due.tv_nsec += 1000000;
        if (due.tv_nsec >= 1000000000) {
            due.tv_nsec -= 1000000000;
            due.tv_sec++;
        }
        clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &due, NULL);
        double t0 = now_s();
        int rc = o1_imu_read(h, a, g, &temp);
        double dt = now_s() - t0;
        if (dt > max_read) max_read = dt;
        if (rc != 0) {
            errors++;
            continue;
        }
        double nrm = sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]);
        sum_norm += nrm;
        sum_norm2 += nrm * nrm;
        for (k = 0; k < 3; k++) sum_g[k] += g[k];
        sum_t += temp;
        if (a[0] != prev0) changed++;
        prev0 = a[0];
    }
    o1_imu_close(h);
    int m = n - errors;
    double mean = sum_norm / m, sd = sqrt(fmax(0.0, sum_norm2 / m - mean * mean));
    printf("%s: %d samples, %d errors, |a| mean %.3f m/s^2 (sd %.3f), gyro mean [%.4f %.4f %.4f] rad/s, "
           "temp %.1f C, changed %d/%d, max read %.1f us\n",
           label, m, errors, mean, sd, sum_g[0] / m, sum_g[1] / m, sum_g[2] / m, sum_t / m, changed, m, max_read * 1e6);
    ok = errors == 0 && fabs(mean - 9.81) < 0.5 && sd > 0 && fabs(sum_g[0] / m) < 0.1 && fabs(sum_g[1] / m) < 0.1 &&
         fabs(sum_g[2] / m) < 0.1 && sum_t / m > 10 && sum_t / m < 80 && changed > n / 2;
    return ok;
}

int main(void)
{
    int ok = run(0, "+-2 g ") & run(3, "+-16 g");
    printf(ok ? "IMU DRIVER CHECK PASSED\n" : "IMU DRIVER CHECK FAILED\n");
    return ok ? 0 : 1;
}
