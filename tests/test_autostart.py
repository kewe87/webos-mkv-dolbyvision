#!/usr/bin/env python3
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
"""Tests for the app-dependent autostart: tv/autostart.sh removes the patch when the
Homebrew app is gone, tv/ctl.sh records who installed it (app-dir marker) and takes
over installs from before the marker existed.

The scripts hard-code their paths, so every test runs a copy with the paths moved into a
temporary tree, and stubs for mount / umount / id. Needs a POSIX shell (dash or sh), so on
Windows run it inside WSL:  wsl python3 -B -m unittest tests.test_autostart -v"""
import hashlib
import json
import os
import shutil
import subprocess
import sys
import tempfile
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
REPO = os.path.dirname(HERE)
SH = shutil.which("dash") or shutil.which("sh")
APP_ID = "io.github.kewe87.mkvdv"
VARIANT = "gst-1.18.2"
ORIGINAL = b"LG original demuxer\n"
# stands in for our plugin; the string marks a build of ours (see foreign_mount in ctl.sh)
PLUGIN = b"patched demuxer, logs to matroska-dv.log\n"
OLD_SCRIPT = "#!/bin/sh\n# autostart from 0.6.1\n"


def md5(data):
    return hashlib.md5(data).hexdigest()


def read(path):
    with open(path, encoding="utf-8") as f:
        return f.read()


def write(path, data, mode=None):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as f:
        f.write(data if isinstance(data, bytes) else data.encode("utf-8"))
    if mode:
        os.chmod(path, mode)


@unittest.skipIf(sys.platform == "win32" or SH is None, "needs a POSIX shell: run it in WSL/Linux")
class Env(unittest.TestCase):
    def setUp(self):
        td = tempfile.TemporaryDirectory(prefix="avtest-")
        self.addCleanup(td.cleanup)
        t = self.t = os.path.realpath(td.name)
        self.dir = t + "/mk"
        self.target = t + "/lib/gstreamer-1.0/libgstmatroska.so"
        self.mi = t + "/mountinfo"
        self.link = t + "/wb/init.d/40-mkv-dolbyvision"
        self.log = t + "/tmp/mkvdv-autostart.log"
        self.apps = t + "/apps/usr/palm/applications"
        self.app = self.apps + "/" + APP_ID
        self.ssh = t + "/ssh/tv"
        # the stub does not swap files, so the "original" already carries our marker string;
        # that keeps foreign_mount() quiet while the stubbed overlay is active
        write(self.target, ORIGINAL + b"matroska-dv.log\n")
        self.om = md5(ORIGINAL + b"matroska-dv.log\n")
        write(t + "/lib/libgstreamer-1.0.so.0.1802.0", b"")
        write(self.mi, "")
        write(t + "/mounts", "")
        os.makedirs(t + "/tmp")
        os.makedirs(t + "/wb/init.d")
        self._stubs()
        self.new_autostart = self.localize(read(REPO + "/tv/autostart.sh"))
        self.new_ctl = self.localize(read(REPO + "/tv/ctl.sh"))
        self._payload(self.app + "/payload")
        write(self.app + "/appinfo.json", '{"id":"%s"}\n' % APP_ID)
        self._payload(self.ssh)

    # --- scaffolding -------------------------------------------------------------
    def localize(self, text):
        t = self.t
        for old, new in (
            ("/media/developer/mkvdv", self.dir),
            ("/usr/lib/gstreamer-1.0/libgstmatroska.so", self.target),
            ("/usr/lib/libgstreamer-1.0.so.0.", t + "/lib/libgstreamer-1.0.so.0."),
            ("/var/lib/webosbrew", t + "/wb"),
            ("/tmp/mkvdv-", t + "/tmp/mkvdv-"),
            ("/tmp/matroska-dv.log", t + "/tmp/matroska-dv.log"),
            ("/proc/self/mountinfo", self.mi),
            ("/proc/mounts", t + "/mounts"),
            ("/proc/[0-9]*/maps", t + "/proc/[0-9]*/maps"),
        ):
            text = text.replace(old, new)
        for left in ("/media/developer", "/var/lib/webosbrew", "/proc/self/", "/usr/lib/gstreamer-1.0/"):
            self.assertNotIn(left, text.replace(t, ""), "path not moved: " + left)
        return text

    def _stubs(self):
        b = self.t + "/bin"
        write(b + "/id", "#!/bin/sh\necho 0\n", 0o755)
        write(b + "/mount",
              '#!/bin/sh\n[ "$1" = --bind ] || exit 1\n'
              'echo "1 0 0:0 $2 $3 rw - ext4 x rw" >> "%s"\n' % self.mi, 0o755)
        write(b + "/umount",
              '#!/bin/sh\ngrep -v " $1 " "%s" > "%s.tmp"; mv "%s.tmp" "%s"; exit 0\n'
              % (self.mi, self.mi, self.mi, self.mi), 0o755)
        self.env = dict(os.environ, PATH=b + os.pathsep + os.environ["PATH"], LC_ALL="C")

    def _payload(self, d):
        """what a package ships next to ctl.sh: scripts, catalogs, one plugin build"""
        write(d + "/ctl.sh", self.new_ctl, 0o755)
        write(d + "/autostart.sh", self.new_autostart, 0o755)
        write(d + "/originals.md5", "%s  LG test original\n" % self.om)
        write(d + "/variants.tab", "%s 1.18.2 verified\n" % VARIANT)
        write(d + "/VERSION", "9.9.9\n")
        write(d + "/plugins/%s/libgstmatroska.so" % VARIANT, PLUGIN)

    def install(self, marker=None, autostart=None, linked=True):
        """a finished install in $DIR as an older or newer version would leave it"""
        d = self.dir
        write(d + "/libgstmatroska.so", PLUGIN)
        write(d + "/libgstmatroska.so.md5", md5(PLUGIN) + "\n")
        write(d + "/supported-originals.md5", "%s  %s  verified\n" % (self.om, VARIANT))
        write(d + "/autostart.sh", self.new_autostart if autostart is None else autostart, 0o755)
        write(d + "/ctl.sh", OLD_SCRIPT, 0o755)
        write(d + "/VERSION", "0.6.1\n")
        if marker is not None:
            write(d + "/app-dir", marker + "\n")
        if linked:
            os.symlink(d + "/autostart.sh", self.link)

    def run_sh(self, script, *args):
        return subprocess.run([SH, script] + list(args), cwd=self.t, env=self.env,
                              stdin=subprocess.DEVNULL, capture_output=True, text=True, timeout=120)

    def mounted(self):
        return " %s " % self.target in read(self.mi)

    def marker(self):
        p = self.dir + "/app-dir"
        return read(p) if os.path.exists(p) else None

    def boot(self):
        """what the webOSbrew hook does at a cold start: run the init.d link"""
        return self.run_sh(self.link)


