"""Status hub UI harness: runs the real hubapp.lua + hubui.lua (the hub inside
NavHUD, driven by a small stand-in for NavHUD's main loop) against a mock 79x38
monitor, modem, fs and clock, with real notify.lua senders.

usage:  python status_hub/tests/hubsim.py                 interactive (type help)
        python status_hub/tests/hubsim.py script.txt      run a command script
        python status_hub/tests/hubsim.py --echo script.txt   ... and echo each command

Example scripts: status_hub/tests/ui/*.txt. Everything runs in a temp copy;
nothing is written to the repo or to Minecraft.
"""
import os, shutil, subprocess, sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import run  # noqa: E402


def main():
    run.ensure_lupa()
    args = sys.argv[1:]
    echo = "--echo" in args
    args = [a for a in args if a != "--echo"]
    d = run.fresh_dir()
    try:
        env = dict(os.environ, LUA_ENGINE="luajit")
        if args:
            env["HUBSIM_SCRIPT"] = os.path.abspath(args[0])
        if echo:
            env["HUBSIM_ECHO"] = "1"
        cmd = [sys.executable, "-I", os.path.join(run.SIM, "run_lua.py"), d, "hubsim.lua"]
        sys.exit(subprocess.call(cmd, cwd=d, env=env))
    finally:
        shutil.rmtree(d, ignore_errors=True)


if __name__ == "__main__":
    main()
