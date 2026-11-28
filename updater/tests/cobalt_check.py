"""Checks that every Lua file in manifest.lua compiles under CC:Tweaked's own
compiler (Cobalt), which is stricter than the PUC Lua / LuaJIT the other tests
use.

Run through updater/tests/run.py (name: cobalt) or on its own:
    python updater/tests/cobalt_check.py

Two checks:
1. locals (always, no Java needed): Cobalt refuses a function once the active
   local variables of that function AND all functions around it reach 200
   ("function at line N has more than 200 local variables"; PUC Lua counts
   each function on its own). This counts, conservatively, the locals in scope
   at every point (all enclosing blocks and functions, parameters, for-loop
   variables and their 3 hidden slots) and fails above LIMIT (190), warning
   above NEAR (150). Checked against cobalt-0.9.9: 200 combined compile, 201
   fail, and this count agrees.
2. cobalt (only when a JDK and a Cobalt jar are found locally; never
   downloaded): compiles each file with org.squiddev.cobalt.compiler.LuaC.
   The jar is COBALT_JAR (a cobalt-*.jar, or a cc-tweaked-*.jar that contains
   one in META-INF/jarjar), or found in the PrismLauncher / .minecraft mod
   folders. The JDK is JAVA_HOME, javac on PATH, or C:\\Program Files\\Java\\jdk*.
   Without them the check says SKIP and why.
"""
import glob, os, re, shutil, subprocess, sys, tempfile, zipfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
COBALT_MAX = 200     # Cobalt refuses more than this (checked against cobalt-0.9.9)
LIMIT = 190          # fail above this: the count here is conservative but keep a margin
NEAR = 150           # above this the file passes with a warning: group locals before adding more

KEYWORDS = {"and", "break", "do", "else", "elseif", "end", "false", "for", "function", "goto", "if", "in",
            "local", "nil", "not", "or", "repeat", "return", "then", "true", "until", "while"}

TOKEN = re.compile(r"""
    (?P<ws>\s+)
  | (?P<lcomment>--\[(?P<leq>=*)\[)
  | (?P<comment>--[^\n]*)
  | (?P<lstr>\[(?P<seq>=*)\[)
  | (?P<str>"(?:\\.|[^"\\\n])*"|'(?:\\.|[^'\\\n])*')
  | (?P<num>0[xX][0-9a-fA-F]+|\d+\.?\d*(?:[eE][+-]?\d+)?|\.\d+(?:[eE][+-]?\d+)?)
  | (?P<name>[A-Za-z_][A-Za-z0-9_]*)
  | (?P<op>\.\.\.|\.\.|==|~=|<=|>=|::|[-+*/%^#<>=(){}\[\];:,.])
""", re.X)


def tokens(src):
    i, line = 0, 1
    while i < len(src):
        m = TOKEN.match(src, i)
        if not m:
            raise SyntaxError("cannot read character %r at line %d" % (src[i], line))
        kind = m.lastgroup
        text = m.group(0)
        if kind in ("lcomment", "lstr"):
            eq = m.group("leq") if kind == "lcomment" else m.group("seq")
            close = "]" + eq + "]"
            j = src.find(close, m.end())
            if j < 0:
                raise SyntaxError("unfinished long string or comment at line %d" % line)
            text = src[i:j + len(close)]
            if kind == "lstr":
                yield ("str", text, line)
        elif kind not in ("ws", "comment"):
            if kind == "name" and text in KEYWORDS:
                kind = "kw"
            yield (kind, text, line)
        line += text.count("\n")
        i += len(text)


