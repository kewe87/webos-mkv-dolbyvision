#!/bin/bash
# Builds LG's webOS 26 GStreamer 1.24.10 core + plugins-base (libraries only) for
# 32-bit ARM into a PRIVATE COPY of the SDK that ports/webos25/build-gst.sh prepared,
# so libgstmatroska can be compiled/linked against the real 1.24.10 headers+libs and
# load-checked off-device. The webOS 25 SDK itself is not touched.
#
# GLib and the other third-party libraries stay those of the webOS 25 SDK (GLib
# 2.72, glibc 2.35), both older than webOS 26's (GLib 2.78, glibc 2.39), so the
# plugin cannot pick up a symbol the TV does not have.
#
# Usage:
#   GST_CORE=<.../gstreamer> GST_BASE=<.../gst-plugins-base> ports/webos26/build-gst.sh
#     the two source folders from LG's "webOS26 WO 4.0" packages (model
#     OLED55C5PSA), packages/lib32-gstreamer1.0{,-plugins-base}-1.24.10-*.tar.gz
#   BASE_SDK      SDK prepared by ports/webos25/build-gst.sh  (default ~/tc/starfish9)
#   STARFISH_SDK  the copy to create                          (default ~/tc/starfish9-webos26)
#   GST_TOOLS     enabled = also build gst-launch-1.0/gst-inspect-1.0 (for tests)
set -e
CORE=${GST_CORE:?set GST_CORE}
BASE=${GST_BASE:?set GST_BASE}
BASE_SDK=${BASE_SDK:-$HOME/tc/starfish9}
SDK=${STARFISH_SDK:-$HOME/tc/starfish9-webos26}
ENVF=environment-setup-ca9v1-starfishmllib32-linux-gnueabi

grep -q "version *: *'1\.24\.10'" "$CORE/meson.build" || { echo "GST_CORE is not GStreamer 1.24.10"; exit 1; }
grep -q "version *: *'1\.24\.10'" "$BASE/meson.build" || { echo "GST_BASE is not gst-plugins-base 1.24.10"; exit 1; }
[ -f "$BASE_SDK/$ENVF" ] || { echo "no SDK in BASE_SDK ($BASE_SDK), run ports/webos25/build-gst.sh first"; exit 1; }
BASE_SDK=$(realpath "$BASE_SDK"); SDK=$(realpath -m "$SDK")
[ "$SDK" != "$BASE_SDK" ] || { echo "STARFISH_SDK must not be BASE_SDK"; exit 1; }

if [ ! -f "$SDK/.webos26-copy" ]; then
  [ ! -e "$SDK" ] || { echo "$SDK exists and is not a copy made by this script"; exit 1; }
  cp -a "$BASE_SDK" "$SDK"
  # the SDK's environment files carry absolute paths: point them at the copy
  python3 -B - "$BASE_SDK" "$SDK" <<'EOF'
import glob, sys
old, new = sys.argv[1], sys.argv[2]
for f in glob.glob(new + "/environment-setup-*") + glob.glob(new + "/site-config-*"):
    with open(f) as h:
        t = h.read()
    with open(f, "w") as h:
        h.write(t.replace(old, new))
EOF
  # drop webOS 25's GStreamer 1.24.0 so nothing can pick it up
  T=$SDK/sysroots/ca9v1-starfishmllib32-linux-gnueabi/usr
  rm -rf "$T/include/gstreamer-1.0" "$T/lib/gstreamer-1.0"
  rm -f "$T"/lib/libgst*.so* "$T"/lib/pkgconfig/gst*.pc
  touch "$SDK/.webos26-copy"
fi
. "$SDK/$ENVF" >/dev/null 2>&1
S=$SDKTARGETSYSROOT
case "$S" in "$SDK"/*) ;; *) echo "SDK environment does not point into $SDK"; exit 1;; esac
# glib tool variables in LG's .pc files resolve into the sysroot: point them at the host tools
mkdir -p "$S/usr/bin"
for t in glib-mkenums glib-genmarshal glib-compile-resources glib-compile-schemas gdbus-codegen; do
  [ -x /usr/bin/$t ] && ln -sf /usr/bin/$t "$S/usr/bin/$t"
done
TB=$OECORE_NATIVE_SYSROOT/usr/bin/arm-starfishmllib32-linux-gnueabi
X=$SDK/arm.cross
cat > "$X" <<EOC
[binaries]
c = ['$TB/arm-starfishmllib32-linux-gnueabi-gcc', '-march=armv7-a', '-mfloat-abi=softfp', '-mfpu=neon', '--sysroot=$S']
cpp = ['$TB/arm-starfishmllib32-linux-gnueabi-g++', '-march=armv7-a', '-mfloat-abi=softfp', '-mfpu=neon', '--sysroot=$S']
ar = '$TB/arm-starfishmllib32-linux-gnueabi-ar'
strip = '$TB/arm-starfishmllib32-linux-gnueabi-strip'
pkg-config = '/usr/bin/pkg-config'
[properties]
sys_root = '$S'
pkg_config_libdir = '$S/usr/lib/pkgconfig:$S/usr/share/pkgconfig'
[host_machine]
system = 'linux'
cpu_family = 'arm'
cpu = 'armv7'
endian = 'little'
EOC
unset CC CXX CFLAGS CXXFLAGS LDFLAGS CPPFLAGS PKG_CONFIG_PATH PKG_CONFIG_SYSROOT_DIR PKG_CONFIG_LIBDIR
export PKG_CONFIG_SYSROOT_DIR=$S
# host meson/ninja/python first; flex/bison/m4 from the SDK
HT=$SDK/hosttools; mkdir -p "$HT"
for t in flex bison m4; do ln -sf "$OECORE_NATIVE_SYSROOT/usr/bin/$t" "$HT/$t"; done
export PATH=/usr/bin:/bin:$HT
cd "$CORE"; rm -rf b
/usr/bin/meson setup b --cross-file "$X" -Dprefix=/usr -Dlibdir=lib -Dexamples=disabled -Dtests=disabled \
  -Dbenchmarks=disabled -Dtools="${GST_TOOLS:-disabled}" -Dintrospection=disabled -Ddoc=disabled -Dcheck=disabled \
  -Dlibunwind=disabled -Dlibdw=disabled -Dptp-helper=disabled -Dbash-completion=disabled -Dnls=disabled
ninja -C b; DESTDIR=$S ninja -C b install >/dev/null
cd "$BASE"; rm -rf b
/usr/bin/meson setup b --cross-file "$X" -Dprefix=/usr -Dlibdir=lib -Dauto_features=disabled -Dexamples=disabled \
  -Dtests=disabled -Dtools=disabled -Dintrospection=disabled -Ddoc=disabled -Dnls=disabled -Dorc=disabled
ninja -C b; DESTDIR=$S ninja -C b install >/dev/null
ls "$S"/usr/lib/libgst{reamer,base,video,audio,pbutils,riff,tag}-1.0.so.0.*
