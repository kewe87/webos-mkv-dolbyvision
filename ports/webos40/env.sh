# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# Sourced by build-gst.sh and build.sh: compiler setup for webOS 4.0.
# LG's own webOS 4.0 toolchain (starfish 4.0.0) is not needed: the compiler of the
# starfish SDK 7.0.0 is used with --sysroot on LG's webOS 4.0 sysroot, so everything
# is compiled and linked against that glibc (2.24). Float ABI softfp, as LG builds it.
#   WORK          build folder (default ~/bau/webos40)
#   STARFISH_SDK  starfish SDK 7.0.0 (as for webOS 22)
W=${WORK:-$HOME/bau/webos40}
S=$W/sysroot
T=arm-starfishmllib32-linux-gnueabi
. "${STARFISH_SDK:-$HOME/tc/starfish}"/environment-setup-ca9v1-starfishmllib32-linux-gnueabi >/dev/null 2>&1
# startup files and libgcc of the SDK's compiler; libc and libgcc_s come from $S
GCCLIB=$(dirname "$($T-gcc --sysroot="$SDKTARGETSYSROOT" -march=armv7-a -mfloat-abi=softfp -mfpu=neon -print-libgcc-file-name)")
[ -f "$GCCLIB/crtbeginS.o" ] || { echo "compiler runtime not found in $GCCLIB"; exit 1; }
CC="$T-gcc -mthumb -mfpu=neon -mfloat-abi=softfp -mcpu=cortex-a9 --sysroot=$S -B$GCCLIB/ -L$GCCLIB"
STRIP=$T-strip
# keep the build paths of this machine out of the binaries (__FILE__ and debug info)
MAP="-ffile-prefix-map=$W/= -ffile-prefix-map=$HOME=/build"