def peak_locals(src):
    """(peak, line): the most locals in scope at once, counting every enclosing
    function (as Cobalt does)."""
    toks = list(tokens(src))
    stack = [{"kind": "chunk", "n": 0}]   # open blocks, each with its own local count
    peak, peak_line = 0, 0

    def add(n, line):
        nonlocal peak, peak_line
        stack[-1]["n"] += n
        total = sum(b["n"] for b in stack)
        if total > peak:
            peak, peak_line = total, line

    i = 0
    pending_for = None   # names of a for loop waiting for its "do"
    while i < len(toks):
        kind, text, line = toks[i]
        if kind == "kw" and text == "local":
            if i + 1 < len(toks) and toks[i + 1][1] == "function":
                add(1, line)            # the name is in scope inside the function
                i += 1
                continue
            names, j = 0, i + 1
            while j < len(toks) and toks[j][0] == "name":
                names += 1
                j += 1
                if j < len(toks) and toks[j][1] == "<":   # Lua 5.4 attribs (not used in CC)
                    j += 3
                if j < len(toks) and toks[j][1] == ",":
                    j += 1
                else:
                    break
            add(names, line)
            i = j
            continue
        if kind == "kw" and text == "function":
            # parameters
            j = i + 1
            while j < len(toks) and toks[j][1] != "(":
                j += 1
            params = 0
            j += 1
            while j < len(toks) and toks[j][1] != ")":
                if toks[j][0] == "name" or toks[j][1] == "...":
                    params += 1
                j += 1
            stack.append({"kind": "function", "n": 0})
            add(params, line)
            i = j + 1
            continue
        if kind == "kw" and text == "for":
            names, j = [], i + 1
            while j < len(toks) and toks[j][1] not in ("=", "in"):
                if toks[j][0] == "name":
                    names.append(toks[j][1])
                j += 1
            pending_for = len(names) + 3   # loop variables + 3 hidden control slots
            i += 1
            continue
        if kind == "kw" and text in ("do", "then", "repeat"):
            stack.append({"kind": text, "n": 0})
            if text == "do" and pending_for is not None:
                add(pending_for, line)
                pending_for = None
            i += 1
            continue
        if kind == "kw" and text in ("else", "elseif"):
            stack.pop()
            if text == "else":
                stack.append({"kind": "else", "n": 0})
            i += 1
            continue
        if kind == "kw" and text in ("end", "until"):
            stack.pop()
            i += 1
            continue
        i += 1
    return peak, peak_line


# Cobalt ---------------------------------------------------------------------------
JAVA_SRC = r"""
import org.squiddev.cobalt.LuaState;
import org.squiddev.cobalt.compiler.LuaC;
import java.io.FileInputStream;
public class CobaltCompile {
    public static void main(String[] args) throws Exception {
        for (String p : args) {
            String name = new java.io.File(p).getName();
            try (FileInputStream in = new FileInputStream(p)) {
                LuaC.compile(new LuaState(), in, "=" + name);
                System.out.println("ok\t" + p);
            } catch (Exception e) {
                System.out.println("err\t" + p + "\t" + e.getMessage());
            }
        }
    }
}
"""


def find_jdk():
    cands = []
    if os.environ.get("JAVA_HOME"):
        cands.append(os.environ["JAVA_HOME"])
    javac = shutil.which("javac")
    if javac:
        cands.append(os.path.dirname(os.path.dirname(os.path.realpath(javac))))
    cands += sorted(glob.glob(r"C:\Program Files\Java\jdk*"), reverse=True)
    cands += sorted(glob.glob(r"C:\Program Files\Eclipse Adoptium\jdk*"), reverse=True)
    for c in cands:
        exe = ".exe" if os.name == "nt" else ""
        jc, jv = os.path.join(c, "bin", "javac" + exe), os.path.join(c, "bin", "java" + exe)
        if os.path.exists(jc) and os.path.exists(jv):
            return jc, jv
    return None


