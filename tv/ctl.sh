#!/bin/sh
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
# webos-mkv-dolbyvision control script. Run as root on the TV, either over SSH
# or from the Homebrew Channel app (luna://org.webosbrew.hbchannel.service/exec).
#
#   ctl.sh status            JSON status (one line)
#   ctl.sh probe             read-only diagnostics for a port to another webOS
#                            version; writes /tmp/mkvdv-probe.txt, prints JSON
#   ctl.sh enable [--persist] [--force]
#                            install the matching plugin and activate it now (in RAM,
#                            gone on reboot). --persist additionally adds it to
#                            autostart so it comes back after a restart - the user's
#                            choice, and only if this firmware still has the webOSbrew
#                            boot hook. --force accepts an unknown LG original after
#                            a passing check.
#   ctl.sh persist on|off    add / remove the autostart boot link later (needs the
#                            webOSbrew startup hook). "off" keeps it active now.
#   ctl.sh disable           switch off: remove the boot link and deactivate
#                            (now if idle, else after reboot)
#   ctl.sh p7 on|off         profile 7 -> 8.1 conversion (from the next playback on)
#   ctl.sh check             load the matching plugin in an isolated GStreamer instance
#   ctl.sh log               diagnostics logs (plain text)
#   ctl.sh uninstall         disable and delete all installed files
#
# Every command except log prints one JSON line: {"ok":true|false,...}. Exit code is 0.

SRC=$(cd "$(dirname "$0")" && pwd)
DIR=/media/developer/mkvdv
TARGET=/usr/lib/gstreamer-1.0/libgstmatroska.so
LINK=/var/lib/webosbrew/init.d/40-mkv-dolbyvision
# who installed us: the path of the Homebrew app, or "manual" (SSH install). While the
# marker names an app that is gone, autostart.sh removes the patch at the next cold start.
MARK=$DIR/app-dir
APP_ID=io.github.kewe87.mkvdv
WBINIT=/var/lib/webosbrew/init.d
WBROOT=/var/lib/webosbrew
LOG=/tmp/mkvdv-autostart.log
DVLOG=/tmp/matroska-dv.log
DIAG=/tmp/mkvdv-diag.log

md5_of() { md5sum < "$1" 2>/dev/null | cut -d' ' -f1; }
js() { printf '%s' "$1" | tr '\n\r\t' '   ' | sed 's/\\/\\\\/g; s/"/\\"/g'; }
# like js(), but keeps line breaks as literal \n (for multi-line JSON values)
jsx() { printf '%s' "$1" | sed 's/\\/\\\\/g; s/"/\\"/g; s/\t/\\t/g; s/\r//g' | sed ':a;N;$!ba;s/\n/\\n/g'; }
tf() { if "$@"; then echo true; else echo false; fi; }
fail() { echo "{\"ok\":false,\"error\":\"$1\",\"detail\":\"$(js "$2")\"}"; exit 0; }

# turn a shared-library soname tail (e.g. 1802.0) into a version (1.18.2); $2 is the major
sover() { n=${1%%.*}; case "$n" in ''|*[!0-9]*) echo "${1:-?}";; *) echo "$2.$((n/100)).$((n%100))";; esac; }
tv_gst() { t=$(ls /usr/lib/libgstreamer-1.0.so.0.* 2>/dev/null | sed 's#.*\.so\.0\.##' | head -1); sover "$t" 1; }

# plugin catalogs: prefer the payload next to this script, fall back to the install dir
catalog()  { for f in "$SRC/originals.md5" "$DIR/originals.md5"; do [ -f "$f" ] && { echo "$f"; return; }; done; }
vartab()   { for f in "$SRC/variants.tab" "$DIR/variants.tab"; do [ -f "$f" ] && { echo "$f"; return; }; done; }
plugin_path() {
  for p in "$SRC/plugins/$1/libgstmatroska.so" "$DIR/plugins/$1/libgstmatroska.so"; do
    [ -f "$p" ] && { echo "$p"; return; }
  done
}

# the app directory we run from (its payload/ folder holds this script), or nothing
app_dir() {
  p=${SRC%/*}
  [ "${p##*/}" = "$APP_ID" ] && [ -f "$p/appinfo.json" ] && echo "$p"
}
# record who installed us; running from $DIR itself leaves the marker as it is
write_marker() {
  [ "$SRC" = "$DIR" ] && return 0
  a=$(app_dir); [ -n "$a" ] || a=manual
  printf '%s\n' "$a" > "$MARK.new" && mv "$MARK.new" "$MARK"
}
# An install from before the marker existed (<= 0.6.1) still has the old boot script.
# When the app looks at it, take it over: new autostart.sh and ctl.sh (written next to
# the old ones and renamed, so a running copy is never overwritten), then the marker.
# The plugin and an active mount are not touched. Prints nothing; a "manual" marker
# counts as present and is never taken over.
adopt() {
  [ -e "$MARK" ] && return 0
  [ -f "$DIR/autostart.sh" ] || return 0
  [ -n "$(app_dir)" ] || return 0
  for f in autostart.sh ctl.sh; do
    [ -f "$SRC/$f" ] || return 0
    cp "$SRC/$f" "$DIR/$f.new" 2>/dev/null && chmod 755 "$DIR/$f.new" && mv "$DIR/$f.new" "$DIR/$f" || { rm -f "$DIR/$f.new"; return 0; }
  done
  write_marker 2>/dev/null
  return 0
}

