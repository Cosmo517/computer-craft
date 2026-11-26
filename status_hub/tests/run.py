"""Run every status hub test on throw-away copies.

usage:  python status_hub/tests/run.py [name ...]     (default: all)
        python status_hub/tests/run.py -v hublib_test (print full output)

names: notify_test hublib_test hubsend_test buttonmanager_test startup_test ui_<script> install

* Uses lupa (real Lua 5.1 / LuaJIT). If the current Python has no lupa, it
  re-runs itself with navhud/.venv (create that with navhud/tests/run_all.py).
* Every run gets a fresh temp folder with copies of libs/notify.lua,
  libs/ButtonManager.lua, status_hub/*.lua and the tests. Nothing is written
  to the repo or to a Minecraft folder.
"""
import os, re, shutil, subprocess, sys, tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
HUB = os.path.dirname(HERE)
ROOT = os.path.dirname(HUB)
SIM = os.path.join(HERE, "sim")
UI = os.path.join(HERE, "ui")
VENV = os.path.join(ROOT, "navhud", ".venv")
VPY = os.path.join(VENV, "Scripts", "python.exe") if os.name == "nt" else os.path.join(VENV, "bin", "python")


def ensure_lupa():
    try:
        import lupa  # noqa: F401
        return
    except ImportError:
        pass
    if os.path.abspath(sys.executable).lower() == os.path.abspath(VPY).lower() or not os.path.exists(VPY):
        sys.exit("lupa not found. Run navhud/tests/run_all.py once (it creates navhud/.venv) or pip install lupa")
    sys.exit(subprocess.call([VPY, os.path.abspath(sys.argv[0])] + sys.argv[1:]))


def is_game_folder(path):
    p = os.path.realpath(path).replace("\\", "/").lower()
    return "/computercraft/computer/" in p or "/saves/" in p or "prismlauncher" in p


def fresh_dir():
    d = tempfile.mkdtemp(prefix="status_hub_test_")
    assert not is_game_folder(d), d
    for f in ("notify.lua", "ButtonManager.lua"):
        shutil.copy(os.path.join(ROOT, "libs", f), d)
    for folder in (HUB, HERE, SIM):
        for f in os.listdir(folder):
            if f.endswith(".lua"):
                shutil.copy(os.path.join(folder, f), d)
    return d


def run_lua(d, prog, extras=(), env_extra=None, stdin_text=None, engine="luajit"):
    env = dict(os.environ)
    env["LUA_ENGINE"] = engine
    env.update(env_extra or {})
    cmd = [sys.executable, "-I", os.path.join(SIM, "run_lua.py"), d, prog] + [os.path.join(d, e) for e in extras]
    p = subprocess.run(cmd, cwd=d, env=env, capture_output=True, text=True, encoding="utf-8",
                       errors="replace", input=stdin_text)
    return p.returncode, p.stdout + p.stderr


def ui_names():
    if not os.path.isdir(UI):
        return []
    return sorted("ui_" + f[:-4] for f in os.listdir(UI) if f.endswith(".txt"))


BAD = re.compile(r"^FAIL|STRICT:|HARNESS ERROR|Traceback|LuaError")


def judge(code, out):
    lines = out.splitlines()
    bad = [l for l in lines if BAD.search(l)]
    summ = "?"
    for l in lines:
        m = re.search(r"(\d+) passed, (\d+) failed", l)
        if m:
            summ = m.group(0)
            if int(m.group(2)) != 0:
                bad.append(l)
    if code != 0:
        bad.append("(exit code %d)" % code)
    if summ == "?":
        bad.append("(no summary line)")
    if "ALL TESTS PASSED" not in out:
        bad.append("(no ALL TESTS PASSED)")
    return not bad, summ, bad


def run_install_test():
    script = os.path.join(HERE, "install_test.ps1")
    p = subprocess.run(["powershell", "-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File", script],
                       capture_output=True, text=True, encoding="utf-8", errors="replace")
    return p.returncode, p.stdout + p.stderr


def main():
    ensure_lupa()
    args = [a for a in sys.argv[1:] if a != "-v"]
    verbose = "-v" in sys.argv[1:]
    names = args or (["notify_test", "hublib_test", "hubsend_test", "buttonmanager_test", "startup_test"] + ui_names() + ["install"])
    runs = []
    for name in names:  # every Lua test runs under LuaJIT (like Cobalt) and plain Lua 5.1
        runs += [(name, None)] if name == "install" else [(name, "luajit"), (name, "lua51")]
    failed = []
    for name, engine in runs:
        label = name if engine in (None, "luajit") else name + " (lua5.1)"
        if name == "install":
            code, out = run_install_test()
        else:
            d = fresh_dir()
            try:
                if name.startswith("ui_"):
                    shutil.copy(os.path.join(UI, name[3:] + ".txt"), os.path.join(d, "script.txt"))
                    code, out = run_lua(d, "hubsim.lua", env_extra={"HUBSIM_SCRIPT": os.path.join(d, "script.txt")},
                                        engine=engine)
                else:
                    code, out = run_lua(d, name + ".lua", ["strict.lua"] if name == "hublib_test" else [], engine=engine)
            finally:
                shutil.rmtree(d, ignore_errors=True)
        ok, summ, bad = judge(code, out)
        print("%-4s %-30s %s" % ("ok" if ok else "FAIL", label, summ))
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
