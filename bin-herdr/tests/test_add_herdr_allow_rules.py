#!/usr/bin/env python3
"""
================================================================================
 Title        : Offline tests for add_herdr_allow_rules.sh 1.2.x
 File         : test_add_herdr_allow_rules.py
 Description  : Runs the runner against fake HOMEs under $TMPDIR/herdr/test-homes/
                with synthetic settings only (hermetic: the live
                ~/.claude/settings.json is never read or written). Covers byte
                preservation, add/remove, check-mode side effects, errors,
                symlink/mode/CRLF, idempotence, and the changed-since-read and
                post-write paths through hooks on the embedded Python (after the
                write the file is never restored automatically: the failure line
                carries the backup path and the cp command).
 Author       : Sergio Farfan <sergio.farfan@gmail.com>
 Version      : 1.2.1
 Created      : 2026-11-09
 Updated      : 2026-12-10
 License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
 Runtime      : Python >= 3.9  |  bash
================================================================================
Usage: python3 -I ~/bin/herdr/tests/test_add_herdr_allow_rules.py [path to runner]
"""
import tempfile, difflib, glob, json, os, shlex, shutil, stat, subprocess, sys

HOME = os.path.expanduser("~")
RUNNER = os.path.abspath(sys.argv[1]) if len(sys.argv) > 1 else os.path.join(HOME, "bin/herdr/add_herdr_allow_rules.sh")
BASE = os.path.join(os.path.realpath(tempfile.gettempdir()), "herdr/test-homes")  # realpath: /var is a link to /private/var
RULES = ["Bash(herdr-app --skill)", "Bash(herdr-app --version)", "Bash(herdr-app ls *)",
         "Bash(herdr-app status *)", "Bash(herdr-app commands *)", "Bash(hc --skill)",
         "Bash(hc --help)", "Bash(hc ls *)", "Bash(hc wait *)", "Bash(hc templates *)",
         "Bash(hc machine ls *)"]
SHOT = ["Bash(herdr-app shot ~/tmp/herdr/*)", "Bash(herdr-app shot /Users/<user>/tmp/herdr/*)"]
GETREAD = ["Bash(hc get *)", "Bash(hc read *)"]
RETIRED = SHOT + GETREAD
# the 13 rules v1.0.0 wrote (11 current + get/read), in its order
OLD13 = RULES[:8] + GETREAD + RULES[8:]