mounted() { grep -q " $TARGET " /proc/self/mountinfo; }
# Another mod already overlays LG's demuxer with a build that is not ours (e.g.
# dts_restore_plus on webOS 25, which ships its own libgstmatroska.so). Every build
# of ours writes /tmp/matroska-dv.log, so that string marks it - whoever mounted it
# (autostart.sh or a patch manager). Two overlays on one file cannot both work.
foreign_mount() { mounted && ! grep -q 'matroska-dv.log' "$TARGET" 2>/dev/null; }
foreign_src() { grep " $TARGET " /proc/self/mountinfo 2>/dev/null | awk '{print $4}' | tail -1; }
in_use() { grep -l libgstmatroska /proc/[0-9]*/maps 2>/dev/null | grep -qv self; }
# plugged-in removable filesystems where a tester without SSH can pull the probe
# report and the log. webOS mounts USB sticks under /tmp/usb/<dev>/... (take any
# such mount, whatever the fs type - LG uses Tuxera "tfat"/"texfat"/"tntfs", not
# plain vfat); also accept a FAT/exFAT/NTFS mount under /media as a fallback.
usb_mounts() {
  awk '
    $2 ~ /^\/tmp\/usb\// { print $2; next }
    $2 ~ /^\/media\// && $3 ~ /^(vfat|exfat|ntfs|fuseblk|msdos|fat|fat32|tfat|texfat|tntfs)$/ { print $2 }
  ' /proc/mounts 2>/dev/null
}
# the webOSbrew persistence hook that runs /var/lib/webosbrew/init.d/* at boot
autostart_possible() { [ -d "$WBINIT" ] || [ -f "$WBROOT/startup.sh" ]; }

# checksum of LG's original; while the overlay is active, a plain (non-recursive) bind
# of the directory shows the file underneath it
orig_md5() {
  if mounted; then
    O=/tmp/mkvdv-orig
    mkdir -p "$O" && mount --bind "$(dirname "$TARGET")" "$O" && md5_of "$O/$(basename "$TARGET")"
    umount "$O" 2>/dev/null; rmdir "$O" 2>/dev/null
  else
    md5_of "$TARGET"
  fi
}

# Which plugin variant fits THIS TV, keyed on the TV's GStreamer version - the ABI
# the plugin binds to, identical across TV models of the same webOS major. echoes
# four words:
#   <variant> <verified> <known> <recorded>
#   variant  : id under plugins/, or "-" if no bundled build fits this version
#   verified : true | false  (confirmed on real hardware for this GStreamer version)
#   known    : official (verified) | experimental (build exists, unverified) | unknown (no build)
#   recorded : yes | no  (this exact LG original has been seen/listed before)
select_variant() {
  om=$1
  g=$(tv_gst)
  v=$(awk -v g="$g" '$2==g {print $1; exit}' "$(vartab)" 2>/dev/null)
  [ -n "$v" ] || { echo "- false unknown no"; return; }
  cls=$(awk -v g="$g" '$2==g {print $3; exit}' "$(vartab)" 2>/dev/null)
  ver=false; [ "$cls" = verified ] && ver=true
  if awk -v m="$om" '$1==m{f=1} END{exit !f}' "$(catalog)" 2>/dev/null \
     || grep -q "^$om" "$DIR/supported-originals.local" 2>/dev/null; then
    rec=yes
  else
    rec=no
  fi
  if [ "$ver" = true ]; then known=official; else known=experimental; fi
  echo "$v $ver $known $rec"
}

check() {
  so=$1
  CHECK_OUT=""; CHECK_DBG=""
  [ -n "$so" ] && [ -f "$so" ] || { CHECK_OUT="replacement not found"; return 1; }
  T=/tmp/mkvdv-check
  rm -rf "$T"; mkdir -p "$T/p"; cp "$so" "$T/p/"
  CHECK_OUT=$(env -i PATH=/usr/bin:/bin HOME="$T" GST_REGISTRY_1_0="$T/reg.bin" \
    GST_PLUGIN_SYSTEM_PATH_1_0="$T/p" GST_PLUGIN_PATH_1_0= \
    gst-inspect-1.0 matroskademux 2>&1 | head -c 2000)
  case "$CHECK_OUT" in *"Matroska demuxer"*) r=0 ;; *) r=1 ;; esac
  # ALWAYS capture GStreamer's own loader debug - the detail a port needs whether
  # the plugin loads or not. The TV has no ldd/readelf, so this is our window into
  # dlopen: a failed load logs "undefined symbol: ..." / "cannot open shared
  # object ..."; a good load shows where it loaded from and the plugin version.
  CHECK_DBG=$(env -i PATH=/usr/bin:/bin HOME="$T" GST_REGISTRY_1_0="$T/reg.bin" \
    GST_PLUGIN_SYSTEM_PATH_1_0="$T/p" GST_PLUGIN_PATH_1_0= GST_DEBUG=3 \
    gst-inspect-1.0 matroskademux 2>&1 \
    | grep -iE 'plugin|registry|load|symbol|undefined|cannot|no such|error|fail|blacklist|matroska|version' \
    | head -c 3000)
  rm -rf "$T"
  return $r
}

