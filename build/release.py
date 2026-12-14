#!/usr/bin/env python3
# Copyright (c) 2026 kewe87. Licensed under LGPL-2.1-or-later.
"""Turns the local, committed state into a GitHub release.

  build/release.py --notes FILE [--title TEXT] [--suffix beta] [--publish]

Without --publish this is a dry run: it checks, runs build/package.py, verifies the
result and prints tag, title and assets. Git and GitHub are not changed.

Checks before packaging: clean work tree (untracked files too), branch main, HEAD ==
origin/main after a fetch, tag neither local nor on origin, no release for the tag,
notes are bilingual (English, a line "---", then "## Deutsch"), author and committer
of HEAD are the public identity, no Co-Authored-By / "Generated with" lines.
Checks after packaging: SHA256SUMS and the manifest's ipkHash match the files, and
the .ipk and tv-scripts.tar.gz carry exactly the variants of tv/variants.tab and the
current VERSION.

--publish then: tags HEAD (lightweight), pushes the tag, creates a draft release with
the four assets, downloads them again and compares checksums, and only then publishes
the draft as Latest. If a step fails nothing is rolled back automatically; the script
says what already happened and which commands undo it.

Needs git, gh (logged in) and only the Python standard library. The environment
variable RELEASE_GH replaces the gh command (a JSON list), for tests.
"""
import argparse
import hashlib
import io
import json
import os
import re
import subprocess
import sys
import tarfile
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "out", "release")
IDENTITY_NAME = "kewe87"
IDENTITY_EMAIL = "kewe87@users.noreply.github.com"
BRANCH = "main"
REMOTE = "origin"
PLUGIN = "libgstmatroska.so"


class Abort(Exception):
    pass


def gh_cmd():
    raw = os.environ.get("RELEASE_GH")
    return json.loads(raw) if raw else ["gh"]


def run(cmd, check=True):
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if check and p.returncode != 0:
        raise Abort("`%s` failed: %s" % (" ".join(cmd[:4]), (p.stderr or p.stdout).strip()))
    return p


def git(*args, check=True):
    return run(["git"] + list(args), check)


def gh(*args, check=True):
    return run(gh_cmd() + list(args), check)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def read(path):
    with open(path, "rb") as f:
        return f.read()


# --- notes and commit hygiene ---------------------------------------------------

BANNED = re.compile(r"^\s*co-authored-by:|generated with", re.IGNORECASE | re.MULTILINE)


def check_notes(raw):
    """Notes must be English, then a line '---', then '## Deutsch' and German text."""
    lines = raw.replace("\r\n", "\n").split("\n")
    seps = [i for i, l in enumerate(lines) if l.strip() == "---"]
    if not seps:
        raise Abort("notes: no '---' separator line")
    for sep in seps:
        heads = [i for i in range(sep + 1, len(lines)) if lines[i].strip() == "## Deutsch"]
        if heads:
            break
    else:
        raise Abort("notes: no '## Deutsch' heading after the '---' line")
    english = "\n".join(lines[:sep]).strip()
    german = "\n".join(lines[heads[0] + 1:]).strip()
    if not english:
        raise Abort("notes: the English part is empty")
    if not german:
        raise Abort("notes: the German part is empty")
    if BANNED.search(raw):
        raise Abort("notes: contain a Co-Authored-By or 'Generated with' line")


def check_identity():
    out = git("log", "-1", "--format=%an%n%ae%n%cn%n%ce").stdout.split("\n")
    an, ae, cn, ce = out[:4]
    for role, name, mail in (("author", an, ae), ("committer", cn, ce)):
        if name != IDENTITY_NAME or mail != IDENTITY_EMAIL:
            raise Abort("HEAD %s is '%s <%s>', expected '%s <%s>'"
                        % (role, name, mail, IDENTITY_NAME, IDENTITY_EMAIL))
    if BANNED.search(git("log", "-1", "--format=%B").stdout):
        raise Abort("HEAD commit message contains a Co-Authored-By or 'Generated with' line")


# --- repository state -----------------------------------------------------------

