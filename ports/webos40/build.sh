#!/bin/bash
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# Builds libgstmatroska.so for LG webOS 4.0 (C8, GStreamer 1.12.0, 32-bit ARM,
# glibc 2.24) from LG's 1.12.0 matroska source + our DV patch. Needs build-gst.sh first.
# Usage: ports/webos40/build.sh [output.so]
#   MATROSKA_SRC  LG's gst-plugins-good/gst/matroska (1.12.0, from LG's package
#                 "webOS 4.0 GO 3.0") with 0001-webos40-matroska-dolby-vision.patch applied
#   DOVI_LIB      libdovi static library (default: see build/build-libdovi.sh)
#   WORK, STARFISH_SDK  see env.sh
set -e
P=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$P/../.." && pwd)
SRC=${MATROSKA_SRC:?set MATROSKA_SRC}
OUT=${1:-$REPO/out/plugins/gst-1.12.0/libgstmatroska.so}
DOVI_LIB=${DOVI_LIB:-$REPO/out/libdovi/libdolby_vision.a}
grep -q '^#define DOLBYHDR_P7_TO_P81' "$SRC/matroska-demux.h" || { echo "MATROSKA_SRC is not patched"; exit 1; }
. "$P/env.sh"
ls "$S"/usr/lib/libgstreamer-1.0.so.0.1200.0 >/dev/null || { echo "no GStreamer 1.12.0 in $S, run build-gst.sh"; exit 1; }
mkdir -p "$(dirname "$OUT")"; OBJ=$(mktemp -d); trap 'rm -rf "$OBJ"' EXIT
# LG's config.h names install folders of LG's build machine (LOCALEDIR ends up in the plugin)
sed -e 's|^#define LOCALEDIR .*|#define LOCALEDIR "/usr/share/locale"|' \
  -e 's|^#define PLUGINDIR .*|#define PLUGINDIR "/usr/lib/gstreamer-1.0"|' "$W/good-config.h" >"$OBJ/config.h"
CF="-I$SRC -I$OBJ -I$S/usr/include/gstreamer-1.0 -I$S/usr/include/glib-2.0 -I$S/usr/lib/glib-2.0/include \
 -pipe -D_FILE_OFFSET_BITS=64 -Wall -O2 -g -fno-strict-aliasing -DG_DISABLE_CAST_CHECKS \
 -DGST_USE_UNSTABLE_API -Wno-multichar -Wpointer-arith -feliminate-unused-debug-types -fPIC -pthread -DHAVE_CONFIG_H \
 $MAP -ffile-prefix-map=$SRC=matroska -ffile-prefix-map=$OBJ=obj"
for f in ebml-read ebml-write matroska matroska-demux matroska-parse matroska-ids matroska-mux matroska-read-common webm-mux lzo; do
  $CC $CF -c "$SRC/$f.c" -o "$OBJ/$f.o"
done
# statx/gettid for libdovi: glibc 2.24 has neither
$CC $CF -c "$REPO/src/matroska/glibc-compat.c" -o "$OBJ/glibc-compat.o"
# GStreamer 1.12 has no export attribute on the plugin descriptor (-fvisibility=hidden
# would hide it and the plugin would not register): export it like LG's libtool does
echo '{ global: gst_plugin_desc; local: *; };' >"$OBJ/plugin.map"
$CC -shared -fPIC -Wl,-O1 -Wl,--hash-style=gnu -Wl,--as-needed -Wl,-z,relro,-z,now \
  -Wl,--version-script="$OBJ/plugin.map" -Wl,-Bsymbolic-functions \
  -Wl,-soname,libgstmatroska.so -Wl,--no-undefined -o "$OUT" "$OBJ"/*.o \
  "$DOVI_LIB" -Wl,--exclude-libs,ALL -Wl,--gc-sections -lpthread -ldl -lgcc_s \
  -lgstpbutils-1.0 -lgstaudio-1.0 -lgstriff-1.0 -lgstvideo-1.0 -lgsttag-1.0 -lgstbase-1.0 -lgstreamer-1.0 \
  -lgobject-2.0 -lglib-2.0 -lz -lbz2 -lm
$STRIP --strip-debug "$OUT"
# the load check (dlopen) does not notice a missing descriptor
$T-readelf --dyn-syms -W "$OUT" | grep -qw gst_plugin_desc || { echo "gst_plugin_desc is not exported"; exit 1; }
echo "Built: $OUT"; file "$OUT" | cut -d: -f2 | cut -c1-70; sha256sum "$OUT"