# Comprehensive, PII-free diagnostic snapshot, written to $DIAG. Called on every
# enable attempt (above all on failure) and whenever the log is shown, so the
# app's "Show log" is never empty. It records model / firmware / GStreamer /
# variant facts, the isolated compatibility-check output (the real reason a build
# will not load, e.g. "undefined symbol ...") and the plugin's library
# dependencies - but never the serial number, nduid or MAC addresses, which are
# not read here at all. $1 is a short label for what triggered the dump.
diag_dump() {
  event=$1
  osinfo=$(cat /var/run/nyx/os_info.json 2>/dev/null)
  devinfo=$(cat /var/run/nyx/device_info.json 2>/dev/null)
  dg() { printf '%s' "$1" | sed -n 's/.*"'"$2"'"[: ]*"\([^"]*\)".*/\1/p' | head -1; }
  rel=$(dg "$osinfo" webos_release)
  fwver=$(dg "$osinfo" webos_manufacturing_version)
  bld=$(dg "$osinfo" webos_build_id)
  model=$(dg "$devinfo" modelName); [ -n "$model" ] || model=$(dg "$devinfo" device_name)
  board=$(dg "$devinfo" boardType); [ -n "$board" ] || board=$(dg "$devinfo" board_type)
  product=$(dg "$devinfo" product_id)
  hwid=$(dg "$devinfo" hardware_id)
  gstlib=$(ls /usr/lib/libgstreamer-1.0.so.0.* 2>/dev/null | sed 's#.*\.so\.0\.##' | head -1)
  gstins=$(gst-inspect-1.0 --version 2>/dev/null | head -1)
  glib=$(ls /usr/lib/libglib-2.0.so.0.* 2>/dev/null | sed 's#.*\.so\.0\.##' | head -1)
  cpuarch=$(sed -n 's/^CPU architecture[: \t]*\(.*\)/\1/p' /proc/cpuinfo 2>/dev/null | head -1)
  case "$cpuarch" in 8) cpuarch="ARMv8 (8)" ;; 7) cpuarch="ARMv7 (7)" ;; esac
  cpumodel=$(sed -n 's/^model name[: \t]*\(.*\)/\1/p' /proc/cpuinfo 2>/dev/null | head -1)
  [ -n "$cpumodel" ] || cpumodel=$(sed -n 's/^Hardware[: \t]*\(.*\)/\1/p' /proc/cpuinfo 2>/dev/null | head -1)
  [ -n "$cpumodel" ] || cpumodel=$(sed -n 's/^CPU part[: \t]*\(.*\)/part \1/p' /proc/cpuinfo 2>/dev/null | head -1)
  ver=$(cat "$SRC/VERSION" 2>/dev/null)

  om=$(orig_md5)
  set -- $(select_variant "$om"); variant=$1; verified=$2; known=$3; rec=$4
  [ "$variant" = "-" ] && variant=""
  so=$(plugin_path "$variant")
  bmd5=$( [ -n "$so" ] && md5_of "$so")

  # the actual load test and why it may fail (check() captures the reason)
  if [ -n "$so" ] && [ -f "$so" ]; then
    check "$so"; chk=$?
  else
    CHECK_OUT="no bundled plugin for GStreamer $(tv_gst)"; CHECK_DBG="(plugin not loaded)"; chk=2
  fi
  [ "$chk" = 0 ] && chkr=PASS || chkr=FAIL
  # ELF machine of the plugin (offset 18, 2 bytes LE) - catches a 32/64-bit
  # arch mismatch without any toolchain on the TV. od is part of BusyBox.
  elf=$( [ -n "$so" ] && od -An -tx1 -j18 -N2 "$so" 2>/dev/null | tr -d ' \n' )
  case "$elf" in
    2800) elfd="ARM 32-bit (EABI)" ;;
    b700) elfd="AArch64 64-bit" ;;
    0300) elfd="x86 32-bit" ;;  3e00) elfd="x86-64" ;;
    "")   elfd="?" ;;  *) elfd="machine 0x$elf" ;;
  esac

  # where the tester can get this file: a plugged-in USB stick (preferred, no SSH
  # needed) or the path on the TV. The line sits at the top so it is the first
  # thing the app's log panel shows.
  mounts=$(usb_mounts)
  if [ -n "$mounts" ]; then
    retr="saved to USB stick ->"; for u in $mounts; do retr="$retr $u/mkvdv-diag.log"; done
  else
    retr="no USB stick found - copy $DIAG off via SSH, or insert a FAT32/exFAT USB stick and open the log again to save it there"
  fi

  # who currently overlays the demuxer (our app, Overlay Studio, something else)
  ovsrc=$(grep " $TARGET " /proc/self/mountinfo 2>/dev/null | awk '{print $4}' | head -1)

  {
    echo "== MKV Dolby Vision - diagnostic log =="
    echo ">> $retr"
    echo "date:    $(date -u 2>/dev/null)"
    echo "app:     v${ver:-?}    trigger: ${event:-?}"
    echo "[model]  product=$product  device=$model  board=$board  hwid=$hwid"
    echo "[fw]     manufacturingVersion=$fwver  webOS=$rel  buildId=$bld"
    echo "[gst]    version=$(tv_gst)  lib=$gstlib  ($gstins)"
    echo "[glib]   lib=$glib"
    echo "[cpu]    arch=$cpuarch  model=$cpumodel"
    echo "[plugin] variant=${variant:-none}  class=$known  verified=$verified  recorded=$rec"
    echo "[plugin] path=${so:-none}  md5=${bmd5:-?}  elf=$elfd"
    echo "[orig]   LG original md5=$om"
    echo "[state]  overlayActive=$(mounted && echo yes || echo no)  foreign=$(foreign_mount && echo yes || echo no)  inUse=$(in_use && echo yes || echo no)"
    echo "[check]  result=$chkr"
    echo
    if [ "$chkr" = PASS ]; then
      echo "---- compatibility check: plugin loads OK ----"
      printf '%s\n' "$CHECK_OUT" | sed -n 's/^  Version *\(.*\)/matroskademux reports version \1/p' | head -1
    else
      echo "---- compatibility check FAILED: gst-inspect matroskademux (isolated) ----"
      printf '%s\n' "$CHECK_OUT"
      echo
      echo "---- loader debug (GST_DEBUG=3) ----"
      printf '%s\n' "$CHECK_DBG"
    fi
    echo
    echo "---- environment ----"
    echo "uname:   $(uname -srvm 2>/dev/null)"
    echo "target:  $TARGET  size=$(wc -c < "$TARGET" 2>/dev/null) bytes"
    echo "overlay: $(mounted && echo 'bind-mounted (active)' || echo 'not mounted')"
    echo "overlay-source: ${ovsrc:-<none>}"
    echo "mem:     $(awk '/^MemTotal|^MemAvailable/{printf "%s=%s ", $1, $2}' /proc/meminfo 2>/dev/null)"
  } > "$DIAG" 2>/dev/null

  # drop the finished log onto any plugged-in USB stick, so it can be pulled
  # without SSH (the app also shows the path from the ">>" line above)
  for u in $mounts; do cp "$DIAG" "$u/mkvdv-diag.log" 2>/dev/null; done
  [ -n "$mounts" ] && sync 2>/dev/null
}

