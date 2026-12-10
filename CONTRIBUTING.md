# Contributing

Bug reports, board test results and pull requests are welcome.

## Reporting a problem

Use the bug report form. Give the MATLAB release and update, the host OS, the board image and `uname -a`, the model
(or a small one that shows the problem), the MATLAB output and `<executable>.log` from the board.

## Changing code

- Run `buildtool check` and `buildtool test` before a pull request. Both must pass.
- If the change touches a driver, the real-time main or the target definition, also run the board tests with a
  prepared board (`O1_BOARD=1`, optional `O1_IP`) and put the output in the pull request. Say which tests you ran.
- New blocks are MATLAB System objects in `toolbox/+o1` with their C driver in `toolbox/src`. The driver must build
  on the host as a stub, so host tests can build models that contain the block. Add the block to
  `o1_make_library.m`, regenerate `o1lib.slx` with it, and add a help page in `toolbox/doc/html`.
- After changing a help page or the README heading, run `buildtool doc`.
- Record what you tested and the result in `CHANGELOG.md` under the unreleased version.

## License of contributions

Contributions are accepted under the MIT license of this repository. Write new code yourself. Do not copy files that
ship with MATLAB (reference them through `$(MATLAB_ROOT)`), TI example code, or GPL code such as ArduPilot. Link
LGPL libraries dynamically and list them in `THIRD_PARTY_NOTICES.md`. Every source file carries the line
`Copyright (c) 2026 the t3-gemstone-o1-simulink authors. MIT license.` in its header comment.
