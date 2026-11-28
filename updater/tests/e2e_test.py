"""End to end: tools/release.ps1 releases a temp copy of the repo into a local
bare repo; the simulated computer (boot.py --repo) then installs and updates
from that bare repo. Checks that the manifest PowerShell writes is the one the
Lua updater accepts (versions, byte sizes from git). Run via run.py e2e.
"""
import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
passed = failed = 0


def check(name, cond, detail=""):
    global passed, failed
    if cond:
        passed += 1
        print("PASS " + name)
    else:
        failed += 1
        print("FAIL %s  (%s)" % (name, detail))


def git(*a, cwd=None):
    p = subprocess.run(["git"] + list(a), cwd=cwd, capture_output=True, text=True)
    if p.returncode != 0:
        raise RuntimeError("git %s: %s" % (" ".join(a), p.stderr))
    return p.stdout


def release(work):
    p = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File",
                        os.path.join(work, "tools", "release.ps1")], cwd=work, capture_output=True, text=True,
                       env=dict(os.environ, RELEASE_PYTHON=sys.executable))
    return p.returncode, p.stdout + p.stderr


def boot(pc, remote, *extra):
    p = subprocess.run([sys.executable, os.path.join(HERE, "boot.py"), pc, "--repo", remote] + list(extra),
                       capture_output=True, text=True)
    return p.stdout + p.stderr


def main():
    tmp = tempfile.mkdtemp(prefix="updater_e2e_")
    try:
        work, remote, pc = os.path.join(tmp, "work"), os.path.join(tmp, "remote.git"), os.path.join(tmp, "pc")
        manifest = open(os.path.join(ROOT, "manifest.lua"), encoding="utf-8").read()
        tests = ["updater/tests/run.py", "updater/tests/updater_test.lua", "updater/tests/check_release.py",
                 "updater/tests/sim/ccsim.lua", "updater/tests/sim/check_release.lua"]
        for f in [".gitattributes", "manifest.lua", "tools/release.ps1"] + re.findall(r'path\s*=\s*"([^"]+)"', manifest) + tests:
            os.makedirs(os.path.dirname(os.path.join(work, f)) or work, exist_ok=True)
            shutil.copyfile(os.path.join(ROOT, f), os.path.join(work, f))
        git("init", "-q", "--bare", "-b", "main", remote)
        git("init", "-q", "-b", "main", work)
        git("config", "user.name", "E2E Test", cwd=work)
        git("config", "user.email", "e2e@example.invalid", cwd=work)
        git("add", "-A", cwd=work)
        git("commit", "-q", "-m", "init", cwd=work)
        git("remote", "add", "origin", remote, cwd=work)
        git("push", "-q", "origin", "main", cwd=work)

        code, out = release(work)
        check("first release", code == 0 and "Released" in out, out)
        out = boot(pc, remote, "--input", "status_hub")
        check("fresh computer installs status_hub from the released repo",
              "result: ok" in out and "status_hub -> true" in out and "new     hublib.lua v1" in out, out)
        check("files equal the released blobs",
              open(os.path.join(pc, "hublib.lua"), "rb").read() == subprocess.run(
                  ["git", "-C", remote, "show", "release:status_hub/hublib.lua"], capture_output=True).stdout)
        out = boot(pc, remote)
        check("second boot: only the manifest", "downloads (1)" in out and "Up to date." in out, out)

        path = os.path.join(work, "status_hub", "hublib.lua")
        body = open(path, "rb").read()
        open(path, "wb").write(body.replace(b"-- version: 1\n", b"-- version: 2\n", 1) + b"-- v2\n")
        git("commit", "-q", "-am", "hublib v2", cwd=work)
        out = boot(pc, remote)
        check("before releasing: main changes reach no release computer", "downloads (1)" in out and "Up to date." in out, out)
        code, out = release(work)
        check("bumped release", code == 0, out)
        out = boot(pc, remote)
        check("release computer gets exactly the bumped file", "downloads (2)" in out and
              "updated hublib.lua v1 -> v2" in out and "added   .update/old/hublib.lua" in out, out)

        open(os.path.join(work, "libs", "notify.lua"), "ab").write(b"-- unbumped\n")
        git("commit", "-q", "-am", "notify unbumped", cwd=work)
        code, out = release(work)
        check("unbumped change refused", code != 0 and "libs/notify.lua: changed since the last release" in out, out)

        # a test computer on main sees it at once (contents differ)
        with open(os.path.join(pc, "update.cfg"), "w") as f:
            f.write('{ program = "status_hub", branch = "main" }')
        git("push", "-q", "origin", "main", cwd=work)
        out = boot(pc, remote)
        check("main computer: downloads everything, replaces only notify.lua",
              "updated notify.lua" in out and "changed notify.lua" in out and "changed hublib.lua" not in out, out)

        # harness: branch names are matched exactly, as on GitHub
        with open(os.path.join(pc, "update.cfg"), "w") as f:
            f.write('{ program = "status_hub", branch = "Release" }')
        out = boot(pc, remote)
        check("boot.py --repo: 'Release' is not 'release'", "manifest: Not Found" in out, out)

        # harness: --fault stale on a real release
        with open(os.path.join(pc, "update.cfg"), "w") as f:
            f.write('{ program = "status_hub", branch = "release" }')
        body = open(path, "rb").read()
        open(path, "wb").write(body.replace(b"-- version: 2\n", b"-- version: 3\n", 1))
        nb = open(os.path.join(work, "libs", "notify.lua"), "rb").read()
        open(os.path.join(work, "libs", "notify.lua"), "wb").write(nb.replace(b"-- version: 1\n", b"-- version: 2\n", 1))
        git("commit", "-q", "-am", "hublib v3, notify v2", cwd=work)
        code, out = release(work)
        check("release after the main detour", code == 0, out)
        out = boot(pc, remote, "--fault", "hublib.lua=stale")
        check("boot.py --fault stale: refused as a cached old file", "hublib.lua: got version 2, want 3" in out
              and "GitHub can serve old files" in out, out)
        out = boot(pc, remote)
        check("then the real file arrives", "updated hublib.lua" in out, out)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("%d passed, %d failed" % (passed, failed))
    if failed == 0:
        print("ALL TESTS PASSED")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