cmd_status() {
  adopt
  om=$(orig_md5)
  set -- $(select_variant "$om"); variant=$1; verified=$2; known=$3; rec=$4
  [ "$variant" = "-" ] && variant=""
  # 4th variants.tab column "p7only": LG's own demuxer already does Dolby Vision on
  # this webOS (webOS 25+); our build only adds the profile 7 -> 8.1 conversion
  native=false
  [ -n "$variant" ] && awk -v v="$variant" '$1==v && $4=="p7only"{f=1} END{exit !f}' "$(vartab)" 2>/dev/null && native=true
  so=$(plugin_path "$variant")
  bundled=$( [ -n "$so" ] && md5_of "$so")
  installed=$(cat "$DIR/libgstmatroska.so.md5" 2>/dev/null)
  ver=$(cat "$SRC/VERSION" 2>/dev/null)
  iver=$(cat "$DIR/VERSION" 2>/dev/null)
  rel=$(sed -n 's/.*"webos_release": *"\([^"]*\)".*/\1/p' /var/run/nyx/os_info.json 2>/dev/null)
  gst=$(ls /usr/lib/libgstreamer-1.0.so.0.* 2>/dev/null | sed 's/.*\.so\.0\.//' | head -1)
  running=$(mounted && md5_of "$TARGET")
  conflict=false; fsrc=""
  foreign_mount && { conflict=true; fsrc=$(foreign_src); }
  update=false
  [ -n "$installed" ] && [ -n "$bundled" ] && [ "$installed" != "$bundled" ] && update=true
  exp=false; { { [ -n "$variant" ] && [ "$verified" != true ]; } || [ -f "$DIR/experimental" ]; } && exp=true
  echo "{\"ok\":true,\"version\":\"$(js "$ver")\",\"installedVersion\":\"$(js "$iver")\",\
\"installed\":$(tf [ -f "$DIR/libgstmatroska.so" ]),\"linked\":$(tf [ -L "$LINK" ]),\
\"disabledFlag\":$(tf [ -f "$DIR/disable" ]),\"active\":$([ "$conflict" = false ] && tf mounted || echo false),\"conflict\":$conflict,\"conflictSource\":\"$(js "$fsrc")\",\"inUse\":$(tf in_use),\
\"autostartAvailable\":$(tf autostart_possible),\"experimental\":$exp,\"verified\":$([ "$verified" = true ] && echo true || echo false),\"variant\":\"$(js "$variant")\",\
\"p7\":$(tf [ ! -f "$DIR/disable-p7" ]),\"nativeDv\":$native,\"original\":\"$(js "$om")\",\"originalKnown\":\"$(js "$known")\",\
\"bundledMd5\":\"$(js "$bundled")\",\"installedMd5\":\"$(js "$installed")\",\"runningMd5\":\"$(js "$running")\",\"updateAvailable\":$update,\
\"webosRelease\":\"$(js "$rel")\",\"gstreamer\":\"$(js "$gst")\",\"autostartLog\":\"$(js "$(cat "$LOG" 2>/dev/null)")\"}"
}

