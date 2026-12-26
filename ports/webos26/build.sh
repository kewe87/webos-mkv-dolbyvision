#!/bin/bash
# Builds libgstmatroska.so for LG webOS 26 (GStreamer 1.24.10, 32-bit ARM) from
# LG's webOS 26 matroska source (which already does Dolby Vision for profiles
# 4/5/8/9/10) + our profile 7 -> 8.1 conversion. Needs build-gst.sh first.
# Usage: ports/webos26/build.sh [output.so]
#   MATROSKA_SRC  LG's gst-plugins-good/gst/matroska from the "webOS26 WO 4.0" package
#                 (model OLED55C5PSA, packages/lib32-gstreamer1.0-plugins-good-1.24.10-*)
#                 with 0001-webos26-matroska-p7-to-p81.patch applied, or
#                 ports/webos25/apply-p7.py <dir> patches/0001-*.patch (same anchors)
#   STARFISH_SDK  SDK copy prepared by build-gst.sh (default ~/tc/starfish9-webos26)
#   DOVI_LIB      libdovi static library (build/build-libdovi.sh)
set -e
P=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$P/../.." && pwd)
SRC=${MATROSKA_SRC:?set MATROSKA_SRC}
OUT=${1:-$REPO/out/plugins/gst-1.24.10/libgstmatroska.so}
DOVI_LIB=${DOVI_LIB:-$REPO/out/libdovi/libdolby_vision.a}
grep -q '^#define DOLBYHDR_P7_TO_P81' "$SRC/matroska-demux.h" || { echo "MATROSKA_SRC is not patched"; exit 1; }
. "${STARFISH_SDK:-$HOME/tc/starfish9-webos26}"/environment-setup-ca9v1-starfishmllib32-linux-gnueabi >/dev/null 2>&1
S=$SDKTARGETSYSROOT
ls "$S"/usr/lib/libgstreamer-1.0.so.0.2410.0 >/dev/null || { echo "SDK has no GStreamer 1.24.10, run build-gst.sh"; exit 1; }
mkdir -p "$(dirname "$OUT")"; OBJ=$(mktemp -d); trap 'rm -rf "$OBJ"' EXIT
# the prefix maps keep build paths of this machine out of the binary
CF="-I$SRC -I$P -I$S/usr/include/gstreamer-1.0 -I$S/usr/include/glib-2.0 -I$S/usr/lib/glib-2.0/include \
 -pipe -D_FILE_OFFSET_BITS=64 -Wall -O2 -g -fvisibility=hidden -fno-strict-aliasing -DG_DISABLE_CAST_CHECKS \
 -Wno-multichar -Wpointer-arith -feliminate-unused-debug-types -fPIC -pthread -DHAVE_CONFIG_H \
 -ffile-prefix-map=$SRC=matroska -ffile-prefix-map=$S="
for f in ebml-read ebml-write gstmatroskaelement matroska matroska-demux matroska-parse matroska-ids matroska-mux matroska-read-common webm-mux lzo; do
  $CC $CF -c "$SRC/$f.c" -o "$OBJ/$f.o"
done
$CC $CF -c "$REPO/src/matroska/glibc-compat.c" -o "$OBJ/glibc-compat.o"
$CC -shared -fPIC $LDFLAGS -Wl,-soname,libgstmatroska.so -Wl,--no-undefined -o "$OUT" "$OBJ"/*.o \
  "$DOVI_LIB" -Wl,--exclude-libs,ALL -Wl,--gc-sections -lpthread -ldl -lgcc_s \
  -lgstpbutils-1.0 -lgstaudio-1.0 -lgstriff-1.0 -lgstvideo-1.0 -lgsttag-1.0 -lgstbase-1.0 -lgstreamer-1.0 \
  -lgobject-2.0 -lglib-2.0 -lz -lbz2 -lm
$STRIP --strip-debug "$OUT"
echo "Built: $OUT"; file "$OUT" | cut -d: -f2 | cut -c1-70; sha256sum "$OUT"
