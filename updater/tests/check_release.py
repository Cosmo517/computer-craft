"""Check a release tree the way the computers will see it (used by tools/release.ps1).

usage:  python updater/tests/check_release.py TREE_DIR

TREE_DIR holds manifest.lua as it will be released and every file it lists,
byte for byte. Every listed Lua file must compile, every config must return a
table, and on a simulated fresh computer the tree's own updater must install
and start every program, then find it up to date at the next boot.

exit 0: fine.  1: problems (printed).  2: cannot run (no lupa).
"""
import os, subprocess, sys

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
VENV = os.path.join(ROOT, "navhud", ".venv")
VPY = os.path.join(VENV, "Scripts", "python.exe") if os.name == "nt" else os.path.join(VENV, "bin", "python")


def main():
    if len(sys.argv) != 2 or not os.path.isdir(sys.argv[1]):
        print(__doc__)
        sys.exit(2)
    try:
        import lupa.luajit21 as lupa
    except ImportError:
        if os.path.exists(VPY) and os.path.abspath(sys.executable).lower() != os.path.abspath(VPY).lower():
            sys.exit(subprocess.call([VPY, os.path.abspath(__file__)] + sys.argv[1:]))
        print("cannot run the Lua checks: lupa not found (python navhud/tests/run_all.py creates navhud/.venv)")
        sys.exit(2)
    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    g = lua.globals()
    g.ROOT = ROOT.replace("\\", "/")
    g.TREE = os.path.abspath(sys.argv[1]).replace("\\", "/")
    with open(os.path.join(HERE, "sim", "check_release.lua"), encoding="utf-8") as f:
        lua.execute(f.read())
    sys.stdout.flush()
    lua.execute("io.stdout:flush()")
    sys.exit(1 if g.PROBLEMS else 0)


if __name__ == "__main__":
    main()