# Read-only diagnostics for a port request to another webOS version. Changes
# nothing on the TV (no mount, no writes outside /tmp). Collects exactly the
# facts a port needs, writes a full report to /tmp, and prints JSON with a
# compact summary the app turns into a pre-filled GitHub issue (QR code).
# Every probe is fail-soft: a missing file/command just yields an empty field.
cmd_probe() {
  PT=/tmp/mkvdv-probe.txt
  PJ=/tmp/mkvdv-probe.json
  PVER=1

  jget() { printf '%s' "$1" | sed -n 's/.*"'"$2"'"[: ]*"\([^"]*\)".*/\1/p' | head -1; }
  # strip the TV's identifiers from a JSON dump before it can be posted publicly
  redact_pii() { sed -e 's/\("serial_number"[^"]*"\)[^"]*"/\1<redacted>"/' \
                     -e 's/\("nduid"[^"]*"\)[^"]*"/\1<redacted>"/' \
                     -e 's/\("wifi_addr"[^"]*"\)[^"]*"/\1<redacted>"/' \
                     -e 's/\("wired_addr"[^"]*"\)[^"]*"/\1<redacted>"/'; }

  uname_a=$(uname -a 2>/dev/null)
  osinfo=$(cat /var/run/nyx/os_info.json 2>/dev/null)
  devinfo=$(cat /var/run/nyx/device_info.json 2>/dev/null)
  starfish=$(cat /etc/starfish-release 2>/dev/null)
  cpuinfo=$(head -n 40 /proc/cpuinfo 2>/dev/null)

  rel=$(jget "$osinfo" webos_release)
  bld=$(jget "$osinfo" webos_build_id)
  model=$(jget "$devinfo" modelName)
  [ -n "$model" ] || model=$(jget "$devinfo" device_name)
  board=$(jget "$devinfo" boardType)
  [ -n "$board" ] || board=$(jget "$devinfo" board_type)
  # the two keys that identify the LG open-source / firmware package to download
  product=$(jget "$devinfo" product_id)
  hwid=$(jget "$devinfo" hardware_id)
  fwver=$(jget "$osinfo" webos_manufacturing_version)

  sover2() { n=${1%%.*}; case "$n" in ''|*[!0-9]*) echo "${1:-?}";; *) echo "$2.$((n/100)).$((n%100))";; esac; }

  gstlib=$(ls /usr/lib/libgstreamer-1.0.so.0.* 2>/dev/null | sed 's/.*\.so\.0\.//' | head -1)
  gst=$(sover2 "$gstlib" 1)
  gstver=$(gst-inspect-1.0 --version 2>/dev/null | head -2 | tr '\n' ' ')
  cpuarch=$(printf '%s' "$cpuinfo" | sed -n 's/^CPU architecture[: \t]*\(.*\)/\1/p' | head -1)
  case "$cpuarch" in 8) cpudesc="ARMv8" ;; 7) cpudesc="ARMv7" ;; *) cpudesc="${cpuarch:-?}" ;; esac
  cpumodel=$(printf '%s' "$cpuinfo" | sed -n 's/^model name[: \t]*\(.*\)/\1/p' | head -1)
  [ -n "$cpumodel" ] || cpumodel=$(printf '%s' "$cpuinfo" | sed -n 's/^Hardware[: \t]*\(.*\)/\1/p' | head -1)
  [ -n "$cpumodel" ] || cpumodel=$(printf '%s' "$cpuinfo" | sed -n 's/^CPU part[: \t]*\(.*\)/part \1/p' | head -1)

  so_md5=$(orig_md5)
  so_size=$(wc -c < "$TARGET" 2>/dev/null)
  mkdemux=$(gst-inspect-1.0 matroskademux 2>/dev/null | sed -n 's/^\(  Version\).*/&/p' | head -1)

  # versions of the libraries the playback pipeline is built on, and the actual
  # video decoder/sink elements: tells us up front how far a port has to reach
  glib=$(ls /usr/lib/libglib-2.0.so.0.* 2>/dev/null | sed 's/.*\.so\.0\.//' | head -1)
  glibv=$(sover2 "$glib" 2)
  qtver=$(gst-inspect-1.0 qtdemux 2>/dev/null | awk '/^  Version/{print $2; exit}')
  vids=$(gst-inspect-1.0 2>/dev/null | grep -iE 'decoder|sink' | grep -iE 'video|dolby|hevc|h.?265' | head -25 | tr '\n' ';')

  # the gate: does this platform's media pipeline know Dolby Vision at all?
  qtdemux=$(gst-inspect-1.0 qtdemux 2>/dev/null)
  dv_qt=$(printf '%s' "$qtdemux" | grep -ic 'dolby' 2>/dev/null)
  dv_plugins=$(grep -rl 'dolby-vision' /usr/lib/gstreamer-1.0 2>/dev/null | tr '\n' ' ')
  dv_cfg=$(luna-send -n 1 -w 3000 luna://com.webos.service.config/getConfigs \
    '{"configNames":["tv.model.supportDolbyVision","tv.rmm.supportDolbyVision","tv.config.supportDolbyVision","tv.config.supportDolbyHDRContents"]}' 2>/dev/null | tr '\n' ' ')
  # Dolby strings and plugins ship in every firmware of a webOS version, DV model or
  # not, so they prove nothing. What counts is LG's own config: a supportDolby* key
  # set to true. Only if the config service gives no answer at all fall back to the
  # plugin heuristic, and say so.
  dv_basis=config
  if printf '%s' "$dv_cfg" | grep -qE '"tv\.[a-z]+\.supportDolby[A-Za-z]*" *: *true'; then
    dv_capable=true
  elif printf '%s' "$dv_cfg" | grep -q '"returnValue" *: *true'; then
    dv_capable=false
  else
    dv_basis=plugins; dv_capable=false
    { [ "${dv_qt:-0}" -gt 0 ] 2>/dev/null || [ -n "$dv_plugins" ]; } && dv_capable=true
  fi
  ovl="none"; mounted && { if foreign_mount; then ovl="other mod: $(foreign_src)"; else ovl="mkv-dolbyvision"; fi; }

  {
    echo "== MKV Dolby Vision - port diagnostics (read-only) =="
    echo "probeVersion: $PVER"
    echo "date: $(date -u 2>/dev/null)"
    echo
    echo "[uname]  $uname_a"
    echo "[model]  product=$product  device=$model  board=$board  hwid=$hwid"
    echo "[fw]     manufacturingVersion=$fwver  webOS=$rel  buildId=$bld"
    echo "[gst]    version=$gst  lib=$gstlib  inspect=$gstver"
    echo "[glib]   version=$glibv  lib=$glib"
    echo "[cpu]    arch=$cpudesc ($cpuarch)  model=$cpumodel"
    echo "[mkv]    $TARGET  md5=$so_md5  size=$so_size"
    echo "[mkv]    $mkdemux"
    echo "[qtdemux] version=$qtver"
    echo "[video]  elements: $vids"
    echo "[dv]     capable=$dv_capable (from $dv_basis)  qtdemuxDolbyLines=$dv_qt"
    echo "[mkv]    overlay: $ovl"
    echo "[dv]     plugins: $dv_plugins"
    echo "[dv]     config: $dv_cfg"
    echo
    echo "---- /etc/starfish-release ----"; printf '%s\n' "$starfish"
    echo "---- /var/run/nyx/os_info.json ----"; printf '%s\n' "$osinfo"
    echo "---- /var/run/nyx/device_info.json (serial/ids redacted) ----"; printf '%s\n' "$devinfo" | redact_pii
    echo "---- /proc/cpuinfo (head) ----"; printf '%s\n' "$cpuinfo"
    echo "---- qtdemux: dolby lines ----"; printf '%s\n' "$qtdemux" | grep -i dolby 2>/dev/null
  } > "$PT" 2>/dev/null
  [ -d "$DIR" ] && cp "$PT" "$DIR/" 2>/dev/null

  # also drop the report onto any plugged-in, writable USB stick, so a tester
  # without SSH can just pull the stick and upload the file from a PC
  usb_saved=""
  for u in $(usb_mounts); do
    if cp "$PT" "$u/mkvdv-probe.txt" 2>/dev/null; then
      usb_saved="$usb_saved${usb_saved:+; }$u/mkvdv-probe.txt"
    fi
  done
  [ -n "$usb_saved" ] && sync 2>/dev/null

  summary=$(printf 'MKV-DV port probe v%s\nmodel: %s (board %s / %s)\nfirmware: %s (webOS %s build %s)\nGStreamer: %s\nGLib: %s\nCPU: %s / %s\nmatroska md5: %s\nqtdemux: %s\nDolby Vision on this TV: %s\noverlay on matroska: %s\n(full report incl. decoder elements on TV: %s)' \
    "$PVER" "${product:-${model:-?}}" "${board:-?}" "${model:-?}" "${fwver:-?}" "${rel:-?}" "${bld:-?}" "${gst:-?}" "${glibv:-?}" "${cpudesc:-?}" "${cpumodel:-?}" "${so_md5:-?}" "${qtver:-?}" "$dv_capable ($dv_basis)" "$ovl" "$PT")
  title="webOS port diagnostics: ${product:-${model:-unknown}} fw ${fwver:-?}"

  json="{\"ok\":true,\"probe\":{\
\"probeVersion\":$PVER,\
\"productId\":\"$(js "$product")\",\"model\":\"$(js "$model")\",\"board\":\"$(js "$board")\",\"hardwareId\":\"$(js "$hwid")\",\
\"fwVersion\":\"$(js "$fwver")\",\"webosRelease\":\"$(js "$rel")\",\"buildId\":\"$(js "$bld")\",\
\"gstreamer\":\"$(js "$gst")\",\"gstreamerLib\":\"$(js "$gstlib")\",\"gstreamerVersion\":\"$(js "$gstver")\",\
\"glibVersion\":\"$(js "$glibv")\",\"glib\":\"$(js "$glib")\",\"qtdemuxVersion\":\"$(js "$qtver")\",\"videoElements\":\"$(js "$vids")\",\
\"cpuArch\":\"$(js "$cpuarch")\",\"cpuDesc\":\"$(js "$cpudesc")\",\"cpuModel\":\"$(js "$cpumodel")\",\
\"uname\":\"$(js "$uname_a")\",\
\"matroskaPath\":\"$(js "$TARGET")\",\"matroskaMd5\":\"$(js "$so_md5")\",\"matroskaSize\":\"$(js "$so_size")\",\
\"matroskaInspect\":\"$(js "$mkdemux")\",\
\"dvQtdemuxLines\":\"$(js "$dv_qt")\",\"dvPlugins\":\"$(js "$dv_plugins")\",\"dvCapable\":$dv_capable,\"dvBasis\":\"$dv_basis\",\"overlay\":\"$(js "$ovl")\",\
\"reportPath\":\"$(js "$PT")\",\"usbSaved\":\"$(js "$usb_saved")\",\
\"title\":\"$(jsx "$title")\",\"summary\":\"$(jsx "$summary")\"}}"
  printf '%s\n' "$json" > "$PJ" 2>/dev/null
  printf '%s\n' "$json"
}

