# Security

## Reporting a vulnerability

Report it privately through GitHub's private vulnerability reporting ("Report a vulnerability" on the Security tab
of this repository). Do not open a public issue for it. Include the version, the affected file and the steps to
reproduce.

Fixes go into the next release; only the latest release gets them.

## What to know before deploying

- External mode listens on TCP port 17725 of the board and PIL on TCP port 17730. The UDP Receive block accepts
  datagrams from any sender, and Video Stream Send sends unencrypted images. This package adds no authentication or
  encryption to any of them. Use them on a trusted network, for example the USB link.
- The MQTT blocks use plain TCP without TLS. A user name and password set in a block are stored in the model and in
  the generated code.
- The start command runs `sudo -n setcap` on the built program, and models with the TIDL block restart themselves
  through `sudo -n`. Both rely on passwordless `sudo` for the SSH user. The setup pages show the simplest form,
  `NOPASSWD: ALL`, which suits a development board on a private link; on a shared or networked board, limit it to
  the commands the package runs.
- `board/61-o1-pwm.rules` gives every member of group `gpio` write access to the PWM outputs.
- The PWM and Digital Output blocks can drive motors. The safe stop covers the program's stop, crash and kill. It
  relies on a guardian process and does not act when that process is killed as well or when the kernel stops.
