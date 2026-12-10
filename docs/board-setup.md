# Board setup

From a freshly flashed T3 Gemstone O1 to a first model. The requirements are in the [README](../README.md#requirements);
the help page "Hardware Setup" in MATLAB has the same steps.

## Steps

1. Install the build tools and libgpiod:

   ```sh
   sudo apt install build-essential cmake libgpiod-dev libasound2-dev
   ```

2. Allow key-based SSH login. `o1_connect` uses `~/.ssh/id_ed25519` and user `gemstone` by default:

   ```sh
   ssh-copy-id -i ~/.ssh/id_ed25519.pub gemstone@192.168.7.2
   ```

3. Passwordless `sudo` for the SSH user. Before the program starts, the start command runs
   `sudo -n setcap cap_sys_nice,cap_ipc_lock=ep` on it, so it may use real-time priority and locked memory. Models
   with the TIDL block restart themselves through `sudo -n`, because TIDL needs root on the O1. User `gemstone` on the
   tested image has passwordless `sudo`. Without it, models run at normal priority and a model with the TIDL block
   stops at start.

4. GPIO: the SSH user must be in group `gpio` (user `gemstone` is on the tested image). Lines are found by name
   (`GPIO17`, ...); `gpioinfo` lists them.

5. PWM: enable the overlay of each PWM pin in `/boot/uEnv.txt` and reboot. The overlay files are in
   `/boot/overlays` (for example `k3-am67a-t3-gem-o1-pwm-epwm0-gpio5-gpio14.dtbo`); the tested board had the overlays
   of ECAP0, ECAP1, ECAP2 and EPWM1 enabled. Then let group `gpio` write to the PWM sysfs files (export is root-only
   on the stock image) with the udev rule in this repository. Copy it to the board, for example with
   `scp board/61-o1-pwm.rules gemstone@192.168.7.2:`, and install it there:

   ```sh
   sudo install -m 0644 61-o1-pwm.rules /etc/udev/rules.d/
   sudo udevadm control --reload
   sudo udevadm trigger --subsystem-match=pwm --action=add
   ```

   | Pin | PWM unit |
   |---|---|
   | GPIO12, GPIO16, GPIO18 | ECAP0, ECAP1, ECAP2 |
   | GPIO5 / GPIO14 | EPWM0 A / B |
   | GPIO6 / GPIO13 | EPWM1 A / B |

6. IMU and barometer: the ICM-20948 is on `/dev/spidev0.3` and the LPS22DF on `/dev/spidev0.1` on the tested
   image. `/dev/spidev0.0` and `/dev/spidev0.2` (header SPI) need the overlay `k3-am67a-t3-gem-o1-spidev0-2cs.dtbo`.

7. Serial and I2C: the SSH user must be in groups `dialout` and `i2c` (`id` shows them; otherwise
   `sudo usermod -aG dialout,i2c gemstone` and log in again). The overlay `pwm-epwm0-gpio5-gpio14` disables the TX
   line of `/dev/ttyS3`; do not enable it when you use that port. `sudo apt install i2c-tools can-utils` adds the
   tools the board tests use. Audio and camera blocks need groups `audio` and `video`; `alsa-utils` and `v4l-utils`
   help to find the devices (`arecord -l`, `v4l2-ctl --list-devices`). USB cameras need the `uvcvideo` module
   (`modinfo uvcvideo`).

8. CAN: bring the interface up after every boot, for example
   `sudo ip link set can0 up type can bitrate 500000` (CAN FD: add `dbitrate 2000000 fd on`). The blocks do not set
   the bit rate. The CAN board test uses a virtual interface: `sudo modprobe vcan`.

9. TIDL: the TIDL-RT header and library come with the image (package `arm-tidl`). Networks must be compiled for the
   board's C7x firmware; see the TIDL inference block page.

10. Check the board from MATLAB. `o1_check_board` logs in, checks the items above and prints PASS or FAIL with the
    command that fixes each failure. It changes nothing on the board.

    ```matlab
    o1_check_board          % gemstone@192.168.7.2
    ```

## Header pins used by the blocks

| Pin | Signal | Blocks |
|---|---|---|
| 3, 5 | GPIO2 SDA, GPIO3 SCL (I2C bus 1) | I2C Controller Read and Write |
| 8, 10 | GPIO14 TX, GPIO15 RX (`/dev/ttyS3`) | Serial Read and Write |
| 11, 13 | GPIO17, GPIO27 | Digital Output, Digital Input (defaults) |
| 19, 21, 23 | GPIO10 MOSI, GPIO9 MISO, GPIO11 SCLK (SPI 0) | SPI Controller Transfer |
| 24, 26 | GPIO8 CS0 (`/dev/spidev0.0`), GPIO7 CS2 (`/dev/spidev0.2`) | SPI Controller Transfer |
| 29, 31 | GPIO5 (EPWM0 A), GPIO6 (EPWM1 A) | PWM |
| 32, 33 | GPIO12 (ECAP0), GPIO13 (EPWM1 B) | PWM |
| 36, 12 | GPIO16 (ECAP1), GPIO18 (ECAP2) | PWM |

GPIO14 is also EPWM0 B: with the overlay `pwm-epwm0-gpio5-gpio14` enabled, `/dev/ttyS3` has no TX line. Any other
header GPIO line can be used by name with the digital blocks.