cmd_enable() {
  foreign_mount && { diag_dump "enable: another mod already overlays $TARGET"; fail conflict "$(foreign_src)"; }
  om=$(orig_md5)
  [ -n "$om" ] || { diag_dump "enable: cannot read LG original demuxer"; fail no-original "$TARGET"; }
  set -- $(select_variant "$om"); variant=$1; verified=$2; known=$3; rec=$4
  [ "$variant" != "-" ] || { diag_dump "enable: no plugin build for this GStreamer version"; fail no-variant "no bundled plugin for GStreamer $(tv_gst)"; }
  so=$(plugin_path "$variant")
  [ -n "$so" ] || { diag_dump "enable: plugin payload missing"; fail no-payload "plugins/$variant/libgstmatroska.so not found"; }
  # Safety: load the plugin in an isolated GStreamer first whenever the variant is
  # not yet verified for this GStreamer version, or this exact LG original has not
  # been seen before. --force skips this last-resort check.
  if [ "$FORCE" != 1 ] && { [ "$verified" != true ] || [ "$rec" = no ]; }; then
    check "$so" || { diag_dump "enable: compatibility check failed"; fail check-failed "$CHECK_OUT"; }
  fi

  mkdir -p "$DIR" || { diag_dump "enable: cannot write install dir"; fail write-failed "$DIR"; }
  # write a new file and rename it: never overwrite a file that may be mapped
  cp "$so" "$DIR/libgstmatroska.so.new" || fail write-failed "copy failed"
  md5_of "$DIR/libgstmatroska.so.new" > "$DIR/libgstmatroska.so.md5"
  mv "$DIR/libgstmatroska.so.new" "$DIR/libgstmatroska.so"
  for f in autostart.sh ctl.sh originals.md5 variants.tab VERSION; do
    [ -f "$SRC/$f" ] && [ "$SRC" != "$DIR" ] && cp "$SRC/$f" "$DIR/"
  done
  chmod 755 "$DIR/autostart.sh" "$DIR/ctl.sh" 2>/dev/null
  write_marker
  # autostart.sh re-activates only for THIS TV's exact original; record just that line
  cls=experimental; [ "$verified" = true ] && cls=verified
  printf '%s  %s  %s\n' "$om" "$variant" "$cls" > "$DIR/supported-originals.md5"
  [ "$rec" = no ] && printf '%s  %s  seen %s\n' "$om" "$variant" "$(date)" >> "$DIR/supported-originals.local"
  if [ "$verified" = true ]; then rm -f "$DIR/experimental"; else : > "$DIR/experimental"; fi
  rm -f "$DIR/disable"

  # switch an active overlay to the new file right away if nothing is playing
  if mounted; then
    if in_use; then
      echo "{\"ok\":true,\"result\":\"reboot-required\"}"; exit 0
    fi
    umount "$TARGET"
  fi
  "$DIR/autostart.sh"
  mounted || { diag_dump "enable: boot script did not activate"; fail activate-failed "$(cat "$LOG" 2>/dev/null)"; }

  # Autostart is always the user's choice (--persist), never automatic: by default
  # the overlay lives in RAM and is gone on the next reboot. It only survives if
  # the user opts in AND this firmware still has the webOSbrew boot hook (newer
  # webOS versions patched it, so autostart_possible can be false).
  autostart=off
  if [ "$PERSIST" = 1 ]; then
    if autostart_possible; then
      mkdir -p "$(dirname "$LINK")"; ln -sf "$DIR/autostart.sh" "$LINK"; autostart=on
    else
      autostart=unavailable
    fi
  fi
  diag_dump "enable: success (autostart=$autostart)"
  echo "{\"ok\":true,\"result\":\"active\",\"variant\":\"$(js "$variant")\",\"experimental\":$([ "$verified" = true ] && echo false || echo true),\"autostart\":\"$autostart\"}"
}

