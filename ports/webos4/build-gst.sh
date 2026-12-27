#!/bin/bash
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# Prepares the webOS 4 build sysroot: LG's target sysroot (glibc 2.24, glib 2.48)
# plus GStreamer 1.14.1 core and the plugins-base libraries, built from LG's source
# (the sysroot package brings no GStreamer libraries). Needed once before build.sh;
# the libraries are only used for compiling, linking and the load check.
# Usage: LG_GST=<dir> ports/webos4/build-gst.sh
#   LG_GST  the "gst" folder of LG's open-source package "webOS 4.5 IO 4.0" (model
#           OLED65C97LA) with target_sysroot_dependencies.tar.gz and GST_v1.14.tar.gz
#   WORK, STARFISH_SDK  see env.sh
set -e
P=$(cd "$(dirname "$0")" && pwd)
D=${LG_GST:?set LG_GST}
. "$P/env.sh"
rm -rf "$S" "$W/src"
mkdir -p "$S" "$W/src"
tar -xzf "$D/target_sysroot_dependencies.tar.gz" -C "$S"
tar -xzf "$D/GST_v1.14.tar.gz" -C "$W/src" gstreamer gst-plugins-base
# libtool files point at the build machine of LG; plain -L/-l is enough
find "$S" -name '*.la' -delete

export PKG_CONFIG_SYSROOT_DIR="$S"
export PKG_CONFIG_LIBDIR="$S/usr/lib/pkgconfig:$S/usr/share/pkgconfig"
unset PKG_CONFIG_PATH
# flex, bison and m4 come with the SDK
export PATH="$PATH:$OECORE_NATIVE_SYSROOT/usr/bin"
export CPPFLAGS="" CFLAGS="-O2 -g $MAP" LDFLAGS="-Wl,-O1 -Wl,--as-needed"
# the glib code generators of the build machine are used. A current glib-mkenums
# keeps the "\#include" of the 1.14 Makefiles literally, so strip the backslash
mkdir -p "$W/bin"
cat >"$W/bin/glib-mkenums" <<'EOF'
#!/bin/sh
/usr/bin/glib-mkenums "$@" | sed 's/^\\#include/#include/'
EOF
chmod 755 "$W/bin/glib-mkenums"
# the source tarballs ship generated configure/Makefile.in: never regenerate them
MK="ACLOCAL=true AUTOCONF=true AUTOMAKE=true AUTOHEADER=true MAKEINFO=true \
 GLIB_MKENUMS=$W/bin/glib-mkenums GLIB_GENMARSHAL=/usr/bin/glib-genmarshal"
CONF="--host=$T --build=x86_64-linux-gnu --prefix=/usr \
 --disable-dependency-tracking --disable-gtk-doc --disable-introspection --disable-examples \
 --disable-valgrind --disable-static --disable-nls"
J=${JOBS:-8}

cd "$W/src/gstreamer"
CC="$CC" ./configure $CONF --disable-tests --disable-benchmarks --disable-debug \
  --without-unwind --without-dw >configure.out
for d in gst libs/gst/base; do
  make -j"$J" -C "$d" $MK >>make.out 2>&1 || { tail -30 make.out; exit 1; }
  make -C "$d" install DESTDIR="$S" $MK >>make.out 2>&1 || { tail -30 make.out; exit 1; }
done
make -C pkgconfig install DESTDIR="$S" $MK >>make.out 2>&1 || { tail -30 make.out; exit 1; }
find "$S" -name '*.la' -delete

cd "$W/src/gst-plugins-base"
CC="$CC" ./configure $CONF --disable-x --disable-xvideo --disable-xshm --disable-orc \
  --disable-opengl --disable-gles2 --disable-egl >configure.out
for d in gst-libs/gst/tag gst-libs/gst/video gst-libs/gst/audio gst-libs/gst/riff gst-libs/gst/pbutils; do
  make -j"$J" -C "$d" $MK >>make.out 2>&1 || { tail -30 make.out; exit 1; }
  make -C "$d" install DESTDIR="$S" $MK >>make.out 2>&1 || { tail -30 make.out; exit 1; }
  find "$S" -name '*.la' -delete
done
ls "$S"/usr/lib/libgst{reamer,base,video,audio,pbutils,riff,tag}-1.0.so.0.*
