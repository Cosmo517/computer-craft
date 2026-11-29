"""End to end: tools/release.ps1 releases a temp copy of the repo into a local
bare repo; the simulated computer (boot.py --repo) then installs and updates
from that bare repo. Checks that the manifest PowerShell writes is the one the
Lua updater accepts (versions, byte sizes from git). Run via run.py e2e.

The temp copy has every "-- version: N" header set to 1 (a first release), so
the test does not depend on the repo's versions.

disk_test: a full 1,000,000-byte NavHUD computer (the previous release's
navhud, .update/orig, a 150-record hub_state, nav.db with 3 backups, radar.db,
a 200-entry visits.db) takes this update and a following one, with room left
to save hub_state (merged-hud-alerts.md section 7).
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


VERSION_RE = re.compile(rb"^-- version: \d+\n")


def first_release_headers(work, paths):
    """Every repo file in the temp copy starts at version 1."""
    for f in paths:
        path = os.path.join(work, f)
        body = open(path, "rb").read()
        if VERSION_RE.match(body):
            open(path, "wb").write(VERSION_RE.sub(b"-- version: 1\n", body, count=1))


def bump(path, comment):
    body = open(path, "rb").read()
    m = re.match(rb"^-- version: (\d+)\n", body)
    n = int(m.group(1)) + 1
    open(path, "wb").write(b"-- version: %d\n" % n + body[m.end():] + b"-- " + comment.encode() + b"\n")
    return n


def boot(pc, remote, *extra):
    p = subprocess.run([sys.executable, os.path.join(HERE, "boot.py"), pc, "--repo", remote] + list(extra),
                       capture_output=True, text=True)
    return p.stdout + p.stderr


DISK = 1000000


def lua_str(s):
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def big_hub_state():
    """150 records, every text at its maximum length (hublib limits), 20 sources."""
    recs, srcs = [], []
    for i in range(1, 151):
        src = ("source%02d" % (i % 20)).ljust(16, "x")
        cond = i % 3 == 0
        recs.append("{ id = %d, kind = %s, skey = %s, src = %s, cid = %d, %ssev = \"warn\", title = %s, "
                    "detail = %s, first = 1767225600000, last = 1767225600000, order = 1767225600000, "
                    "raised = 1767225600000, count = 1, acked = false, hud = true, boot = 1767225600000 }"
                    % (i, '"cond"' if cond else '"event"', lua_str("%d:%s" % (i % 20, src)), lua_str(src), i % 20,
                       ("key = %s, " % lua_str(("k%03d" % i).ljust(32, "k"))) if cond else "",
                       lua_str(("Title %03d " % i).ljust(40, "T")), lua_str(("Detail %03d " % i).ljust(200, "d"))))
    for c in range(20):
        src = ("source%02d" % c).ljust(16, "x")
        srcs.append("[%s] = { src = %s, cid = %d, boot = 1767225600000, lastSeq = 99, bootFirst = 1767225600000, "
                    "lastHeard = 1767225600000, monitored = true, n = 12345, open = {} }"
                    % (lua_str("%d:%s" % (c, src)), lua_str(src), c))
    return ("{ v = 1, nextId = 151, records = {\n  " + ",\n  ".join(recs) + "\n}, sources = {\n  "
            + ",\n  ".join(srcs) + "\n} }\n")


def big_visits():
    rows = ['{ t = %d, name = "Player%010d", trusted = false, zone = "base_zone_name", kind = "enter" }'
            % (1767225600 + i, i) for i in range(200)]
    return "{\n  " + ",\n  ".join(rows) + "\n}\n"


def disk_used(out):
    m = re.findall(r"---- disk used (\d+) of (\d+) bytes", out)
    return int(m[-1][0]) if m else None


def disk_test(tmp):
    """merged-hud-alerts.md section 7: the update fits on a full NavHUD computer."""
    work, remote, pc = os.path.join(tmp, "dwork"), os.path.join(tmp, "dremote.git"), os.path.join(tmp, "dpc")
    os.makedirs(work)
    # the previous release, exactly as it is on the release branch
    arch = subprocess.run(["git", "-C", ROOT, "archive", "--format=tar", "release"], capture_output=True)
    if arch.returncode != 0:
        check("disk test: previous release found (git archive release)", False, arch.stderr.decode(errors="replace"))
        return
    import io, tarfile
    tarfile.open(fileobj=io.BytesIO(arch.stdout)).extractall(work)
    git("init", "-q", "--bare", "-b", "main", remote)
    git("init", "-q", "-b", "main", work)
    git("config", "user.name", "E2E Test", cwd=work)
    git("config", "user.email", "e2e@example.invalid", cwd=work)
    git("add", "-A", cwd=work)
    git("commit", "-q", "-m", "previous release", cwd=work)
    git("remote", "add", "origin", remote, cwd=work)
    git("push", "-q", "origin", "main", cwd=work)
    git("push", "-q", "origin", "main:release", cwd=work)
    out = boot(pc, remote, "--input", "navhud", "--disk", str(DISK))
    check("disk test: the previous release's navhud installs", "result: ok" in out and "navhud -> true" in out, out)

    # a full computer: .update/orig copies, data files at realistic sizes
    names = [n for n in os.listdir(pc) if n.endswith(".lua") and n != "startup.lua"]
    os.makedirs(os.path.join(pc, ".update", "orig"), exist_ok=True)
    for n in names:
        shutil.copyfile(os.path.join(pc, n), os.path.join(pc, ".update", "orig", n))
    fix = os.path.join(ROOT, "navhud", "tests", "sim", "fixtures")
    graph = open(os.path.join(fix, "graph_current.txt"), "rb").read()
    for n in ["nav.db", "nav.db.bak1", "nav.db.bak2", "nav.db.bak3"]:
        open(os.path.join(pc, n), "wb").write(graph)
    shutil.copyfile(os.path.join(fix, "radar_current.txt"), os.path.join(pc, "radar.db"))
    hub_state = big_hub_state().encode()
    open(os.path.join(pc, "hub_state"), "wb").write(hub_state)
    open(os.path.join(pc, "visits.db"), "wb").write(big_visits().encode())
    open(os.path.join(pc, "basehub.cfg"), "w").write('{ channel = 4210, key = "k" }')
    need = max(len(hub_state), 500)  # hub_state.tmp is written before the old file is deleted
    print("disk test: hub_state %d bytes, nav.db %d bytes (x4)" % (len(hub_state), len(graph)))

    # this release: the working tree's files over the previous release
    manifest = open(os.path.join(ROOT, "manifest.lua"), encoding="utf-8").read()
    paths = re.findall(r'path\s*=\s*"([^"]+)"', manifest)
    old = re.findall(r'path\s*=\s*"([^"]+)"', open(os.path.join(work, "manifest.lua"), encoding="utf-8").read())
    for f in old:
        if f not in paths and os.path.exists(os.path.join(work, f)):
            os.remove(os.path.join(work, f))
    tests = ["updater/tests/run.py", "updater/tests/updater_test.lua", "updater/tests/check_release.py",
             "updater/tests/sim/ccsim.lua", "updater/tests/sim/check_release.lua"]
    for f in [".gitattributes", "manifest.lua", "tools/release.ps1"] + paths + tests:
        os.makedirs(os.path.dirname(os.path.join(work, f)) or work, exist_ok=True)
        shutil.copyfile(os.path.join(ROOT, f), os.path.join(work, f))
    git("add", "-A", cwd=work)
    git("commit", "-q", "-m", "this release", cwd=work)
    code, rel = release(work)
    check("disk test: this release", code == 0 and "Released" in rel, rel)
    out = boot(pc, remote, "--disk", str(DISK))
    used = disk_used(out)
    print("disk test: after this update %s of %d bytes used" % (used, DISK))
    check("disk test: this update succeeds on the full disk", "result: ok" in out and "Out of space" not in out
          and "updated navhud.lua" in out and os.path.exists(os.path.join(pc, "hubapp.lua")), out)
    check("disk test: room left to save hub_state after it", used is not None and DISK - used >= need,
          "free %s, need %d" % (used is not None and DISK - used, need))
    out = boot(pc, remote, "--disk", str(DISK))  # second boot: the new updater runs (its setup gate times out)
    check("disk test: next boot runs navhud", "navhud -> true" in out, out)

    # a following release changing navhud.lua and hubapp.lua
    bump(os.path.join(work, "navhud", "src", "navhud.lua"), "e2e: next release")
    bump(os.path.join(work, "status_hub", "hubapp.lua"), "e2e: next release")
    git("commit", "-q", "-am", "next release", cwd=work)
    code, rel = release(work)
    check("disk test: the following release", code == 0, rel)
    out = boot(pc, remote, "--disk", str(DISK))
    used = disk_used(out)
    print("disk test: after the following update %s of %d bytes used" % (used, DISK))
    check("disk test: the following update succeeds", "result: ok" in out and "Out of space" not in out
          and "updated navhud.lua" in out and "updated hubapp.lua" in out, out)
    check("disk test: room left to save hub_state after that", used is not None and DISK - used >= need,
          "free %s, need %d" % (used is not None and DISK - used, need))
    check("disk test: data files untouched", open(os.path.join(pc, "hub_state"), "rb").read() == hub_state
          and open(os.path.join(pc, "nav.db.bak3"), "rb").read() == graph)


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
        first_release_headers(work, re.findall(r'path\s*=\s*"([^"]+)"', manifest))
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
        out = boot(pc, remote, "--input", "navhud")
        check("fresh computer installs navhud from the released repo",
              "result: ok" in out and "navhud -> true" in out and "new     hublib.lua v1" in out, out)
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
            f.write('{ program = "navhud", branch = "main" }')
        git("push", "-q", "origin", "main", cwd=work)
        out = boot(pc, remote)
        check("main computer: downloads everything, replaces only notify.lua",
              "updated notify.lua" in out and "changed notify.lua" in out and "changed hublib.lua" not in out, out)

        # harness: branch names are matched exactly, as on GitHub
        with open(os.path.join(pc, "update.cfg"), "w") as f:
            f.write('{ program = "navhud", branch = "Release" }')
        out = boot(pc, remote)
        check("boot.py --repo: 'Release' is not 'release'", "manifest: Not Found" in out, out)

        # harness: --fault stale on a real release
        with open(os.path.join(pc, "update.cfg"), "w") as f:
            f.write('{ program = "navhud", branch = "release" }')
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
        disk_test(tmp)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)
    print("%d passed, %d failed" % (passed, failed))
    if failed == 0:
        print("ALL TESTS PASSED")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