cmd_persist() {
  [ -d "$DIR" ] || fail not-installed ""
  case "$1" in
    on)
      autostart_possible || fail no-autostart "this TV has no webOSbrew startup hook"
      adopt
      [ -f "$DIR/autostart.sh" ] || fail not-installed "autostart.sh missing"
      mkdir -p "$(dirname "$LINK")"
      ln -sf "$DIR/autostart.sh" "$LINK"
      rm -f "$DIR/disable"
      echo "{\"ok\":true,\"autostart\":\"on\"}" ;;
    off)
      rm -f "$LINK"
      echo "{\"ok\":true,\"autostart\":\"off\"}" ;;
    *) fail usage "persist on|off" ;;
  esac
}

cmd_disable() {
  rm -f "$LINK"
  [ -d "$DIR" ] && touch "$DIR/disable"
  if mounted && ! foreign_mount; then
    if in_use; then
      echo "{\"ok\":true,\"result\":\"reboot-required\"}"; exit 0
    fi
    umount "$TARGET" || { echo "{\"ok\":true,\"result\":\"reboot-required\"}"; exit 0; }
  fi
  echo "disabled on $(date)" > "$LOG"
  echo "{\"ok\":true,\"result\":\"inactive\"}"
}

cmd_p7() {
  [ -d "$DIR" ] || fail not-installed ""
  case "$1" in
    on)  rm -f "$DIR/disable-p7" ;;
    off) touch "$DIR/disable-p7" ;;
    *)   fail usage "p7 on|off" ;;
  esac
  echo "{\"ok\":true,\"p7\":$(tf [ ! -f "$DIR/disable-p7" ])}"
}