class AutostartTests(Env):
    def test_app_present_activates(self):
        self.install(marker=self.app)
        self.boot()
        self.assertTrue(self.mounted())
        self.assertTrue(os.path.isdir(self.dir))
        self.assertIn("active since", read(self.log))

    def test_app_gone_removes_patch(self):
        self.install(marker=self.app)
        os.remove(self.app + "/appinfo.json")
        r = self.boot()
        self.assertEqual(r.returncode, 0, r.stderr)
        self.assertFalse(self.mounted())
        self.assertFalse(os.path.lexists(self.link))
        self.assertFalse(os.path.exists(self.dir))
        self.assertIn("app removed", read(self.log))
        self.assertEqual(r.stderr, "")

    def test_app_folder_itself_gone(self):
        self.install(marker=self.app)
        shutil.rmtree(self.app)
        self.boot()
        self.assertFalse(os.path.exists(self.dir))
        self.assertFalse(os.path.lexists(self.link))

    def test_parent_missing_deletes_nothing(self):
        # the disk may simply not be mounted yet: no activation, nothing removed
        self.install(marker=self.t + "/gone/usr/palm/applications/" + APP_ID)
        self.boot()
        self.assertFalse(self.mounted())
        self.assertTrue(os.path.lexists(self.link))
        self.assertTrue(os.path.isfile(self.dir + "/libgstmatroska.so"))
        self.assertIn("not activated", read(self.log))

    def test_foreign_path_deletes_nothing(self):
        for marker in (self.apps + "/some.other.app", self.t + "/elsewhere", self.apps + "/" + APP_ID + "x"):
            with self.subTest(marker=marker):
                shutil.rmtree(self.dir, ignore_errors=True)
                if os.path.lexists(self.link):
                    os.remove(self.link)
                os.makedirs(marker.rsplit("/", 1)[0], exist_ok=True)
                self.install(marker=marker)
                self.boot()
                self.assertFalse(self.mounted())
                self.assertTrue(os.path.lexists(self.link))
                self.assertTrue(os.path.isfile(self.dir + "/libgstmatroska.so"))

    def test_no_marker_or_manual_activates_as_before(self):
        for label, marker in (("none", None), ("manual", "manual"), ("empty", "")):
            with self.subTest(marker=label):
                shutil.rmtree(self.dir, ignore_errors=True)
                if os.path.lexists(self.link):
                    os.remove(self.link)
                write(self.mi, "")
                self.install(marker=marker)
                self.boot()
                self.assertTrue(self.mounted())
                self.assertTrue(os.path.isdir(self.dir))

    def test_already_overlaid_does_nothing(self):
        self.install(marker=self.app)
        os.remove(self.app + "/appinfo.json")
        write(self.mi, "1 0 0:0 /x %s rw - ext4 x rw\n" % self.target)
        self.boot()
        self.assertTrue(os.path.isfile(self.dir + "/libgstmatroska.so"))
        self.assertTrue(os.path.lexists(self.link))
        self.assertEqual(read(self.mi).count(self.target), 1)

    def test_disabled_flag_with_app_present_still_wins(self):
        self.install(marker=self.app)
        write(self.dir + "/disable", "")
        self.boot()
        self.assertFalse(self.mounted())
        self.assertTrue(os.path.isdir(self.dir))


