#!/bin/bash
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# Prepares the webOS 4.0 build sysroot from LG's open-source package: LG's target
# sysroot (glibc 2.24, glib 2.48) plus the GStreamer 1.12.0 core and plugins-base
# libraries and headers. The package's GStreamer sources are an already built tree,
# so LG's own libraries are taken from it and nothing is compiled here. Needed once
# before build.sh; the libraries are only used for compiling, linking and the load
# check.
# Usage: LG_GST=<dir> ports/webos40/build-gst.sh
#   LG_GST  folder with "gstreamer-src-new2.tar.gz" of LG's open-source package
#           "webOS 4.0 GO 3.0" (model OLED65C8LLA)
#   WORK    see env.sh
set -e
W=${WORK:-$HOME/bau/webos40}
S=$W/sysroot
D=${LG_GST:?set LG_GST}

rm -rf "$S" "$W/src"
mkdir -p "$S" "$W/src"
tar -xzf "$D/gstreamer-src-new2.tar.gz" -C "$W/src" \
  SRC/dependencies.tar.gz SRC/gstreamer SRC/gst-plugins-base SRC/gst-plugins-good
R=$W/src/SRC
tar -xzf "$R/dependencies.tar.gz" -C "$S"
# libtool files point at the build machine of LG; plain -L/-l is enough
find "$S" -name '*.la' -delete

INC=$S/usr/include/gstreamer-1.0/gst
mkdir -p "$INC/base"
cp -P "$R"/gstreamer/gst/.libs/libgstreamer-1.0.so* "$R"/gstreamer/libs/gst/base/.libs/libgstbase-1.0.so* "$S/usr/lib/"
cp "$R"/gstreamer/gst/*.h "$INC/"
cp "$R"/gstreamer/libs/gst/base/*.h "$INC/base/"
for l in video audio tag riff pbutils; do
  mkdir -p "$INC/$l"
  cp -P "$R/gst-plugins-base/gst-libs/gst/$l/.libs/libgst$l-1.0.so"* "$S/usr/lib/"
  cp "$R/gst-plugins-base/gst-libs/gst/$l"/*.h "$INC/$l/"
done
# LG's configure result of plugins-good, used by build.sh
cp "$R/gst-plugins-good/config.h" "$W/good-config.h"
ls "$S"/usr/lib/libgst{reamer,base,video,audio,pbutils,riff,tag}-1.0.so.0.*