def check_repo(tag):
    status = git("status", "--porcelain", "--untracked-files=all").stdout
    if status.strip():
        raise Abort("work tree is not clean:\n%s" % status.rstrip())
    branch = git("rev-parse", "--abbrev-ref", "HEAD").stdout.strip()
    if branch != BRANCH:
        raise Abort("on branch '%s', releases come from '%s'" % (branch, BRANCH))
    git("fetch", REMOTE)
    head = git("rev-parse", "HEAD").stdout.strip()
    remote = git("rev-parse", "%s/%s" % (REMOTE, BRANCH)).stdout.strip()
    if head != remote:
        raise Abort("HEAD %s is not %s/%s (%s); push or pull first" % (head[:10], REMOTE, BRANCH, remote[:10]))
    if git("rev-parse", "-q", "--verify", "refs/tags/" + tag, check=False).returncode == 0:
        raise Abort("tag %s already exists locally" % tag)
    if git("ls-remote", "--tags", REMOTE, "refs/tags/" + tag).stdout.strip():
        raise Abort("tag %s already exists on %s" % (tag, REMOTE))
    check_identity()
    view = gh("release", "view", tag, check=False)
    if view.returncode == 0:
        raise Abort("a release for %s already exists" % tag)
    if "not found" not in (view.stderr + view.stdout).lower():
        raise Abort("cannot tell whether a release for %s exists: %s" % (tag, (view.stderr or view.stdout).strip()))
    return head


# --- packaging and verification -------------------------------------------------

def variant_ids():
    ids = []
    with open(os.path.join(ROOT, "tv", "variants.tab"), encoding="utf-8") as f:
        for line in f:
            s = line.strip()
            if s and not s.startswith("#"):
                ids.append(s.split()[0])
    return set(ids)


def ar_members(data):
    if data[:8] != b"!<arch>\n":
        raise Abort("ipk is not an ar archive")
    out, pos = {}, 8
    while pos + 60 <= len(data):
        name = data[pos:pos + 16].decode().strip().rstrip("/")
        size = int(data[pos + 48:pos + 58].decode().strip())
        out[name] = data[pos + 60:pos + 60 + size]
        pos += 60 + size + (size % 2)
    return out


def tar_files(gz):
    out = {}
    with tarfile.open(fileobj=io.BytesIO(gz), mode="r:gz") as tar:
        for m in tar.getmembers():
            if m.isfile():
                out[m.name] = tar.extractfile(m).read()
    return out


def plugin_variants(files, marker):
    found = set()
    for name in files:
        m = re.search(re.escape(marker) + r"plugins/([^/]+)/" + re.escape(PLUGIN) + "$", name)
        if m:
            found.add(m.group(1))
    return found


def verify_package(version, app_id, assets):
    """assets: dict name -> path. Checks the built files, not the sources."""
    for path in assets.values():
        if not os.path.isfile(path):
            raise Abort("missing build output %s" % path)
    ipk_name = "%s_%s_all.ipk" % (app_id, version)
    manifest_name = "%s.manifest.json" % app_id
    ipk = read(assets[ipk_name])

    sums = {}
    for line in read(os.path.join(OUT, "SHA256SUMS")).decode().splitlines():
        digest, _, name = line.partition("  ")
        sums[name] = digest
    for name, path in assets.items():
        if name == "SHA256SUMS":
            continue
        if sums.get(name) != sha256(read(path)):
            raise Abort("SHA256SUMS does not match %s" % name)
    plugin = os.path.join(OUT, PLUGIN)
    if os.path.isfile(plugin) and sums.get(PLUGIN) != sha256(read(plugin)):
        raise Abort("SHA256SUMS does not match %s" % PLUGIN)

    manifest = json.loads(read(assets[manifest_name]))
    if manifest.get("ipkHash", {}).get("sha256") != sha256(ipk):
        raise Abort("manifest ipkHash does not match the ipk")
    if manifest.get("version") != version or manifest.get("ipkUrl") != ipk_name:
        raise Abort("manifest version/ipkUrl do not match %s" % ipk_name)

    want = variant_ids()
    ipk_files = tar_files(ar_members(ipk)["data.tar.gz"])
    tv_files = tar_files(read(assets["tv-scripts.tar.gz"]))
    for label, files, marker in (("ipk", ipk_files, "/payload/"), ("tv-scripts.tar.gz", tv_files, "tv/")):
        got = plugin_variants(files, marker)
        if got != want:
            raise Abort("%s bundles variants %s, tv/variants.tab lists %s (missing: %s, extra: %s)"
                        % (label, sorted(got), sorted(want), sorted(want - got) or "-", sorted(got - want) or "-"))
    ipk_version = [d for n, d in ipk_files.items() if n.endswith("/payload/VERSION")]
    if [v.decode().strip() for v in ipk_version] != [version] or tv_files.get("tv/VERSION", b"").decode().strip() != version:
        raise Abort("VERSION inside the packages is not %s" % version)