def find_jar(tmp):
    cands = []
    if os.environ.get("COBALT_JAR"):
        cands.append(os.environ["COBALT_JAR"])
    appdata = os.environ.get("APPDATA", "")
    home = os.path.expanduser("~")
    for pat in (os.path.join(appdata, "PrismLauncher", "instances", "*", "minecraft", "mods", "cc-tweaked-*.jar"),
                os.path.join(appdata, "PrismLauncher", "instances", "*", ".minecraft", "mods", "cc-tweaked-*.jar"),
                os.path.join(appdata, ".minecraft", "mods", "cc-tweaked-*.jar"),
                os.path.join(home, "curseforge", "minecraft", "Instances", "*", "mods", "cc-tweaked-*.jar")):
        cands += sorted(glob.glob(pat), reverse=True)
    for c in cands:
        if not os.path.isfile(c):
            continue
        if re.search(r"cobalt[^/\\]*\.jar$", os.path.basename(c)):
            return c, c
        try:
            with zipfile.ZipFile(c) as z:
                inner = [n for n in z.namelist() if re.search(r"META-INF/jarjar/cobalt[^/]*\.jar$", n)]
                if inner:
                    out = os.path.join(tmp, os.path.basename(inner[0]))
                    with open(out, "wb") as f:
                        f.write(z.read(inner[0]))
                    return out, c
        except zipfile.BadZipFile:
            pass
    return None


def lua_files():
    with open(os.path.join(ROOT, "manifest.lua"), encoding="utf-8") as f:
        m = f.read()
    paths = sorted(set(re.findall(r'path\s*=\s*"([^"]+)"', m)))
    return [p for p in paths if os.path.isfile(os.path.join(ROOT, p))]


def main():
    passed = failed = 0

    def check(name, ok, detail=""):
        nonlocal passed, failed
        if ok:
            passed += 1
            print("PASS " + name)
        else:
            failed += 1
            print("FAIL " + name + ("  (" + detail + ")" if detail else ""))

    files = lua_files()
    check("manifest lists Lua files", len(files) > 0)
    for p in files:
        with open(os.path.join(ROOT, p), encoding="utf-8") as f:
            src = f.read()
        try:
            peak, line = peak_locals(src)
            check("locals: %s peak %d (line %d), limit %d (Cobalt %d)" % (p, peak, line, LIMIT, COBALT_MAX),
                  peak <= LIMIT, "too many locals in scope at once: group them into tables")
            if NEAR < peak <= LIMIT:
                print("WARN %s: %d locals in scope at once, near Cobalt's 200: group some into tables" % (p, peak))
        except SyntaxError as e:
            check("locals: " + p, False, str(e))

    jdk = find_jdk()
    tmp = tempfile.mkdtemp(prefix="cobalt_check_")
    try:
        jar = find_jar(tmp)
        if not jdk or not jar:
            why = []
            if not jdk:
                why.append("no JDK (set JAVA_HOME)")
            if not jar:
                why.append("no Cobalt / CC:Tweaked jar (set COBALT_JAR)")
            print("SKIP cobalt compile: " + ", ".join(why) + "; only the locals check ran")
        else:
            javac, java = jdk
            print("cobalt jar: " + jar[1])
            with open(os.path.join(tmp, "CobaltCompile.java"), "w") as f:
                f.write(JAVA_SRC)
            sep = ";" if os.name == "nt" else ":"
            r = subprocess.run([javac, "-cp", jar[0], "-d", tmp, os.path.join(tmp, "CobaltCompile.java")],
                               capture_output=True, text=True)
            if r.returncode != 0:
                check("cobalt: compile the checker", False, r.stderr.strip()[:300])
            else:
                r = subprocess.run([java, "-cp", tmp + sep + jar[0], "CobaltCompile"]
                                   + [os.path.join(ROOT, p) for p in files], capture_output=True, text=True)
                seen = {}
                for l in r.stdout.splitlines():
                    parts = l.split("\t")
                    if len(parts) >= 2:
                        seen[os.path.normcase(os.path.abspath(parts[1]))] = parts
                for p in files:
                    got = seen.get(os.path.normcase(os.path.abspath(os.path.join(ROOT, p))))
                    check("cobalt compiles " + p, got is not None and got[0] == "ok",
                          (got[2] if got and len(got) > 2 else r.stderr.strip()[:300]))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    print("%d passed, %d failed" % (passed, failed))
    if failed == 0:
        print("ALL TESTS PASSED")
    sys.exit(1 if failed else 0)


if __name__ == "__main__":
    main()
