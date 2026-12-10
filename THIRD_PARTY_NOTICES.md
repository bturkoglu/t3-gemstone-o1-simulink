# Third-party notices

All code in this repository is under the MIT license (`LICENSE`). It contains no third-party source code. The build
and the program on the board use the software below, which stays where its owner distributes it.

## ICM-20948 register map references

`toolbox/src/o1_icm20948.c` was written from scratch. Its register addresses and bit fields were cross-checked
against two public register descriptions, read only, with no code copied:

- `icm20948.h` in T3 Gemstone's examples (<https://github.com/t3gemstone/examples>, folder `imu`), Apache-2.0.
- `ICM_20948_REGISTERS.h` in SparkFun's ICM-20948 Arduino library
  (<https://github.com/sparkfun/SparkFun_ICM-20948_ArduinoLibrary>), MIT.

## libgpiod

The Digital Output and Digital Input blocks call libgpiod 1.6. The library is licensed under LGPL-2.1-or-later. It
is installed on the board from Ubuntu (`libgpiod-dev`) and linked dynamically (`-lgpiod`) when a model is built
there. It is not part of this repository or its package.

## ALSA library

The ALSA Audio Capture and ALSA Audio Playback blocks call the ALSA library (`libasound2`, LGPL-2.1-or-later). It is
installed on the board from Ubuntu (`libasound2-dev`) and linked dynamically (`-lasound`) when a model with one of
these blocks is built there. It is not part of this repository or its package.

## TI TIDL runtime

The TIDL Inference block calls TI's public TIDL-RT C API: the header `itidl_rt.h` and the library
`libvx_tidl_rt.so` of the board's `arm-tidl` package (installed with the T3 Gemstone O1 image). Both are used on the
board at build and run time and are not redistributed. TI's license terms for that package apply to them.

## Files that ship with MATLAB

The build uses MathWorks files from the local MATLAB installation through `$(MATLAB_ROOT)`, for example
`rtiostream_tcpip.c` and `xcp_ext_mode.c` for external mode. They are never copied into this repository or its
package.

## JPEG tables

`toolbox/src/o1_jpeg.c` was written from the JPEG standard (ITU-T T.81 | ISO/IEC 10918-1). Its quantization and
Huffman tables are the example tables of Annex K of that standard. No libjpeg or libjpeg-turbo code was used.

## Linux DRM interface

The Video Display block uses the kernel's DRM/KMS interface through `<drm/drm.h>` and `<drm/drm_mode.h>` from the
board's `linux-libc-dev` package, at build time on the board. The headers are not copied into this repository.
