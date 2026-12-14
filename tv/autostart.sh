#!/bin/sh
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# webos-mkv-dolbyvision: overlays LG's matroska demuxer with the patched one
# via a bind mount. RAM only - LG's files are never modified; a reboot without
# this script restores the original.
#
# Disable: touch /media/developer/mkvdv/disable  (then reboot)
# Disable only the profile 7 -> 8.1 conversion: touch /media/developer/mkvdv/disable-p7

DIR=/media/developer/mkvdv
TARGET=/usr/lib/gstreamer-1.0/libgstmatroska.so
LOG=/tmp/mkvdv-autostart.log
LINK=/var/lib/webosbrew/init.d/40-mkv-dolbyvision

md5_of() { md5sum < "$1" | cut -d' ' -f1; }

# Installed from the Homebrew app (app-dir names its folder): the patch lives only as
# long as the app. If the app was uninstalled, do not activate; if that is certain,
# remove the patch and this script with it. No marker, empty or "manual" (SSH install)
# changes nothing. Everything happens inside this function, ending in exit, so the shell
# never has to read from the file after it has deleted itself.
app_gone() {
  m=$(cat "$DIR/app-dir" 2>/dev/null)
  case "$m" in ''|manual) return 0 ;; esac
  [ -f "$m/appinfo.json" ] && return 0
  case "$m" in
    */usr/palm/applications/io.github.kewe87.mkvdv) ;;
    *) echo "app-dir is not an app path ($m) - not activated" > "$LOG"; exit 0 ;;
  esac
  # the app folder's parent is missing: the disk may just not be mounted yet - keep everything
  [ -d "${m%/*}" ] || { echo "app folder not reachable ($m) - not activated" > "$LOG"; exit 0; }
  # someone's overlay is active already: leave it, and its files, alone
  grep -q " $TARGET " /proc/self/mountinfo && return 0
  rm -f "$LINK"
  rm -rf "$DIR"
  echo "app removed ($m) - patch removed on $(date)" > "$LOG"
  exit 0
}
app_gone

if [ -f "$DIR/disable" ]; then
  echo "disabled ($DIR/disable exists)" > "$LOG"; exit 0
fi
if grep -q " $TARGET " /proc/self/mountinfo; then
  # every build of ours carries this string; anything else is another mod's overlay
  if grep -q 'matroska-dv.log' "$TARGET" 2>/dev/null; then
    echo "already active" > "$LOG"
  else
    echo "another mod already overlays $TARGET - not activated" > "$LOG"
  fi
  exit 0
fi
# Only overlay LG originals the build is known to be compatible with
# (supported-originals.local: accepted on this TV with "ctl.sh enable --force")
if ! cat "$DIR/supported-originals.md5" "$DIR/supported-originals.local" 2>/dev/null \
    | grep -q "^$(md5_of "$TARGET")"; then
  echo "unknown original $(md5_of "$TARGET") - not activated (see README)" > "$LOG"; exit 0
fi
if [ ! -f "$DIR/libgstmatroska.so.md5" ] || [ "$(md5_of "$DIR/libgstmatroska.so")" != "$(cat "$DIR/libgstmatroska.so.md5")" ]; then
  echo "replacement missing or damaged - not activated" > "$LOG"; exit 0
fi

if mount --bind "$DIR/libgstmatroska.so" "$TARGET"; then
  echo "active since $(date)" > "$LOG"
else
  echo "bind mount failed" > "$LOG"
fi
exit 0
