"""Run every NavHUD test on throw-away copies.

usage:  python tests/run_all.py [name ...]      (names: navtest radartest scen1 ... ; default all)
        python tests/run_all.py -v scen3          (print the full output of each run)

* Creates <repo>/.venv with lupa (real Lua 5.1 + LuaJIT) the first time.
* Every run gets a fresh temp folder with copies of src/, the tests and the
  fixtures it needs. Nothing is ever run in, or written to, a Minecraft
  computer folder.
"""
import os, re, shutil, subprocess, sys, tempfile

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SRC = os.path.join(REPO, "src")
TESTS = os.path.join(REPO, "tests")
SIM = os.path.join(TESTS, "sim")
FIX = os.path.join(SIM, "fixtures")
ROOT = os.path.dirname(REPO)
VENV = os.path.join(REPO, ".venv")
VPY = os.path.join(VENV, "Scripts", "python.exe") if os.name == "nt" else os.path.join(VENV, "bin", "python")


def ensure_lupa():
    try:
        import lupa  # noqa: F401
        return
    except ImportError:
        pass
    if os.path.abspath(sys.executable).lower() == os.path.abspath(VPY).lower():
        sys.exit("lupa is missing from .venv; delete .venv and run again")
    if not os.path.exists(VPY):
        print("Creating .venv with lupa ...")
        subprocess.check_call([sys.executable, "-m", "venv", VENV])
        subprocess.check_call([VPY, "-m", "pip", "install", "--quiet", "lupa"])
    sys.exit(subprocess.call([VPY, os.path.abspath(__file__)] + sys.argv[1:]))


def is_game_folder(path):
    p = os.path.realpath(path).replace("\\", "/").lower()
    return "/computercraft/computer/" in p or "/saves/" in p


HUB_FILES = [os.path.join(ROOT, "libs", "notify.lua"), os.path.join(ROOT, "libs", "ButtonManager.lua")] +     [os.path.join(ROOT, "status_hub", f) for f in ("hublib.lua", "hubapp.lua", "hubui.lua")]


def fresh_dir():
    d = tempfile.mkdtemp(prefix="navhud_test_")
    assert not is_game_folder(d), d
    for f in HUB_FILES:  # NavHUD is also the base status hub
        shutil.copy(f, d)
    for f in os.listdir(SRC):
        if f.endswith(".lua"):
            shutil.copy(os.path.join(SRC, f), d)
    for f in os.listdir(TESTS):
        if f.endswith(".lua"):
            shutil.copy(os.path.join(TESTS, f), d)
    return d