SYNTH = {
    "cleanupPeriodDays": 30,
    "env": {"EXAMPLE": "1"},
    "permissions": {
        "allow": ["Bash(oci:*)", "WebSearch", "Read(//Users/x/**)", "Bash(bash /Users/x/run.sh)"],
        "ask": ["Bash(oci * delete *)"],
        "defaultMode": "auto",
    },
    "model": "opus",
    "hooks": {"PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "echo '\"allow\": []'"}]}]},
    "autoMode": {"allow": ["$defaults"], "environment": ["Org: café"]},
}


def canon(d):  # the format v1.0.0 wrote and Claude Code itself writes
    return json.dumps(d, indent=2, ensure_ascii=False) + "\n"


PRE = canon(SYNTH)  # before any herdr rule
V100 = json.loads(PRE)  # the state v1.0.0 left: 13 rules + the 2 shot rules after "commands"
V100["permissions"]["allow"] += OLD13[:5] + SHOT + OLD13[5:]
V100 = canon(V100)
results = []


def fake_home(name, content=None):
    h = os.path.join(BASE, f"h-{name}")
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(os.path.join(h, ".claude"))
    if content is not None:
        with open(os.path.join(h, ".claude/settings.json"), "w", encoding="utf-8", newline="") as fh:
            fh.write(content)
    return h


def sp(h):
    return os.path.join(h, ".claude/settings.json")


def run(h, *args, cwd=None):
    p = subprocess.run(["bash", RUNNER, *args], env=dict(os.environ, HOME=h, TMPDIR=os.path.join(h, "tmp")), capture_output=True, text=True, cwd=cwd)
    return p.returncode, p.stdout, p.stderr


def run_hooked(h, prelude):
    """Run the runner's embedded Python in apply mode with a hook prelude."""
    with open(RUNNER, encoding="utf-8") as fh:
        text = fh.read()
    code = text.split("<<'PY'\n", 1)[1].rsplit("\nPY\n", 1)[0]
    env = dict(os.environ, HOME=h, T_TARGET=sp(h))
    p = subprocess.run([sys.executable, "-I", "-c", prelude + "\n" + code, "apply", sp(h), os.path.join(h, "tmp/herdr")],
                       env=env, capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr


def read(p):
    with open(p, encoding="utf-8", newline="") as fh:
        return fh.read()


def changed_lines(a, b):
    d = list(difflib.unified_diff(a.splitlines(True), b.splitlines(True), n=0))
    return ([x[1:] for x in d if x.startswith("+") and not x.startswith("+++")],
            [x[1:] for x in d if x.startswith("-") and not x.startswith("---")])


def allow_of(text):
    return json.loads(text)["permissions"]["allow"]


def leftovers(h):
    return [f for f in os.listdir(os.path.join(h, ".claude")) if f.startswith(".settings.json.")]


def one_fail_line(err):
    return err.strip().startswith("RESULT: FAIL") and len(err.strip().splitlines()) == 1 and "Traceback" not in err


def backup_and_cp(h, err):
    """(backup path, cp command) taken from the failure line, or ('', '') if absent."""
    if "backup at " not in err or "to restore: " not in err:
        return "", ""
    bk = err.split("backup at ", 1)[1].split(";", 1)[0].strip()
    return bk, err.split("to restore: ", 1)[1].strip()


def check(name, ok, detail=""):
    ok = bool(ok)
    results.append((name, ok))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {str(detail)[:160]}" if detail and not ok else ""))


# a. the state v1.0.0 left: removes exactly the 4 retired rule lines (2 shot + hc get + hc read)
h = fake_home("a", V100)
rc, out, err = run(h, "--yes")
new = read(sp(h))
plus, minus = changed_lines(V100, new)
check("a: --yes exits 0", rc == 0, err)
check("a: exactly the 4 retired rule lines removed, nothing else changed",
      plus == [] and sorted(m.strip().rstrip(",") for m in minus) == sorted(json.dumps(s) for s in RETIRED), (plus, minus))
check("a: all 11 rules present, no retired rule",
      all(r in allow_of(new) for r in RULES) and not any(s in allow_of(new) for s in RETIRED))
check("a: summary reports 4 retired removed", "retired to remove: 4" in out and "0 added, 4 removed" in out, out)
check("a: backup written", any(f.startswith("claude-settings.json.bak-") for f in os.listdir(os.path.join(h, "tmp/herdr"))))
rc2, out2, _ = run(h, "--yes")
check("a: second --yes is a no-op", rc2 == 0 and "nothing to do" in out2 and read(sp(h)) == new, out2)

# b. before any herdr rule: adds 11 lines; only the old last line gains a comma
h = fake_home("b", PRE)
rc, out, err = run(h)
check("b: check mode with pending changes exits 0 and writes nothing", rc == 0 and read(sp(h)) == PRE and "+ Bash(hc ls *)" in out, err)
check("b: check mode creates no backup folder", not os.path.exists(os.path.join(h, "tmp")))
rc, out, err = run(h, "--yes")
new = read(sp(h))
plus, minus = changed_lines(PRE, new)
check("b: --yes exits 0", rc == 0, err)
check("b: 11 lines added + old last line re-emitted with a comma, nothing else",
      len(minus) == 1 and len(plus) == 12 and plus[0] == minus[0].rstrip("\n") + ",\n", (minus, plus[:2]))
check("b: added lines use the existing indent", all(p.startswith(" " * 6 + '"Bash(') for p in plus[1:]), plus[1:2])
check("b: decoy autoMode.allow untouched", json.loads(new)["autoMode"]["allow"] == ["$defaults"])

# c. non-canonical file: only the allow array changes
odd = '{\n    "a": [1, 2,   3],\n    "esc": "caf\\u00e9 \\/ x",\n    "n": 1.0e3,\n    "permissions": {"allow": ["Bash(ls *)"], "deny": []}\n}'
h = fake_home("c", odd)
rc, out, err = run(h, "--yes")
new = read(sp(h))
head = odd.split('"permissions"')[0]
check("c: --yes exits 0", rc == 0, err)
check("c: every byte outside the allow array unchanged",
      new.startswith(head + '"permissions": {"allow": ["Bash(ls *)", ') and new.endswith('], "deny": []}\n}'), new[-80:])
check("c: inline array extended inline", '"Bash(ls *)", "Bash(herdr-app --skill)", ' in new)

# d-g. errors: one line, rc 1, file untouched, nothing created
h = fake_home("d")
rc, out, err = run(h, "--yes")
check("d: missing file -> rc 1, one line, no traceback",
      rc == 1 and err.strip().startswith("RESULT: FAIL") and "Traceback" not in err and len(err.strip().splitlines()) == 1, err)
check("d: no backup folder created", not os.path.exists(os.path.join(h, "tmp")))
for name, content, needle in [("e", '{"permissions": []}\n', "FAIL"), ("f", '{"permissions": {"allow": [}\n', "FAIL"),
                              ("g", '{\n  "permissions": {\n    "deny": []\n  }\n}\n', "refusing")]:
    h = fake_home(name, content)
    rc, out, err = run(h, "--yes")
    check(f"{name}: bad shape -> rc 1, '{needle}', no traceback, file untouched",
          rc == 1 and needle in err and "Traceback" not in err and read(sp(h)) == content, err)

# h. empty allow array -> one rule per line at key indent + 2
h = fake_home("h", '{\n  "permissions": {\n    "allow": [],\n    "deny": []\n  }\n}\n')
rc, out, err = run(h, "--yes")
new = read(sp(h))
check("h: empty allow -> 11 rules, formatted",
      rc == 0 and allow_of(new) == RULES and '    "allow": [\n      "Bash(herdr-app --skill)",\n' in new and '\n    ],\n    "deny"' in new, err or new)

# i. retired rules at the start, at the end, and as the whole array
lead = '{\n  "permissions": {\n    "allow": [\n      ' + ",\n      ".join(json.dumps(x) for x in RETIRED + ["Bash(ls *)"]) + '\n    ]\n  }\n}\n'
tail = '{\n  "permissions": {\n    "allow": [\n      ' + ",\n      ".join(json.dumps(x) for x in ["Bash(ls *)"] + RETIRED) + '\n    ]\n  }\n}\n'
only = '{\n  "permissions": {\n    "allow": [\n      ' + ",\n      ".join(json.dumps(x) for x in RETIRED) + '\n    ]\n  }\n}\n'
for name, content, first in [("i1", lead, "Bash(ls *)"), ("i2", tail, "Bash(ls *)"), ("i3", only, RULES[0])]:
    h = fake_home(name, content)
    rc, out, err = run(h, "--yes")
    al = allow_of(read(sp(h))) if rc == 0 else []
    check(f"{name}: retired removed ({name[-1]}: lead/tail/all), rules appended",
          rc == 0 and al[:1] == [first] and all(r in al for r in RULES) and not any(s in al for s in RETIRED), err or read(sp(h)))

# j. arguments
for args in (["--bogus"], ["-y"], ["--yes", "x"]):
    rc, out, err = run(fake_home("j", "{}"), *args)
    check(f"j: {' '.join(args)} -> rc 2", rc == 2, err)

# k. symlinked settings.json and file mode are kept
h = fake_home("k")
real_dir = os.path.join(h, "real")
os.makedirs(real_dir)
with open(os.path.join(real_dir, "settings.json"), "w") as fh:
    fh.write(PRE)
os.chmod(os.path.join(real_dir, "settings.json"), 0o640)
os.symlink(os.path.join(real_dir, "settings.json"), sp(h))
rc, out, err = run(h, "--yes")
check("k: symlink stays a symlink, target updated, mode 0640 kept, no temp left",
      rc == 0 and os.path.islink(sp(h)) and all(r in allow_of(read(sp(h))) for r in RULES)
      and stat.S_IMODE(os.stat(os.path.join(real_dir, "settings.json")).st_mode) == 0o640 and not os.listdir(real_dir)[1:], err)

# l. CRLF file: added lines use CRLF too
crlf = PRE.replace("\n", "\r\n")
h = fake_home("l", crlf)
rc, out, err = run(h, "--yes")
new = read(sp(h))
check("l: CRLF kept everywhere", rc == 0 and "\n" not in new.replace("\r\n", "") and all(r in allow_of(new) for r in RULES), err)

# m. another writer between read and replace: guard trips, their content kept
hook_guard = """import os, tempfile
_mk = tempfile.mkstemp
def _hook(*a, **k):
    with open(os.environ["T_TARGET"], "a") as fh:
        fh.write(" ")
    return _mk(*a, **k)
tempfile.mkstemp = _hook"""
h = fake_home("m", PRE)
rc, out, err = run_hooked(h, hook_guard)
check("m: changed-since-read -> rc 1, 'changed while this ran', other writer kept, no temp left",
      rc == 1 and "changed while this ran" in err and read(sp(h)) == PRE + " " and not leftovers(h), err)

# n. another writer right after the replace: not restored, their content kept
hook_after = """import os
_rep = os.replace
_n = [0]
def _hook(a, b):
    _rep(a, b)
    _n[0] += 1
    if _n[0] == 1:
        with open(os.environ["T_TARGET"], "a") as fh:
            fh.write(" ")
os.replace = _hook"""
h = fake_home("n", PRE)
rc, out, err = run_hooked(h, hook_after)
after = read(sp(h))
err_n = err
bk, cp_cmd = backup_and_cp(h, err)
check("n: valid change after write -> rc 1, one FAIL line, other writer kept, backup path + cp command given",
      rc == 1 and one_fail_line(err) and "settings.json was NOT restored" in err and after.endswith("\n ")
      and all(r in allow_of(after) for r in RULES) and bk and read(bk) == PRE and cp_cmd, err)

# o. file empty right after the replace: left as it is (no automatic restore); the FAIL line
#    carries the backup path and the exact cp command, and that command restores the original
hook_empty = hook_after.replace('fh.write(" ")', 'pass').replace('"a") as fh', '"w") as fh')
h = fake_home("o", PRE)
rc, out, err = run_hooked(h, hook_empty)
err_o = err
bk, cp_cmd = backup_and_cp(h, err)
check("o: empty after write -> rc 1, one FAIL line, file left empty (not restored), no temp left",
      rc == 1 and one_fail_line(err) and "settings.json was NOT restored" in err and read(sp(h)) == "" and not leftovers(h), err)
check("o: message names the backup (original content) and the exact cp command",
      bool(bk) and read(bk) == PRE and cp_cmd == f"cp -p {shlex.quote(bk)} {shlex.quote(os.path.realpath(sp(h)))}", (bk, cp_cmd))
if cp_cmd:
    subprocess.run(cp_cmd, shell=True, check=False)
check("o: running that cp command restores the original", read(sp(h)) == PRE)

# p. file gone right after the replace (re-read fails): still one FAIL line with backup + cp command
hook_gone = """import os
_rep = os.replace
_n = [0]
def _hook(a, b):
    _rep(a, b)
    _n[0] += 1
    if _n[0] == 1:
        os.unlink(os.environ["T_TARGET"])
os.replace = _hook"""
h = fake_home("p", PRE)
rc, out, err = run_hooked(h, hook_gone)
bk, cp_cmd = backup_and_cp(h, err)
check("p: file gone after write -> rc 1, one FAIL line, backup path + cp command, nothing recreated",
      rc == 1 and one_fail_line(err) and bool(bk) and read(bk) == PRE and bool(cp_cmd)
      and not os.path.exists(sp(h)) and not leftovers(h), err)

# q. both post-write failures (n: other writer, o: empty, p: gone) use one wording up to the paths
WORDING = "settings.json was NOT restored (it is as the other writer or this run left it); backup at "
check("q: n, o and p use the same message wording",
      all(e.strip().startswith("RESULT: FAIL: " + WORDING) for e in (err_n, err_o, err)), (err_n, err_o, err))

# r. a json.py in the current directory must not shadow the stdlib (python3 -I)
h = fake_home("r", PRE)
cwd = os.path.join(h, "cwd")
os.makedirs(cwd)
with open(os.path.join(cwd, "json.py"), "w") as fh:
    fh.write("raise SystemExit('shadowed json.py was imported')\n")
rc, out, err = run(h, "--yes", cwd=cwd)
check("r: cwd json.py does not shadow the stdlib; --yes works", rc == 0 and "shadowed" not in err + out
      and all(r in allow_of(read(sp(h))) for r in RULES), err)

print(f"\n{sum(ok for _, ok in results)}/{len(results)} passed")
for d in os.listdir(BASE):
    if d.startswith("h-"):
        shutil.rmtree(os.path.join(BASE, d), ignore_errors=True)
sys.exit(0 if all(ok for _, ok in results) else 1)