def build_and_verify():
    app = json.loads(read(os.path.join(ROOT, "app", "appinfo.json")))
    app_id, version = app["id"], app["version"]
    p = run([sys.executable, "-B", os.path.join(ROOT, "build", "package.py")])
    for line in p.stdout.splitlines():
        if line.startswith("note:"):
            print(line)
    names = ["%s.manifest.json" % app_id, "%s_%s_all.ipk" % (app_id, version), "SHA256SUMS", "tv-scripts.tar.gz"]
    assets = {n: os.path.join(OUT, n) for n in names}
    verify_package(version, app_id, assets)
    return version, assets


# --- publishing -----------------------------------------------------------------

def undo_hint(tag, done):
    cmds = []
    if "release" in done:
        cmds.append("gh release delete %s --yes" % tag)
    if "pushed" in done:
        cmds.append("git push %s :refs/tags/%s" % (REMOTE, tag))
    if "tagged" in done:
        cmds.append("git tag -d %s" % tag)
    return cmds


def publish(tag, title, notes, assets):
    done = []
    try:
        git("tag", tag)
        done.append("tagged")
        git("push", REMOTE, "refs/tags/" + tag)
        done.append("pushed")
        gh("release", "create", tag, *assets.values(), "--draft", "--verify-tag",
           "--title", title, "--notes-file", notes)
        done.append("release")
        with tempfile.TemporaryDirectory(prefix="mkvdv-release-") as tmp:
            gh("release", "download", tag, "--dir", tmp)
            for name, path in assets.items():
                got = os.path.join(tmp, name)
                if not os.path.isfile(got):
                    raise Abort("asset %s missing after download" % name)
                if sha256(read(got)) != sha256(read(path)):
                    raise Abort("asset %s differs after download" % name)
        gh("release", "edit", tag, "--draft=false", "--latest")
        done.append("published")
    except Abort as e:
        print("error: %s" % e, file=sys.stderr)
        print("done so far: %s" % (", ".join(done) or "nothing"), file=sys.stderr)
        if "published" not in done and "release" in done:
            print("the release is still a DRAFT and not public.", file=sys.stderr)
        hints = undo_hint(tag, done)
        if hints:
            print("nothing was rolled back; to undo, run:", file=sys.stderr)
            for c in hints:
                print("  " + c, file=sys.stderr)
        return 1
    return 0


def main(argv=None):
    ap = argparse.ArgumentParser(description="Package and publish a GitHub release (dry run by default).")
    ap.add_argument("--notes", required=True, help="release notes file (English, ---, ## Deutsch)")
    ap.add_argument("--title", default="", help="text after the tag in the release title")
    ap.add_argument("--suffix", default="beta", help="tag suffix, '' for none (default: beta)")
    ap.add_argument("--publish", action="store_true", help="really tag, push and publish")
    args = ap.parse_args(argv)
    try:
        with open(args.notes, encoding="utf-8") as f:
            check_notes(f.read())
        version = json.loads(read(os.path.join(ROOT, "app", "appinfo.json")))["version"]
        tag = "v%s%s" % (version, "-" + args.suffix if args.suffix else "")
        head = check_repo(tag)
        version, assets = build_and_verify()
    except Abort as e:
        print("error: %s" % e, file=sys.stderr)
        return 1
    title = "%s — %s" % (tag, args.title) if args.title else tag
    print("tag:    %s (commit %s)" % (tag, head[:10]))
    print("title:  %s" % title)
    for name, path in assets.items():
        data = read(path)
        print("asset:  %-48s %9d  %s" % (name, len(data), sha256(data)))
    if not args.publish:
        print("dry run: nothing changed. Add --publish to release.")
        return 0
    rc = publish(tag, title, os.path.abspath(args.notes), assets)
    if rc == 0:
        print("published %s" % tag)
    return rc


if __name__ == "__main__":
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    sys.exit(main())