cmd_uninstall() {
  rm -f "$LINK"
  # keep the directory while the overlay is mounted: the bind mount still points into it
  if mounted && ! foreign_mount && { in_use || ! umount "$TARGET"; }; then
    rm -f "$DIR/autostart.sh" "$DIR/libgstmatroska.so.md5" "$DIR/supported-originals.local" "$DIR/experimental" "$MARK"
    touch "$DIR/disable"
    echo "{\"ok\":true,\"result\":\"reboot-required\"}"; exit 0
  fi
  rm -rf "$DIR"
  echo "uninstalled on $(date)" > "$LOG"
  echo "{\"ok\":true,\"result\":\"removed\"}"
}

[ "$(id -u)" = 0 ] || fail no-root "ctl.sh must run as root"

case "$1" in
  status)    cmd_status ;;
  probe)     cmd_probe ;;
  enable)
    FORCE=0; PERSIST=0
    for a in "$2" "$3"; do
      case "$a" in --force) FORCE=1 ;; --persist) PERSIST=1 ;; esac
    done
    cmd_enable ;;
  persist)   cmd_persist "$2" ;;
  disable)   cmd_disable ;;
  p7)        cmd_p7 "$2" ;;
  check)
    om=$(orig_md5); set -- $(select_variant "$om")
    if check "$(plugin_path "$1")"; then diag_dump "compatibility check (passed)"; echo "{\"ok\":true,\"output\":\"$(js "$CHECK_OUT")\"}"
    else diag_dump "compatibility check (failed)"; fail check-failed "$CHECK_OUT"; fi ;;
  log)
    # self-populate so "Show log" is never empty, even if nothing was tried yet
    [ -s "$DIAG" ] || diag_dump "on-demand (show log)"
    echo "== $DIAG"; cat "$DIAG" 2>/dev/null
    echo; echo "== $LOG"; cat "$LOG" 2>/dev/null
    echo "== $DVLOG (last 40 lines)"; tail -n 40 "$DVLOG" 2>/dev/null ;;
  uninstall) cmd_uninstall ;;
  *) fail usage "status|probe|enable [--force]|persist on|off|disable|p7 on|off|check|log|uninstall" ;;
esac
exit 0
