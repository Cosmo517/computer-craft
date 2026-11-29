"""Run the tree farm tests: tree_farm.lua on a simulated turtle, world and GPS.

usage:  python tree_farm/tests/run.py               (all criteria, LuaJIT and Lua 5.1)
        python tree_farm/tests/run.py -v            (print every check)
        python tree_farm/tests/run.py --quick       (LuaJIT only)
        python tree_farm/tests/run.py C9 C13        (only those criteria)

Test files: tree_farm_test.lua (oak, docs/features/tree-farm-oak.md, C/P ids)
and spruce_test.lua (docs/features/tree-farm-spruce.md, S ids).

* The Lua code runs under LuaJIT and plain Lua 5.1 (lupa). Without lupa in
  this Python, it re-runs itself with navhud/.venv (create that once with
  python navhud/tests/run_all.py, or pip install lupa).
* Nothing is written anywhere: the turtle's disk and world live in memory.
"""
import os, re, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
VENV = os.path.join(ROOT, "navhud", ".venv")
VPY = os.path.join(VENV, "Scripts", "python.exe") if os.name == "nt" else os.path.join(VENV, "bin", "python")


def ensure_lupa():
    try:
        import lupa  # noqa: F401
        return
    except ImportError:
        pass
    if os.path.abspath(sys.executable).lower() == os.path.abspath(VPY).lower() or not os.path.exists(VPY):
        print("lupa not found. Run python navhud/tests/run_all.py once (it creates navhud/.venv) or pip install lupa")
        sys.exit(2)
    sys.exit(subprocess.call([VPY, os.path.abspath(__file__)] + sys.argv[1:]))


FILES = [("tree_farm", "tree_farm_test.lua"), ("spruce", "spruce_test.lua")]


def child(engine, only, test):
    if engine == "luajit":
        import lupa.luajit21 as lupa
    else:
        import lupa.lua51 as lupa
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    g.ROOT = ROOT.replace("\\", "/")
    g.ONLY = only
    g.ENGINE = engine
    lua.execute('dofile(ROOT .. "/tree_farm/tests/" .. ...)', test)


def judge(code, out):
    lines = out.splitlines()
    bad = [l for l in lines if re.search(r"^FAIL|Traceback|LuaError|SIM: unknown global|SIM: global", l)]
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
    if len(sys.argv) >= 5 and sys.argv[1] == "--child":
        child(sys.argv[2], sys.argv[3], sys.argv[4])
        return
    ensure_lupa()
    verbose = "-v" in sys.argv[1:]
    quick = "--quick" in sys.argv[1:]
    only = ",".join(a for a in sys.argv[1:] if not a.startswith("-"))
    failed = []
    for engine, (name, test) in [(e, f) for f in FILES for e in ["luajit"] + ([] if quick else ["lua51"])]:
        p = subprocess.run([sys.executable, "-I", os.path.abspath(__file__), "--child", engine, only, test],
                           capture_output=True, text=True, encoding="utf-8", errors="replace")
        out = p.stdout + p.stderr
        ok, summ, bad = judge(p.returncode, out)
        label = name + ("" if engine == "luajit" else " (lua5.1)")
        print("%-4s %-20s %s" % ("ok" if ok else "FAIL", label, summ))
        if verbose:
            print(out)
        elif not ok:
            for l in bad[:60]:
                print("       " + l)
        if not ok:
            failed.append(label)
    print()
    print("ALL PASSED" if not failed else "FAILED: " + " ".join(failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