class CtlTests(Env):
    def status(self, script):
        r = self.run_sh(script, "status")
        self.assertEqual(r.returncode, 0, r.stderr)
        lines = r.stdout.splitlines()
        self.assertEqual(len(lines), 1, r.stdout)
        j = json.loads(lines[0])
        self.assertIs(j["ok"], True)
        return j

    def test_variant_follows_exact_gstreamer_version(self):
        # the real table: webOS 4.0 (1.12.0), webOS 4.5 (1.14.1) and webOS 5 (1.14.4)
        # each get their own build
        payload = self.app + "/payload"
        write(payload + "/variants.tab", read(REPO + "/tv/variants.tab"))
        builds = {"1200.0": ("gst-1.12.0", False), "1401.0": ("gst-1.14.1", True),
                  "1404.0": ("gst-1.14.4", False)}
        for variant, _ in builds.values():
            write(payload + "/plugins/%s/libgstmatroska.so" % variant, variant + " build\n")
        os.remove(self.t + "/lib/libgstreamer-1.0.so.0.1802.0")
        for soname, (variant, verified) in builds.items():
            with self.subTest(variant=variant):
                lib = self.t + "/lib/libgstreamer-1.0.so.0." + soname
                write(lib, b"")
                j = self.status(payload + "/ctl.sh")
                os.remove(lib)
                self.assertEqual(j["variant"], variant)
                self.assertEqual(j["bundledMd5"], md5((variant + " build\n").encode()))
                self.assertIs(j["experimental"], not verified)
                self.assertIs(j["verified"], verified)
                self.assertIs(j["nativeDv"], False)

    def test_enable_from_app_writes_app_path(self):
        r = self.run_sh(self.app + "/payload/ctl.sh", "enable", "--persist")
        self.assertEqual(json.loads(r.stdout.splitlines()[-1])["result"], "active", r.stdout)
        self.assertEqual(self.marker(), self.app + "\n")
        self.assertTrue(self.mounted())
        self.assertTrue(os.path.islink(self.link))

    def test_enable_from_ssh_folder_writes_manual(self):
        r = self.run_sh(self.ssh + "/ctl.sh", "enable", "--persist")
        self.assertEqual(json.loads(r.stdout.splitlines()[-1])["result"], "active", r.stdout)
        self.assertEqual(self.marker(), "manual\n")

    def test_enable_from_lookalike_folder_writes_manual(self):
        # right folder name but no appinfo.json: not the app
        fake = self.t + "/x/" + APP_ID
        self._payload(fake + "/payload")
        self.run_sh(fake + "/payload/ctl.sh", "enable")
        self.assertEqual(self.marker(), "manual\n")

    def test_enable_from_install_dir_keeps_marker(self):
        for marker in (self.app, "manual", None):
            with self.subTest(marker=marker):
                shutil.rmtree(self.dir, ignore_errors=True)
                write(self.mi, "")
                self.install(marker=marker, linked=False)
                self._payload(self.dir)  # as if it had been unpacked in place
                write(self.dir + "/autostart.sh", self.new_autostart, 0o755)
                r = self.run_sh(self.dir + "/ctl.sh", "enable")
                self.assertEqual(json.loads(r.stdout.splitlines()[-1])["result"], "active", r.stdout)
                self.assertEqual(self.marker(), None if marker is None else marker + "\n")

    def test_status_adopts_old_install(self):
        self.install(marker=None)
        write(self.mi, "1 0 0:0 %s/libgstmatroska.so %s rw - ext4 x rw\n" % (self.dir, self.target))
        mi_before = read(self.mi)
        so_before = os.stat(self.dir + "/libgstmatroska.so")
        j = self.status(self.app + "/payload/ctl.sh")
        self.assertIs(j["installed"], True)
        self.assertEqual(self.marker(), self.app + "\n")
        self.assertEqual(read(self.dir + "/autostart.sh"), self.new_autostart)
        self.assertEqual(read(self.dir + "/ctl.sh"), self.new_ctl)
        self.assertTrue(os.access(self.dir + "/autostart.sh", os.X_OK))
        self.assertEqual(read(self.mi), mi_before)
        so_after = os.stat(self.dir + "/libgstmatroska.so")
        self.assertEqual((so_before.st_ino, so_before.st_mtime_ns), (so_after.st_ino, so_after.st_mtime_ns))
        self.assertEqual(sorted(n for n in os.listdir(self.dir) if n.endswith(".new")), [])
        self.assertTrue(os.path.islink(self.link))

    def test_adopted_install_then_cleans_up(self):
        self.install(marker=None, autostart=OLD_SCRIPT)
        self.status(self.app + "/payload/ctl.sh")
        os.remove(self.app + "/appinfo.json")
        self.boot()
        self.assertFalse(os.path.exists(self.dir))
        self.assertFalse(os.path.lexists(self.link))

    def test_manual_marker_is_not_adopted(self):
        self.install(marker="manual", autostart=OLD_SCRIPT)
        self.status(self.app + "/payload/ctl.sh")
        self.assertEqual(self.marker(), "manual\n")
        self.assertEqual(read(self.dir + "/autostart.sh"), OLD_SCRIPT)
        self.assertEqual(read(self.dir + "/ctl.sh"), OLD_SCRIPT)

    def test_status_from_ssh_folder_does_not_adopt(self):
        self.install(marker=None, autostart=OLD_SCRIPT)
        self.status(self.ssh + "/ctl.sh")
        self.assertEqual(self.marker(), None)
        self.assertEqual(read(self.dir + "/autostart.sh"), OLD_SCRIPT)

    def test_removed_install_is_not_adopted(self):
        # an "uninstall" that had to wait for a reboot leaves no autostart.sh behind
        self.install(marker=None, linked=False)
        os.remove(self.dir + "/autostart.sh")
        self.status(self.app + "/payload/ctl.sh")
        self.assertFalse(os.path.exists(self.dir + "/autostart.sh"))
        self.assertEqual(self.marker(), None)

    def test_status_without_install_is_one_json_line(self):
        j = self.status(self.app + "/payload/ctl.sh")
        self.assertIs(j["installed"], False)
        self.assertFalse(os.path.exists(self.dir))

    def test_persist_on_adopts_old_install(self):
        self.install(marker=None, autostart=OLD_SCRIPT, linked=False)
        r = self.run_sh(self.app + "/payload/ctl.sh", "persist", "on")
        self.assertEqual(json.loads(r.stdout)["autostart"], "on", r.stdout)
        self.assertEqual(self.marker(), self.app + "\n")
        self.assertEqual(read(self.dir + "/autostart.sh"), self.new_autostart)
        self.assertTrue(os.path.islink(self.link))

    def test_uninstall_waiting_for_reboot_drops_marker(self):
        self.install(marker=self.app)
        write(self.mi, "1 0 0:0 %s/libgstmatroska.so %s rw - ext4 x rw\n" % (self.dir, self.target))
        write(self.t + "/proc/1/maps", "7f00 r-xp 0 0:0 0 " + self.target + "\n")
        r = self.run_sh(self.app + "/payload/ctl.sh", "uninstall")
        self.assertEqual(json.loads(r.stdout)["result"], "reboot-required", r.stdout)
        self.assertTrue(os.path.isdir(self.dir))
        self.assertEqual(self.marker(), None)
        self.assertFalse(os.path.exists(self.dir + "/autostart.sh"))
        self.assertFalse(os.path.lexists(self.link))

    def test_uninstall_removes_everything(self):
        self.install(marker=self.app)
        r = self.run_sh(self.app + "/payload/ctl.sh", "uninstall")
        self.assertEqual(json.loads(r.stdout)["result"], "removed", r.stdout)
        self.assertFalse(os.path.exists(self.dir))


class SyntaxTests(unittest.TestCase):
    @unittest.skipIf(SH is None, "no POSIX shell")
    def test_scripts_parse(self):
        for name in ("ctl.sh", "autostart.sh"):
            r = subprocess.run([SH, "-n", os.path.join(REPO, "tv", name)], capture_output=True, text=True)
            self.assertEqual((r.returncode, r.stderr), (0, ""), name)

    def test_line_endings_are_lf(self):
        for name in ("ctl.sh", "autostart.sh"):
            with open(os.path.join(REPO, "tv", name), "rb") as f:
                self.assertNotIn(b"\r", f.read(), name)


if __name__ == "__main__":
    unittest.main()
