#!/usr/bin/env python3
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
"""Tests for build/release.py against a temporary git repo, a local bare remote and a
fake gh. No network. Run: python -B -m unittest tests.test_release -v"""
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
GOOD = {"GIT_AUTHOR_NAME": "kewe87", "GIT_AUTHOR_EMAIL": "kewe87@users.noreply.github.com",
        "GIT_COMMITTER_NAME": "kewe87", "GIT_COMMITTER_EMAIL": "kewe87@users.noreply.github.com"}
VARIANTS = ["gst-1.24.0", "gst-1.18.2", "gst-1.18.5", "gst-1.16.2", "gst-1.14.4", "gst-1.14.1", "gst-1.12.0"]
NOTES = "English text.\n\n---\n\n## Deutsch\n\nDeutscher Text.\n"
TAG = "v1.2.3-beta"

# stands in for gh: state lives in $FAKE_GH_STATE, every call is logged
FAKE_GH = r'''
import json, os, shutil, sys
state = os.environ["FAKE_GH_STATE"]
args = sys.argv[1:]
with open(os.path.join(state, "log.txt"), "a", encoding="utf-8") as f:
    f.write(" ".join(args) + "\n")
db = os.path.join(state, "db.json")
rel = json.load(open(db)) if os.path.exists(db) else {}
def save():
    json.dump(rel, open(db, "w"))
if args[:2] == ["release", "view"]:
    if args[2] in rel:
        print("{}")
        sys.exit(0)
    sys.stderr.write("release not found\n")
    sys.exit(1)
if args[:2] == ["release", "create"]:
    tag, rest, files, i = args[2], args[3:], [], 0
    while i < len(rest):
        if rest[i] in ("--title", "--notes-file"):
            i += 2
        elif rest[i].startswith("--"):
            i += 1
        else:
            files.append(rest[i]); i += 1
    os.makedirs(os.path.join(state, "assets", tag))
    for p in files:
        shutil.copy(p, os.path.join(state, "assets", tag, os.path.basename(p)))
    rel[tag] = {"draft": "--draft" in rest, "latest": False, "assets": sorted(os.path.basename(p) for p in files)}
    save()
    sys.exit(0)
if args[:2] == ["release", "download"]:
    tag, dest = args[2], args[args.index("--dir") + 1]
    src = os.path.join(state, "assets", tag)
    for n in sorted(os.listdir(src)):
        shutil.copy(os.path.join(src, n), os.path.join(dest, n))
    if os.environ.get("FAKE_GH_CORRUPT"):
        victim = os.path.join(dest, rel[tag]["assets"][0])
        with open(victim, "ab") as f:
            f.write(b"x")
    sys.exit(0)
if args[:2] == ["release", "edit"]:
    r = rel[args[2]]
    r["draft"] = "--draft=false" not in args
    r["latest"] = "--latest" in args
    save()
    sys.exit(0)
sys.stderr.write("fake gh: unexpected " + " ".join(args) + "\n")
sys.exit(2)
'''


def sh(cwd, *cmd, env=None):
    e = dict(os.environ, **(env or GOOD))
    p = subprocess.run(cmd, cwd=cwd, env=e, capture_output=True, text=True, encoding="utf-8")
    if p.returncode != 0:
        raise AssertionError("%s failed: %s%s" % (cmd, p.stdout, p.stderr))
    return p.stdout


class ReleaseTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory(prefix="mkvdv-reltest-")
        self.addCleanup(tmp.cleanup)
        self.tmp = tmp.name
        self.repo = os.path.join(self.tmp, "repo")
        self.remote = os.path.join(self.tmp, "remote.git")
        self.state = os.path.join(self.tmp, "ghstate")
        os.makedirs(self.state)
        gh = os.path.join(self.tmp, "fakegh.py")
        with open(gh, "w", newline="\n") as f:
            f.write(FAKE_GH)
        self.notes = os.path.join(self.tmp, "notes.md")
        self.write(self.notes, NOTES)
        self.gh_env = {"RELEASE_GH": json.dumps([sys.executable, "-B", gh]), "FAKE_GH_STATE": self.state}

        for d in ("build", "app", "tv", "out/plugins"):
            os.makedirs(os.path.join(self.repo, d))
        for name in ("package.py", "release.py"):
            shutil.copy(os.path.join(REPO, "build", name), os.path.join(self.repo, "build", name))
        self.write(os.path.join(self.repo, "app", "appinfo.json"), json.dumps(
            {"id": "x.test", "version": "1.2.3", "title": "T", "vendor": "v", "appDescription": "d"}))
        for n in ("ctl.sh", "autostart.sh", "install.sh", "uninstall.sh", "originals.md5"):
            self.write(os.path.join(self.repo, "tv", n), "# %s\n" % n)
        self.write(os.path.join(self.repo, "tv", "variants.tab"),
                   "# variants\n" + "".join("%s  1.0  verified\n" % v for v in VARIANTS))
        self.write(os.path.join(self.repo, "LICENSE"), "license\n")
        self.write(os.path.join(self.repo, "THIRD-PARTY-NOTICES.md"), "notices\n")
        self.write(os.path.join(self.repo, ".gitignore"), "out/\n__pycache__/\n")
        self.write(os.path.join(self.repo, "out", "libgstmatroska.so"), "so-primary")
        for v in VARIANTS[:1] + VARIANTS[2:]:
            self.write(os.path.join(self.repo, "out", "plugins", v, "libgstmatroska.so"), "so-" + v)

        sh(self.tmp, "git", "init", "-q", "--bare", "-b", "main", self.remote)
        sh(self.repo, "git", "init", "-q", "-b", "main")
        sh(self.repo, "git", "remote", "add", "origin", self.remote)
        sh(self.repo, "git", "add", "-A")
        sh(self.repo, "git", "commit", "-q", "-m", "initial")
        sh(self.repo, "git", "push", "-q", "origin", "main")

    def write(self, path, text):
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "w", newline="\n") as f:
            f.write(text)

    def release(self, *extra, notes=None, env=None):
        e = dict(os.environ, **self.gh_env, **(env or {}))
        cmd = [sys.executable, "-B", os.path.join(self.repo, "build", "release.py"),
               "--notes", notes or self.notes] + list(extra)
        return subprocess.run(cmd, cwd=self.repo, env=e, capture_output=True, text=True, encoding="utf-8")

    def ghlog(self):
        p = os.path.join(self.state, "log.txt")
        return self.load(p, False) if os.path.exists(p) else ""

    def load(self, path, as_json=True):
        with open(path, encoding="utf-8") as f:
            return json.load(f) if as_json else f.read()

    def assert_aborts(self, p, text):
        self.assertNotEqual(p.returncode, 0, p.stdout)
        self.assertIn(text, p.stderr)

    # --- happy paths ---

    def test_dry_run_changes_nothing(self):
        # all variants present: package.py ran, output lists the four assets
        p = self.release("--title", "demo")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("tag:    " + TAG, p.stdout)
        self.assertIn(TAG + " — demo", p.stdout)
        for n in ("x.test.manifest.json", "x.test_1.2.3_all.ipk", "SHA256SUMS", "tv-scripts.tar.gz"):
            self.assertIn(n, p.stdout)
        self.assertEqual(sh(self.repo, "git", "tag"), "")
        self.assertEqual(sh(self.repo, "git", "ls-remote", "--tags", "origin"), "")
        self.assertEqual(self.ghlog().strip(), "release view " + TAG)

    def test_publish(self):
        p = self.release("--publish", "--title", "demo")
        self.assertEqual(p.returncode, 0, p.stderr)
        self.assertIn("refs/tags/" + TAG, sh(self.repo, "git", "ls-remote", "--tags", "origin"))
        db = self.load(os.path.join(self.state, "db.json"))
        self.assertEqual(db[TAG]["draft"], False)
        self.assertEqual(db[TAG]["latest"], True)
        self.assertEqual(db[TAG]["assets"], sorted(
            ["x.test.manifest.json", "x.test_1.2.3_all.ipk", "SHA256SUMS", "tv-scripts.tar.gz"]))
        log = self.ghlog()
        self.assertIn("--verify-tag", log)
        self.assertLess(log.index("release download"), log.index("release edit"))

    # --- negative controls ---

    def test_plugin_with_local_build_path(self):
        so = os.path.join(self.repo, "out", "plugins", "gst-1.16.2", "libgstmatroska.so")
        for leak in ("/home/builder/.cargo/registry/src/lib.rs", "/mnt/d/work/src/matroska/ebml-read.c"):
            self.write(so, "so\0%s\0" % leak)
            p = self.release("--publish")
            self.assert_aborts(p, "contains a local build path")
        self.assertFalse(os.path.exists(os.path.join(self.repo, "out", "release", "x.test_1.2.3_all.ipk")))
        self.assertEqual(sh(self.repo, "git", "tag"), "")
        self.assertNotIn("create", self.ghlog())

    def test_missing_variant(self):
        os.remove(os.path.join(self.repo, "out", "plugins", "gst-1.16.2", "libgstmatroska.so"))
        p = self.release("--publish")
        self.assert_aborts(p, "gst-1.16.2")
        self.assertEqual(sh(self.repo, "git", "tag"), "")
        self.assertNotIn("create", self.ghlog())

    def test_dirty_tree(self):
        self.write(os.path.join(self.repo, "stray.txt"), "x")  # untracked counts
        self.assert_aborts(self.release("--publish"), "not clean")
        os.remove(os.path.join(self.repo, "stray.txt"))
        self.write(os.path.join(self.repo, "LICENSE"), "changed\n")  # tracked change
        self.assert_aborts(self.release(), "not clean")

    def test_head_not_origin_main(self):
        self.write(os.path.join(self.repo, "LICENSE"), "newer\n")
        sh(self.repo, "git", "commit", "-q", "-am", "unpushed")
        self.assert_aborts(self.release("--publish"), "is not origin/main")
        self.assertEqual(sh(self.repo, "git", "tag"), "")

    def test_existing_local_tag(self):
        sh(self.repo, "git", "tag", TAG)
        self.assert_aborts(self.release(), "exists locally")

    def test_existing_remote_tag(self):
        sh(self.repo, "git", "tag", TAG)
        sh(self.repo, "git", "push", "-q", "origin", "refs/tags/" + TAG)
        sh(self.repo, "git", "tag", "-d", TAG)
        self.assert_aborts(self.release(), "already exists")

    def test_existing_release(self):
        with open(os.path.join(self.state, "db.json"), "w") as f:
            json.dump({TAG: {"draft": False, "latest": True, "assets": []}}, f)
        self.assert_aborts(self.release(), "release for " + TAG + " already exists")

    def test_notes_without_german_part(self):
        for bad in ("English only.\n", "English.\n---\nno heading\n", "English.\n---\n## Deutsch\n\n",
                    "---\n## Deutsch\nText\n", "English.\n## Deutsch\n---\nText\n"):
            self.write(self.notes, bad)
            p = self.release("--publish")
            self.assertNotEqual(p.returncode, 0, bad)
            self.assertIn("notes:", p.stderr)
        self.assertEqual(self.ghlog(), "")

    def test_notes_with_attribution(self):
        self.write(self.notes, NOTES + "\nCo-Authored-By: someone\n")
        self.assert_aborts(self.release(), "Co-Authored-By")
        self.write(self.notes, NOTES + "\nGenerated with a tool\n")
        self.assert_aborts(self.release(), "Generated with")

    def test_wrong_identity(self):
        self.write(os.path.join(self.repo, "LICENSE"), "id\n")
        other = {"GIT_AUTHOR_NAME": "someone", "GIT_AUTHOR_EMAIL": "someone@example.com",
                 "GIT_COMMITTER_NAME": "kewe87", "GIT_COMMITTER_EMAIL": "kewe87@users.noreply.github.com"}
        sh(self.repo, "git", "commit", "-q", "-am", "x", env=other)
        sh(self.repo, "git", "push", "-q", "origin", "main")
        self.assert_aborts(self.release(), "HEAD author")
        swapped = {"GIT_AUTHOR_NAME": "kewe87", "GIT_AUTHOR_EMAIL": "kewe87@users.noreply.github.com",
                   "GIT_COMMITTER_NAME": "someone", "GIT_COMMITTER_EMAIL": "someone@example.com"}
        sh(self.repo, "git", "commit", "-q", "--amend", "--no-edit", "--reset-author", env=swapped)
        sh(self.repo, "git", "push", "-q", "-f", "origin", "main")
        self.assert_aborts(self.release(), "HEAD committer")

    def test_attribution_in_commit_message(self):
        self.write(os.path.join(self.repo, "LICENSE"), "msg\n")
        sh(self.repo, "git", "commit", "-q", "-am", "x\n\nCo-Authored-By: someone <a@b.c>")
        sh(self.repo, "git", "push", "-q", "origin", "main")
        self.assert_aborts(self.release(), "Co-Authored-By")

    def test_corrupt_download_keeps_draft(self):
        p = self.release("--publish", env={"FAKE_GH_CORRUPT": "1"})
        self.assert_aborts(p, "differs after download")
        self.assertIn("DRAFT", p.stderr)
        self.assertIn("gh release delete " + TAG, p.stderr)
        self.assertIn("git push origin :refs/tags/" + TAG, p.stderr)
        self.assertNotIn("release edit", self.ghlog())
        db = self.load(os.path.join(self.state, "db.json"))
        self.assertTrue(db[TAG]["draft"])


if __name__ == "__main__":
    unittest.main()