def run_lua(d, prog, extras, engine=None):
    assert not is_game_folder(d), d
    env = dict(os.environ)
    if engine:
        env["LUA_ENGINE"] = engine
    else:
        env.pop("LUA_ENGINE", None)
    cmd = [sys.executable, "-I", os.path.join(SIM, "run_lua.py"), d, prog] + [os.path.join(SIM, e) for e in extras]
    p = subprocess.run(cmd, cwd=d, env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
    return p.returncode, p.stdout + p.stderr


def put(d, fixture, name):
    shutil.copy(os.path.join(FIX, fixture), os.path.join(d, name))


# hub_state as the old status hub saved it (one warn event from computer 5)
OLD_HUB_STATE = ('{ v = 1, nextId = 2, records = { { id = 1, kind = "event", skey = "5:smelter", src = "smelter", '
                 'cid = 5, sev = "warn", title = "Old alert", detail = "from the old hub", first = 1000, last = 1000, '
                 'order = 1000, raised = 1000, count = 1, acked = false, hud = true } }, sources = { ["5:smelter"] = '
                 '{ src = "smelter", cid = 5, boot = 1, lastSeq = 1, bootFirst = 1000, lastHeard = 1000, '
                 'monitored = true, open = {} } } }')

RADAR12 = ('{ zones = { { x = 208.15, y = 64, z = -108.68, dim = "overworld", r = 50, name = "base" } }, '
           'trusted = { gammerpro2000 = "GammerPro2000" } }')


def setup_scen(name, d):
    """Fixtures per scenario (always copies)."""
    if name == "scen2":  # scen2 starts from the graph scen1 leaves behind
        run_lua(d, "navhud.lua", ["mockcc.lua", "mock_sched.lua", "scen1.lua"], "luajit")
        for f in os.listdir(d):
            if f.startswith("radar.db"):
                os.remove(os.path.join(d, f))
    if name in ("scen5", "scen8", "scen10", "scen11", "scen12", "scen13"):
        put(d, "graph_orig.txt", "nav.db")
    if name == "scen10":
        with open(os.path.join(d, "nav.db.bak1"), "w") as f:
            f.write("OLD BACKUP")
    if name in ("scen12", "scen19"):
        with open(os.path.join(d, "radar.db"), "w") as f:
            f.write(RADAR12)
    if name == "scen17":  # HUD defaults must match the baseline's HUD exactly
        put(d, "hud_golden.txt", "hud_golden.txt")
        with open(os.path.join(d, "radar.db"), "w") as f:
            f.write('{ zones = {}, trusted = { steve = "Steve" } }')
    if name == "scen18":  # a corrupt hud.cfg must be tolerated
        with open(os.path.join(d, "hud.cfg"), "w") as f:
            f.write("{ elements = { card = {{{ broken")
    if name == "scen20":  # the base status hub inside NavHUD
        with open(os.path.join(d, "basehub.cfg"), "w") as f:
            f.write('{ channel = 4210, key = "k" }')
        with open(os.path.join(d, "radar.db"), "w") as f:
            f.write('{ zones = {}, trusted = { steve = "Steve" } }')
    if name in ("scen21", "scen22", "scen23"):  # hub missing a module / a crash: hub_state from the old hub
        with open(os.path.join(d, "hub_state"), "wb") as f:
            f.write(OLD_HUB_STATE.encode("utf-8"))
        with open(os.path.join(d, "radar.db"), "w") as f:
            f.write('{ zones = {}, trusted = { steve = "Steve" } }')
    if name == "scen21":
        os.remove(os.path.join(d, "hubapp.lua"))
    if name == "scen22":
        os.remove(os.path.join(d, "notify.lua"))
        shutil.copy(os.path.join(SIM, "scen21.lua"), d)
    if name == "scen16":  # the user's current files, loaded unchanged
        put(d, "graph_current.txt", "nav.db")
        put(d, "radar_current.txt", "radar.db")


def scenario_names():
    names = [f[:-4] for f in os.listdir(SIM) if re.match(r"^scen\d+\.lua$", f)]
    return sorted(names, key=lambda n: int(n[4:]))


BAD = re.compile(r"FAIL|STRICT:|SCENARIO ERROR|MOCK: program ignores|NavHUD crashed")


def judge(code, out, summary_re):
    lines = out.splitlines()
    bad = [l for l in lines if BAD.search(l)]
    m = None
    for l in lines:
        mm = re.search(summary_re, l)
        if mm:
            m = mm
    if code != 0:
        bad.append("(exit code %d)" % code)
    if not m:
        bad.append("(no summary line)")
    elif int(m.group(2)) != 0:
        bad.append(m.group(0))
    return (not bad), (m.group(0) if m else "?"), bad


def main():
    ensure_lupa()
    args = [a for a in sys.argv[1:] if a != "-v"]
    verbose = "-v" in sys.argv[1:]
    all_names = ["navtest", "radartest"] + scenario_names()
    extra_units = sorted(f[:-4] for f in os.listdir(TESTS) if f.endswith("test.lua") and f[:-4] not in all_names)
    all_names = all_names[:2] + extra_units + all_names[2:]
    names = args or all_names
    failed = []
    for name in names:
        d = fresh_dir()
        try:
            if name.startswith("scen"):
                setup_scen(name, d)
                code, out = run_lua(d, "navhud.lua", ["mockcc.lua", "mock_sched.lua", name + ".lua", "strict.lua"], "luajit")
                ok, summ, bad = judge(code, out, r"SCENARIO: (\d+) passed, (\d+) failed")
            else:
                code, out = run_lua(d, name + ".lua", ["strict.lua"])
                ok, summ, bad = judge(code, out, r"(\d+) passed, (\d+) failed")
                if "ALL TESTS PASSED" not in out:
                    ok = False
        finally:
            shutil.rmtree(d, ignore_errors=True)
        print("%-4s %-10s %s" % ("ok" if ok else "FAIL", name, summ))
        if verbose:
            print(out)
        elif not ok:
            for l in bad[:30]:
                print("       " + l)
        if not ok:
            failed.append(name)
    print()
    print("ALL PASSED" if not failed else "FAILED: " + " ".join(failed))
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
