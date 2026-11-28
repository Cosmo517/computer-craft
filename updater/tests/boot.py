"""Boot a simulated ComputerCraft computer running the updater, by hand.

usage:  python updater/tests/boot.py COMPUTER_DIR [options]

COMPUTER_DIR is an ordinary folder used as the computer's disk (created if
missing; refused inside a Minecraft folder). Boot it again and again to see
what each boot does; edit, add or delete files in it between boots. An empty
folder gets startup.lua from the served release first (like the wget line).

GitHub is simulated. By default every branch serves this working tree, with
manifest.lua filled in as tools/release.ps1 would (versions from the headers,
sizes from the files). --repo serves the branches of a git repo instead
(e.g. a temp clone you ran tools/release.ps1 in, or its bare remote).

options:
  --input TEXT        a line typed at the prompt (repeat for more)
  --arg TEXT          argument for startup, e.g. --arg main (choose on main)
  --fault KEY=KIND    KEY: '*', manifest.lua, a file name or a repo path.
                      KIND: offline blocked 404 hang truncate garbage empty
                      stale (an older copy: header one lower);
                      add xN to fail only the first N requests (offlinex2)
  --http-off          HTTP disabled in the mod config
  --crash-after N     power cut after N changes to the disk
  --disk BYTES        disk capacity (default 1000000, as CC)
  --run LIST          what each shell.run does: ok (normal exit), error,
                      terminate; e.g. --run error,error,ok (default ok)
  --ctrl-t SECONDS    press Ctrl+T at this simulated time (default: 600 s,
                      so a computer retrying forever still ends)
  --repo PATH         serve GitHub from this git repo's branches

examples:
  python updater/tests/boot.py %TEMP%\\pc1 --input wool_farm
  python updater/tests/boot.py %TEMP%\\pc1 --fault wool_farm.lua=truncate
  python updater/tests/boot.py %TEMP%\\pc1 --crash-after 12
  python updater/tests/boot.py %TEMP%\\pc1 --fault *=offline --run error,ok
"""
import argparse, os, shutil, subprocess, sys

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
        sys.exit("lupa not found. Run python navhud/tests/run_all.py once (it creates navhud/.venv) or pip install lupa")
    sys.exit(subprocess.call([VPY, os.path.abspath(__file__)] + sys.argv[1:]))


def is_game_folder(path):
    p = os.path.realpath(path).replace("\\", "/").lower()
    return "/computercraft/computer/" in p or "/saves/" in p or "prismlauncher" in p or "/.minecraft" in p


def main():
    ensure_lupa()
    import lupa.lua51 as lupa
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("dir")
    ap.add_argument("--input", action="append", default=[])
    ap.add_argument("--arg")
    ap.add_argument("--fault", action="append", default=[])
    ap.add_argument("--http-off", action="store_true")
    ap.add_argument("--crash-after", type=int)
    ap.add_argument("--disk", type=int)
    ap.add_argument("--run", default="")
    ap.add_argument("--ctrl-t", type=float)
    ap.add_argument("--repo")
    a = ap.parse_args()

    d = os.path.abspath(a.dir)
    if is_game_folder(d):
        sys.exit("refusing to use a Minecraft folder: " + d)
    if os.path.abspath(d).lower().startswith(os.path.abspath(ROOT).lower() + os.sep):
        sys.exit("use a folder outside the repo (e.g. under %TEMP%): " + d)
    os.makedirs(d, exist_ok=True)

    files, dirs = [], []
    for base, ds, fs in os.walk(d):
        rel = os.path.relpath(base, d).replace("\\", "/")
        for x in ds:
            dirs.append(x if rel == "." else rel + "/" + x)
        for x in fs:
            files.append(x if rel == "." else rel + "/" + x)

    branches = set()
    if a.repo:
        r = subprocess.run(["git", "-C", a.repo, "for-each-ref", "--format=%(refname:short)", "refs/heads"],
                           capture_output=True, text=True)
        if r.returncode != 0:
            sys.exit("--repo: not a git repo: " + a.repo)
        branches = set(r.stdout.split())

    def git_show(branch, path):
        # exact branch names only, like GitHub (git on Windows would also find "Release")
        if branch not in branches:
            return None
        p = subprocess.run(["git", "-C", a.repo, "show", "refs/heads/%s:%s" % (branch, path)], capture_output=True)
        return p.stdout if p.returncode == 0 else None

    lua = lupa.LuaRuntime(unpack_returned_tuples=True)
    t = lua.table
    faults = {}
    for f in a.fault:
        if "=" not in f:
            sys.exit("--fault needs KEY=KIND, e.g. hublib.lua=truncate")
        k, v = f.split("=", 1)
        faults[k] = v
    g = lua.globals()
    g.HOST = t(files=t(*files), dirs=t(*dirs), git_show=git_show)
    g.OPTS = t(root=ROOT.replace("\\", "/"), dir=d.replace("\\", "/"), repo=a.repo,
               inputs=t(*a.input), runs=t(*[r for r in a.run.split(",") if r]), faults=t(**faults) if faults else t(),
               http_off=a.http_off, crash_after=a.crash_after, disk=a.disk, ctrl_t=a.ctrl_t,
               terminate_default=600, arg=a.arg)
    with open(os.path.join(HERE, "sim", "boot.lua"), encoding="utf-8") as fh:
        lua.execute(fh.read())

    # write the disk back
    for x in os.listdir(d):
        p = os.path.join(d, x)
        shutil.rmtree(p) if os.path.isdir(p) else os.remove(p)
    for rel in g.OUT_DIRS.values():
        os.makedirs(os.path.join(d, rel), exist_ok=True)
    for rel in g.OUT_FILES.values():
        os.makedirs(os.path.dirname(os.path.join(d, rel)), exist_ok=True)
        g.WRITE_FILE(rel)
    print("(disk saved to %s)" % d)


if __name__ == "__main__":
    main()
