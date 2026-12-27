#!/bin/bash
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# Builds libgstmatroska.so for LG webOS 5 (GStreamer 1.14.4, 32-bit ARM) from LG's
# 1.14.4 matroska source + the Dolby Vision patch.
# Usage: ports/webos5/build.sh [output.so]
#   MATROSKA_SRC  LG's gst-plugins-good/gst/matroska (1.14.4, from LG's package
#                 "webOS 5.0 JO 1.0") with the patches/ diff applied
#   GST_SYSROOT   webOS 5 target sysroot with the 1.14.4 headers and libraries
#   STARFISH_SDK  starfish SDK 7.0.0 (as for webOS 22)
set -e
P=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$P/../.." && pwd)
SRC=${MATROSKA_SRC:?set MATROSKA_SRC}
SR=${GST_SYSROOT:?set GST_SYSROOT}
OUT=${1:-$REPO/out/plugins/gst-1.14.4/libgstmatroska.so}
DOVI_LIB=$REPO/out/libdovi/libdolby_vision.a
. ${STARFISH_SDK:-$HOME/tc/starfish}/environment-setup-ca9v1-starfishmllib32-linux-gnueabi >/dev/null 2>&1
mkdir -p "$(dirname "$OUT")"; OBJ=$(mktemp -d); trap 'rm -rf "$OBJ"' EXIT
# config.h: the one of webOS 22 with this version's numbers
sed -e 's/"1\.18\.2"/"1.14.4"/g' \
    -e 's#define LOCALEDIR .*#define LOCALEDIR "/usr/share/locale"#' \
    "$REPO/build/config.h" > "$OBJ/config.h"
# the headers of the webOS 5 sysroot must win over the SDK's -> list them first
CF="-I$SRC -I$OBJ -I$SR/usr/include/gstreamer-1.0 -I$SR/usr/include/glib-2.0 -I$SR/usr/lib/glib-2.0/include \
 -pipe -D_FILE_OFFSET_BITS=64 -Wall -O2 -g -fvisibility=hidden -fno-strict-aliasing -DG_DISABLE_CAST_CHECKS \
 -Wno-multichar -Wpointer-arith -fPIC -pthread -DHAVE_CONFIG_H"
# keep the build paths of this machine out of the binary (__FILE__, debug info); the last match wins
CF="$CF -ffile-prefix-map=$HOME=/build -ffile-prefix-map=$REPO=. -ffile-prefix-map=$SRC=matroska"
for f in ebml-read ebml-write matroska matroska-demux matroska-parse matroska-ids matroska-mux matroska-read-common webm-mux lzo; do
  $CC $CF -c "$SRC/$f.c" -o "$OBJ/$f.o"
done
# statx/gettid for libdovi: older glibc has neither
$CC $CF -c "$REPO/src/matroska/glibc-compat.c" -o "$OBJ/glibc-compat.o"
# C runtime from the SDK; the GStreamer/glib libraries of webOS 5 by explicit path, so that the
# SDK's 1.18.2 ones are never picked up and the sysroot's libc.so linker script is not read
GST=""
for l in gstpbutils-1.0 gstaudio-1.0 gstriff-1.0 gstvideo-1.0 gsttag-1.0 gstbase-1.0 gstreamer-1.0 gobject-2.0 glib-2.0; do
  GST="$GST $SR/usr/lib/lib$l.so"
done
$CC -shared -fPIC $LDFLAGS -Wl,-soname,libgstmatroska.so -o "$OUT" "$OBJ"/*.o \
  "$DOVI_LIB" -Wl,--exclude-libs,ALL -Wl,--gc-sections \
  -Wl,-rpath-link,"$SR/usr/lib" \
  $GST -lpthread -ldl -lgcc_s -lz -lbz2 -lm
$STRIP --strip-debug "$OUT"
echo "Built: $OUT"; file "$OUT" | cut -d: -f2 | cut -c1-70; sha256sum "$OUT"
