"""Run every auto-update test.

usage:  python updater/tests/run.py [name ...]     (default: all)
        python updater/tests/run.py -v updater      (print full output)
        python updater/tests/run.py --quick updater (LuaJIT only; release.ps1 uses this)

names:  updater   updater/startup.lua on a simulated computer + a fixture GitHub
                  (independent of the repo's versions: the release gate runs it)
        manifest  the repo's manifest.lua against the expected program table
        woolcfg   wool_farm.lua reading wool.cfg
        playerinfo player_info.lua finding its peripherals, reading player_info.cfg
        smelter   super_smelter.lua's base alerts on stub chests and furnaces
        release   tools/release.ps1 on temp git repos (PowerShell)
        e2e       release.ps1 into a local bare repo, then the simulated computer
                  installs and updates from it (PowerShell + Lua)
        cobalt    every Lua file in manifest.lua: locals limit of CC's compiler
                  (no Java needed), and a compile with CC:Tweaked's own compiler
                  (Cobalt) when a JDK and a CC:Tweaked jar are found locally

* Lua tests run under LuaJIT and plain Lua 5.1 (lupa). Without lupa in this
  Python, it re-runs itself with navhud/.venv (create that once with
  python navhud/tests/run_all.py, or pip install lupa).
* Nothing is written to the repo or to a Minecraft folder: the simulated
  computers live in memory, the release tests in a temp folder.
"""
import os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
VENV = os.path.join(ROOT, "navhud", ".venv")
VPY = os.path.join(VENV, "Scripts", "python.exe") if os.name == "nt" else os.path.join(VENV, "bin", "python")
LUA_TESTS = {"updater": "updater_test.lua", "woolcfg": "woolcfg_test.lua", "manifest": "manifest_test.lua",
             "playerinfo": "playerinfo_test.lua", "smelter": "smelter_test.lua"}


def ensure_lupa():
    try:
        import lupa  # noqa: F401
        return
    except ImportError:
        pass
    if os.path.abspath(sys.executable).lower() == os.path.abspath(VPY).lower() or not os.path.exists(VPY):
        print("lupa not found. Run python navhud/tests/run_all.py once (it creates navhud/.venv) or pip install lupa")
        sys.exit(2)  # cannot run (release.ps1 tells this apart from a failure)
    sys.exit(subprocess.call([VPY, os.path.abspath(__file__)] + sys.argv[1:]))


def child(engine, test):
    """Runs one Lua test file in this process (called as: run.py --child <engine> <file>)."""
    if engine == "luajit":
        import lupa.luajit21 as lupa
    else:
        import lupa.lua51 as lupa
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    lua.globals().ROOT = ROOT.replace("\\", "/")
    lua.execute('dofile(ROOT .. "/updater/tests/" .. ...)', test)


def run_child(engine, test):
    p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "--child", engine, test],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    return p.returncode, p.stdout + p.stderr


def run_release():
    script = os.path.join(ROOT, "tools", "tests", "release_test.ps1")
    p = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script],
                       capture_output=True, text=True, encoding="utf-8", errors="replace",
                       env=dict(os.environ, RELEASE_PYTHON=sys.executable))
    return p.returncode, p.stdout + p.stderr


def run_e2e():
    p = subprocess.run([sys.executable, os.path.join(HERE, "e2e_test.py")], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    return p.returncode, p.stdout + p.stderr


def run_cobalt():
    p = subprocess.run([sys.executable, os.path.join(HERE, "cobalt_check.py")], capture_output=True, text=True,
                       encoding="utf-8", errors="replace")
    return p.returncode, p.stdout + p.stderr


def judge(code, out):
    lines = out.splitlines()
    bad = [l for l in lines if re.search(r"^FAIL|Traceback|LuaError|SIM: unknown global", l)]
    summ = "?"
    for l in lines:
        m = re.search(r"(\d+) passed, (\d+) failed", l)
        if m:
            summ = m.group(0)
    if code != 0:
        bad.append("(exit code %d)" % code)
    if "ALL TESTS PASSED" not in out:
        bad.append("(no ALL TESTS PASSED)")
    return not bad, summ, bad


def main():
    if len(sys.argv) >= 4 and sys.argv[1] == "--child":
        child(sys.argv[2], sys.argv[3])
        return
    ensure_lupa()
    args = [a for a in sys.argv[1:] if a not in ("-v", "--quick")]
    quick = "--quick" in sys.argv[1:]
    verbose = "-v" in sys.argv[1:]
    names = args or ["updater", "manifest", "woolcfg", "playerinfo", "smelter", "release", "e2e", "cobalt"]
    failed = []
    for name in names:
        runs = [(name, None)] if name in ("release", "e2e", "cobalt") else [(name, "luajit")] + ([] if quick else [(name, "lua51")])
        for n, engine in runs:
            label = n if engine in (None, "luajit") else n + " (lua5.1)"
            if n == "release":
                code, out = run_release()
            elif n == "e2e":
                code, out = run_e2e()
            elif n == "cobalt":
                code, out = run_cobalt()
            elif n in LUA_TESTS:
                code, out = run_child(engine, LUA_TESTS[n])
            else:
                sys.exit("unknown test " + n)
            ok, summ, bad = judge(code, out)
            print("%-4s %-20s %s" % ("ok" if ok else "FAIL", label, summ))
            for l in out.splitlines():
                if l.startswith(("SKIP", "WARN")):
                    print("       " + l)
            if verbose:
                print(out)
            elif not ok:
                for l in bad[:40]:
                    print("       " + l)
            if not ok:
                failed.append(label)
    print()
    print("ALL PASSED" if not failed else "FAILED: " + " ".join(failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
