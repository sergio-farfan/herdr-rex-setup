#!/usr/bin/env python3
"""
================================================================================
 Title        : Offline tests for herdr_alert_guard.sh 1.0.x
 File         : test_herdr_alert_guard.py
 Description  : Runs the runner against fake HOMEs under $TMPDIR/herdr/test-homes/g-*
                with synthetic settings only (hermetic: the live
                ~/.claude/settings.json is never read or written). Covers the
                guarded hooks (every cc-status command of any event plus the one
                Notification osascript) and the untouched ones, byte preservation,
                check-mode side effects, refusals, formats (CRLF, tabs, compact,
                symlink, mode), idempotence, the changed-since-read and
                post-write paths (hooks on the embedded Python), and the guard
                logic itself with a dummy command under sh, bash and zsh, with
                and without HC_TERMINAL_ID. osascript, afplay and cc-status are
                never run: the real command text is replaced by a dummy before
                anything is executed.
 Author       : Sergio Farfan <sergio.farfan@gmail.com>
 Version      : 1.1.1
 Created      : 2026-11-09
 Updated      : 2026-12-10
 License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
 Runtime      : Python >= 3.9  |  bash
================================================================================
Usage: python3 -I ~/bin/herdr/tests/test_herdr_alert_guard.py [path to runner]
"""
import tempfile, difflib, glob, json, os, shutil, stat, subprocess, sys, time

HOME = os.path.expanduser("~")
RUNNER = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HOME, "bin/herdr/herdr_alert_guard.sh")
BASE = os.path.join(os.path.realpath(tempfile.gettempdir()), "herdr/test-homes")  # realpath: /var is a link to /private/var

OSA = ("osascript -e 'display notification \"Claude Code needs your attention\" "
       "with title \"Claude Code\"' & afplay ~/Library/Sounds/oldQuack.aiff")
CCS = "/Users/<user>/.config/iterm2/cc-status"
TRACK = "/Users/<user>/.claude/hooks/subagent-track.sh"
HEAD = '[ -n "$HC_TERMINAL_ID" ] || { '
TAIL = "; }"


def g(cmd):
    return HEAD + cmd + TAIL


def h1(cmd, **extra):
    return {"matcher": "", "hooks": [dict({"type": "command", "command": cmd}, **extra)]}


def build(osa=OSA, ccs=CCS):
    """Synthetic settings shaped like the real one: cc-status on 10 events plus the Notification osascript."""
    return {
        "cleanupPeriodDays": 30,
        "env": {"EXAMPLE": "café ✓"},
        "permissions": {"allow": ["Bash(oci:*)", "WebSearch"], "defaultMode": "auto"},
        "hooks": {
            "Notification": [h1(osa), {"hooks": [{"type": "command", "command": ccs}]}],
            "PermissionRequest": [{"hooks": [{"type": "command", "command": ccs}]}],
            "PostToolUse": [{"matcher": "WebFetch", "hooks": [{"type": "command", "command": "/x/webfetch.sh", "timeout": 10}]},
                            {"hooks": [{"type": "command", "command": ccs}]}],
            "PreToolUse": [{"matcher": "Bash", "hooks": [{"type": "command", "command": "jq -r '.a' | grep -Eq 'x' && exit 2 || exit 0"}]},
                           {"hooks": [{"type": "command", "command": ccs}]}],
            "SessionEnd": [{"hooks": [{"type": "command", "command": TRACK, "timeout": 5}, {"type": "command", "command": ccs}]}],
            "SessionStart": [{"hooks": [{"type": "command", "command": TRACK, "timeout": 5}, {"type": "command", "command": ccs}]}],
            "Stop": [{"hooks": [{"type": "command", "command": ccs}]}],
            "StopFailure": [{"hooks": [{"type": "command", "command": ccs}]}],
            "SubagentStart": [{"hooks": [{"type": "command", "command": TRACK, "timeout": 5}]}],
            "SubagentStop": [{"hooks": [{"type": "command", "command": TRACK, "timeout": 5}, {"type": "command", "command": ccs}]}],
            "UserPromptSubmit": [{"hooks": [{"type": "command", "command": ccs}]}],
        },
        "model": "opus",
        "notes": ["the string " + json.dumps(CCS) + " in prose stays untouched", OSA],
    }


def canon(d):
    return json.dumps(d, indent=2, ensure_ascii=False) + "\n"


def expected_after(d):
    """The original with every cc-status and osascript command (any event) guarded."""
    d = json.loads(json.dumps(d))
    for groups in d["hooks"].values():
        for group in (groups if isinstance(groups, list) else []):
            for hk in group["hooks"]:
                if hk["command"] in (OSA, CCS):
                    hk["command"] = g(hk["command"])
    return d


SYN = build()
PRE = canon(SYN)
POST = canon(expected_after(SYN))
results = []


def fake_home(name, content=None):
    h = os.path.join(BASE, f"g-{name}")
    shutil.rmtree(h, ignore_errors=True)
    os.makedirs(os.path.join(h, ".claude"))
    if content is not None:
        with open(os.path.join(h, ".claude/settings.json"), "w", encoding="utf-8", newline="") as fh:
            fh.write(content)
    return h


def sp(h):
    return os.path.join(h, ".claude/settings.json")


def run(h, *args):
    p = subprocess.run(["bash", RUNNER, *args], env=dict(os.environ, HOME=h, TMPDIR=os.path.join(h, "tmp")), capture_output=True, text=True)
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


def write(p, s):
    with open(p, "w", encoding="utf-8", newline="") as fh:
        fh.write(s)


def changed_lines(a, b):
    d = list(difflib.unified_diff(a.splitlines(True), b.splitlines(True), n=0))
    return ([x[1:] for x in d if x.startswith("+") and not x.startswith("+++")],
            [x[1:] for x in d if x.startswith("-") and not x.startswith("---")])


def leftovers(h):
    return [f for f in os.listdir(os.path.join(h, ".claude")) if f.startswith(".settings.json.")]


def backups(h):
    return sorted(glob.glob(os.path.join(h, "tmp/herdr/claude-settings.json.bak-*")))


def check(name, ok, detail=""):
    results.append((name, ok))
    print(f"{'PASS' if ok else 'FAIL'}  {name}" + (f"  -- {str(detail)[:200]}" if detail and not ok else ""))


def one_line(s):
    return len(s.strip().splitlines()) == 1


# a. check mode: report, write nothing, create nothing
h = fake_home("a", PRE)
before = os.stat(sp(h))
rc, out, err = run(h)
check("a: check exits 0", rc == 0, err)
check("a: check reports 11 hooks (osascript 1, cc-status 10)", "alert hooks to guard: 11 (osascript 1, cc-status 10)" in out, out)
EVENTS = ["Notification", "PermissionRequest", "PostToolUse", "PreToolUse", "SessionEnd", "SessionStart", "Stop", "StopFailure", "SubagentStop", "UserPromptSubmit"]
check("a: check lists the osascript and the ten cc-status events, one line each",
      all(f"~ {e}: cc-status:" in out for e in EVENTS) and "~ Notification: osascript:" in out and out.count("~ ") == 11, out)
check("a: check does not list subagent-track.sh or SubagentStart", "subagent-track" not in out and "SubagentStart" not in out, out)
check("a: check ends with 'check only, nothing written'", out.strip().splitlines()[-1] == "RESULT: check only, nothing written", out)
check("a: check leaves the file byte-identical", read(sp(h)) == PRE)
check("a: check creates nothing (no backup dir, no temp file, same mtime)",
      not os.path.exists(os.path.join(h, "tmp")) and leftovers(h) == [] and os.stat(sp(h)).st_mtime_ns == before.st_mtime_ns)
check("a: check prints nothing on stderr", err == "", err)

# b. apply: exactly the five command lines change
h = fake_home("b", PRE)
os.chmod(sp(h), 0o640)
rc, out, err = run(h, "--yes")
new = read(sp(h))
plus, minus = changed_lines(PRE, new)
check("b: --yes exits 0", rc == 0, err)
check("b: RESULT: OK line", out.strip().splitlines()[-1] == "RESULT: OK, 11 alert hooks guarded (osascript 1, cc-status 10)", out)
check("b: json.loads equals the original with only the 11 commands guarded", json.loads(new) == expected_after(SYN))
check("b: exactly 11 lines removed and 11 added, nothing else", len(plus) == 11 and len(minus) == 11, (plus, minus))
check("b: the file equals the canonical expected text byte for byte", new == POST)
data = json.loads(new)
check("b: every cc-status command of every event is guarded, none left original",
      all(hk["command"] != CCS for e in data["hooks"] for grp in data["hooks"][e] for hk in grp["hooks"]) and
      sum(hk["command"] == g(CCS) for e in data["hooks"] for grp in data["hooks"][e] for hk in grp["hooks"]) == 10)
check("b: subagent-track.sh hooks (SessionStart/End, SubagentStart/Stop) unchanged, other commands unchanged",
      all(hk["command"] == TRACK for e in ["SessionStart", "SessionEnd", "SubagentStart", "SubagentStop"]
          for grp in data["hooks"][e] for hk in grp["hooks"] if "track" in hk["command"]) and
      sum(hk["command"] == TRACK for e in data["hooks"] for grp in data["hooks"][e] for hk in grp["hooks"]) == 4 and
      data["hooks"]["PostToolUse"][0] == SYN["hooks"]["PostToolUse"][0] and
      data["hooks"]["PreToolUse"][0] == SYN["hooks"]["PreToolUse"][0])
check("b: the prose string in 'notes' is untouched", data["notes"] == SYN["notes"])
check("b: one backup, equal to the original, in <HOME>/tmp/herdr", len(backups(h)) == 1 and read(backups(h)[0]) == PRE, backups(h))
check("b: backup path printed", f"backup: {backups(h)[0]}" in out if backups(h) else False, out)
check("b: no temp file left", leftovers(h) == [], leftovers(h))
check("b: file mode kept (0640)", stat.S_IMODE(os.stat(sp(h)).st_mode) == 0o640, oct(os.stat(sp(h)).st_mode))
check("b: nothing on stderr", err == "", err)

# c. idempotence: second --yes and a check both say nothing to do, no new backup
rc, out, err = run(h, "--yes")
check("c: second --yes exits 0, nothing to do", rc == 0 and out.strip().splitlines()[-1] == "RESULT: nothing to do, nothing written", (rc, out, err))
check("c: file unchanged, still one backup", read(sp(h)) == new and len(backups(h)) == 1)
rc, out, err = run(h)
check("c: check on guarded file: nothing to do", rc == 0 and "already guarded: 11 (osascript 1, cc-status 10)" in out and "nothing to do" in out, out)

# d. usage: any other argument exits 2 and touches nothing
h = fake_home("d", PRE)
for args in (["--check"], ["-y"], ["yes"], ["--yes", "--yes"], ["--yes", "x"], ["--help"], [""]):
    rc, out, err = run(h, *args)
    ok = (rc == 2) if args != [""] else (rc == 0)  # an empty first argument is the same as none: a check
    check(f"d: args {args} -> {'2' if args != [''] else '0 (check)'}", ok and read(sp(h)) == PRE and not os.path.exists(os.path.join(h, "tmp")), (rc, err))
rc, out, err = run(h, "--bogus")
check("d: unknown argument names itself on stderr", rc == 2 and "--bogus" in err and out == "", err)

# e. refusals: file untouched, no backup, one RESULT: FAIL line, exit 1
def refuse(name, content, needle=None):
    h = fake_home("e-" + name, content)
    for args in ((), ("--yes",)):
        rc, out, err = run(h, *args)
        ok = rc == 1 and err.startswith("RESULT: FAIL: ") and one_line(err) and (needle is None or needle in err)
        check(f"e: {name} {'--yes' if args else 'check'}: exit 1, one-line RESULT: FAIL", ok, (rc, err))
    check(f"e: {name}: file untouched, no backup, no temp", read(sp(h)) == content and backups(h) == [] and leftovers(h) == [])


def mutate(fn):
    d = json.loads(json.dumps(SYN))
    fn(d)
    return canon(d)


refuse("missing-osascript", mutate(lambda d: d["hooks"]["Notification"].pop(0)), "exactly one osascript")
refuse("duplicate-osascript", mutate(lambda d: d["hooks"]["Notification"].append(h1(OSA))), "exactly one osascript")
refuse("osascript-in-wrong-event", mutate(lambda d: d["hooks"]["Stop"].append(h1(d["hooks"]["Notification"].pop(0)["hooks"][0]["command"]))), "exactly one osascript")
refuse("changed-osascript-text", mutate(lambda d: d["hooks"]["Notification"][0]["hooks"][0].update(command=OSA + " # edited")), "exactly one osascript")
refuse("no-cc-status-at-all", mutate(lambda d: [hk_list.remove(hk) for e in d["hooks"].values() for grp in e
                                                  for hk_list in [grp["hooks"]] for hk in list(hk_list) if hk["command"] == CCS]), "at least one cc-status")
refuse("mixed-one-cc-status-guarded", mutate(lambda d: d["hooks"]["Stop"][0]["hooks"][0].update(command=g(CCS))), "mixed state")
refuse("mixed-one-cc-status-guarded-in-last-event", mutate(lambda d: d["hooks"]["UserPromptSubmit"][0]["hooks"][0].update(command=g(CCS))), "mixed state")
refuse("mixed-only-osascript-guarded", mutate(lambda d: d["hooks"]["Notification"][0]["hooks"][0].update(command=g(OSA))), "mixed state")
refuse("mixed-all-guarded-but-osascript", canon(expected_after(SYN)).replace(json.dumps(g(OSA)), json.dumps(OSA), 1), "mixed state")
refuse("mixed-all-guarded-but-one-cc-status", canon(expected_after(SYN)).replace(json.dumps(g(CCS)), json.dumps(CCS), 1), "mixed state")
refuse("no-hooks-key", mutate(lambda d: d.pop("hooks")), "no hooks")
refuse("hooks-not-object", mutate(lambda d: d.update(hooks=[1])), "hooks is not an object")
refuse("invalid-json", PRE[:-30])
refuse("trailing-content", PRE + "{}\n", None)
refuse("empty-file", "")
refuse("top-level-array", "[]\n")
h = fake_home("e-nofile")
rc, out, err = run(h, "--yes")
check("e: missing settings.json: exit 1, one-line RESULT: FAIL", rc == 1 and err.startswith("RESULT: FAIL: ") and one_line(err), (rc, err))

# e2. count-agnostic: any number of cc-status commands, in any events, is guarded as a whole
def positive(name, fn, n_cc):
    d = json.loads(json.dumps(SYN))
    fn(d)
    content = canon(d)
    h = fake_home("e2-" + name, content)
    rc, out, err = run(h, "--yes")
    check(f"e2: {name}: exit 0, 'osascript 1, cc-status {n_cc}'", rc == 0 and f"cc-status {n_cc})" in out.strip().splitlines()[-1], (rc, out, err))
    check(f"e2: {name}: result equals the original with every target command guarded",
          json.loads(read(sp(h))) == expected_after(d) and len(backups(h)) == 1)
    rc, out, err = run(h, "--yes")
    check(f"e2: {name}: second run has nothing to do", rc == 0 and "nothing to do" in out and "RESULT" in out)


positive("fewer-events", lambda d: [d["hooks"].pop(e) for e in ("StopFailure", "PermissionRequest")], 8)
positive("several-in-one-event", lambda d: d["hooks"]["Stop"].append({"hooks": [{"type": "command", "command": CCS}, {"type": "command", "command": CCS}]}), 12)
positive("new-event-with-cc-status", lambda d: d["hooks"].update(Elicitation=[{"hooks": [{"type": "command", "command": CCS}]}]), 11)
positive("event-not-an-array-is-skipped", lambda d: d["hooks"].update(Stop={"a": 1}), 9)
positive("only-notification-pair", lambda d: [d["hooks"].pop(e) for e in list(d["hooks"]) if e != "Notification"], 1)
d = json.loads(json.dumps(SYN))
for e in list(d["hooks"]):
    if e != "Notification":
        d["hooks"].pop(e)
h = fake_home("e2-lookalikes", canon(d))
d2 = json.loads(read(sp(h)))
d2["hooks"]["Notification"].append({"hooks": [{"type": "command", "command": CCS + " --extra"}, {"type": "command", "command": " " + CCS},
                                              {"type": "command", "command": TRACK}, {"type": "prompt", "prompt": CCS}]})
write(sp(h), canon(d2))
rc, out, err = run(h, "--yes")
res = json.loads(read(sp(h)))["hooks"]["Notification"][-1]["hooks"]
check("e2: look-alike commands (extra argument, leading space, other script, other key) are not touched",
      rc == 0 and [x.get("command") for x in res] == [CCS + " --extra", " " + CCS, TRACK, None] and res[3]["prompt"] == CCS, (rc, err, res))

# f. formats: byte preservation outside the five literals
def fmt_case(name, content, expect_lines=5):
    h = fake_home("f-" + name, content)
    rc, out, err = run(h, "--yes")
    new = read(sp(h))
    exp = canon_expected_text(content)
    check(f"f: {name}: exit 0 and bytes equal the literal-for-literal expectation", rc == 0 and new == exp, (rc, err))
    check(f"f: {name}: data equals expected", json.loads(new) == expected_after(SYN))


def canon_expected_text(content):
    """Expected result by literal replacement of exactly the 11 spans: the first ten cc-status literals in
    build() are the hook commands (Notification .. UserPromptSubmit); "notes" holds no exact literal of it.
    The osascript command is the first osascript literal (a second one sits in "notes" and must stay)."""
    lit_ccs, lit_osa = json.dumps(CCS, ensure_ascii=False), json.dumps(OSA, ensure_ascii=False)
    parts = content.split(lit_ccs)
    res = parts[0]
    for i, rest in enumerate(parts[1:]):
        res += (json.dumps(g(CCS), ensure_ascii=False) if i < 10 else lit_ccs) + rest
    parts = res.split(lit_osa)
    return parts[0] + json.dumps(g(OSA), ensure_ascii=False) + parts[1] + "".join(lit_osa + p for p in parts[2:])


fmt_case("canonical-indent2", PRE)
fmt_case("crlf", PRE.replace("\n", "\r\n"))
fmt_case("tabs", json.dumps(SYN, indent="\t", ensure_ascii=False) + "\n")
fmt_case("compact-no-trailing-newline", json.dumps(SYN, ensure_ascii=False, separators=(",", ":")))
fmt_case("ascii-escapes-elsewhere", json.dumps(SYN, indent=2, ensure_ascii=True) + "\n")
fmt_case("no-trailing-newline-indent4", json.dumps(SYN, indent=4, ensure_ascii=False))

# g. a different but equivalent escaping of a target literal still counts as that hook
d = json.loads(json.dumps(SYN))
raw = canon(d).replace(json.dumps(CCS), '"\\u002fUsers\\u002f<user>/.config/iterm2/cc-status"', 1)
h = fake_home("g-escaped", raw)
rc, out, err = run(h, "--yes")
check("g: a \\u-escaped literal of a target is matched by value and guarded", rc == 0 and json.loads(read(sp(h))) == expected_after(SYN), (rc, err))

# h. symlinked settings.json: the target file is replaced, the link stays
h = fake_home("h-symlink")
real = os.path.join(h, "real-settings.json")
write(real, PRE)
os.symlink(real, sp(h))
rc, out, err = run(h, "--yes")
check("h: symlink kept, real file updated", rc == 0 and os.path.islink(sp(h)) and read(real) == POST, (rc, err))
check("h: backup holds the original, no temp left", len(backups(h)) == 1 and read(backups(h)[0]) == PRE and leftovers(h) == [] and
      not [f for f in os.listdir(h) if f.startswith(".settings.json.")])

# i. same-second backups never overwrite each other
h = fake_home("i-backups", PRE)
os.makedirs(os.path.join(h, "tmp/herdr"))
stamp = time.strftime("%Y%m%d-%H%M%S")
clash = [os.path.join(h, f"tmp/herdr/claude-settings.json.bak-{s}") for s in (stamp,)]
for p in clash:
    write(p, "earlier backup\n")
rc, out, err = run(h, "--yes")
check("i: an existing backup with the same stamp is kept, a new one is added",
      rc == 0 and all(read(p) == "earlier backup\n" for p in clash) and len(backups(h)) >= 2 and
      any(read(b) == PRE for b in backups(h)), (rc, err, backups(h)))

# j. changed-since-read: another writer lands before os.replace -> FAIL, their file kept, no temp, one line
h = fake_home("j-race", PRE)
other = json.dumps({"other": "writer", "hooks": {}}) + "\n"
prelude = ("import shutil, os\n_cm = shutil.copymode\n"
           "def _cm2(a, b):\n    _cm(a, b)\n    open(os.environ['T_TARGET'], 'w').write(" + repr(other) + ")\n"
           "shutil.copymode = _cm2\n")
rc, out, err = run_hooked(h, prelude)
check("j: changed-since-read -> exit 1, RESULT: FAIL, one line", rc == 1 and err.startswith("RESULT: FAIL: settings.json changed while this ran") and one_line(err), (rc, err))
check("j: the other writer's content is kept and no temp file is left", read(sp(h)) == other and leftovers(h) == [])

# k. post-write failures: file left as it is, backup path + cp command in one line, no automatic restore
for name, after_replace, why in (("emptied", "open(os.environ['T_TARGET'], 'w').close()", "empty"),
                                 ("replaced-by-other", "open(os.environ['T_TARGET'], 'w').write(" + repr(other) + ")", "other writer")):
    h = fake_home("k-" + name, PRE)
    prelude = ("import os\n_r = os.replace\n"
               "def _r2(a, b):\n    _r(a, b)\n    " + after_replace + "\n"
               "os.replace = _r2\n")
    rc, out, err = run_hooked(h, prelude)
    bk = backups(h)
    check(f"k: {name}: exit 1, one RESULT: FAIL line with backup path and cp command",
          rc == 1 and err.startswith("RESULT: FAIL: ") and one_line(err) and len(bk) == 1 and bk[0] in err and
          f"cp -p {bk[0]} {sp(h)}" in err.replace("'", ""), (rc, err))
    check(f"k: {name}: file left as found (no restore), backup equals the original",
          read(sp(h)) == ("" if name == "emptied" else other) and read(bk[0]) == PRE, read(sp(h))[:60])
    check(f"k: {name}: no temp file left", leftovers(h) == [])

# l. guard logic with a dummy command: runner's guarded text, real command text swapped for a dummy
raw_h = fake_home("l-source", PRE)
run(raw_h, "--yes")
done = json.loads(read(sp(raw_h)))["hooks"]
cc_guarded = done["Stop"][0]["hooks"][0]["command"]
osa_guarded = done["Notification"][0]["hooks"][0]["command"]
check("l: guarded cc-status text is exactly HEAD + original + TAIL", cc_guarded == g(CCS) == '[ -n "$HC_TERMINAL_ID" ] || { ' + CCS + "; }", cc_guarded)
check("l: guarded osascript text is exactly HEAD + original + TAIL", osa_guarded == g(OSA), osa_guarded)

arena = os.path.join(BASE, "g-l-arena")
shutil.rmtree(arena, ignore_errors=True)
os.makedirs(arena)
dummy = os.path.join(arena, "dummy-status.sh")  # reads stdin, records it and an "ran" marker
write(dummy, '#!/bin/sh\ncat > "$1.stdin"\necho ran > "$1.ran"\n')
os.chmod(dummy, 0o755)
shells = [s for s in ("sh", "bash", "zsh") if shutil.which(s)]
payload = '{"hook_event_name":"Stop","session_id":"abc"}\n'


def run_cmd(shell, cmd, marker, herdr):
    env = {k: v for k, v in os.environ.items() if k != "HC_TERMINAL_ID"}
    if herdr is not None:
        env["HC_TERMINAL_ID"] = herdr
    for ext in (".stdin", ".ran", ".a", ".b"):
        if os.path.exists(marker + ext):
            os.unlink(marker + ext)
    return subprocess.run([shell, "-c", cmd], input=payload, env=env, capture_output=True, text=True, timeout=20)


def wait_for(path, secs=2.0):
    end = time.time() + secs
    while time.time() < end:
        if os.path.exists(path):
            return True
        time.sleep(0.05)
    return False


assert "cc-status" not in dummy and "osascript" not in dummy
for shell in shells:
    for herdr in (None, "", "t4"):
        marker = os.path.join(arena, f"{shell}-{herdr}")
        cmd = cc_guarded.replace(CCS, f"{dummy} {marker}")
        assert "cc-status" not in cmd and "osascript" not in cmd and "afplay" not in cmd
        p = run_cmd(shell, cmd, marker, herdr)
        ran = os.path.exists(marker + ".ran")
        label = f"{shell}, HC_TERMINAL_ID={'unset' if herdr is None else repr(herdr)}"
        if herdr:  # set and non-empty: skipped
            check(f"l: cc-status guard skips ({label})", p.returncode == 0 and not ran and not os.path.exists(marker + ".stdin"), (p.returncode, p.stderr))
        else:  # unset or empty: runs, stdin reaches the command
            check(f"l: cc-status guard runs the command ({label})", p.returncode == 0 and ran, (p.returncode, p.stderr))
            check(f"l: stdin reaches the command intact ({label})", ran and read(marker + ".stdin") == payload)

# the osascript form is "A & B": both halves must be skipped together, and both run otherwise
for shell in shells:
    for herdr in (None, "t4"):
        marker = os.path.join(arena, f"{shell}-osa-{herdr}")
        fake = f"echo a > {marker}.a & echo b > {marker}.b"
        cmd = osa_guarded.replace(OSA, fake)
        assert "osascript" not in cmd and "afplay" not in cmd
        p = run_cmd(shell, cmd, marker, herdr)
        label = f"{shell}, HC_TERMINAL_ID={'unset' if herdr is None else repr(herdr)}"
        if herdr:
            time.sleep(0.4)
            check(f"l: osascript-style 'A & B' guard skips both halves ({label})",
                  p.returncode == 0 and not os.path.exists(marker + ".a") and not os.path.exists(marker + ".b"), (p.returncode, p.stderr))
        else:
            check(f"l: osascript-style 'A & B' guard runs both halves ({label})",
                  p.returncode == 0 and wait_for(marker + ".a") and wait_for(marker + ".b"), (p.returncode, p.stderr))

# the unguarded form of the same dummy always runs (control for the markers above)
marker = os.path.join(arena, "control")
p = run_cmd("sh", f"{dummy} {marker}", marker, "t4")
check("l: control: the unguarded dummy runs even with HC_TERMINAL_ID set", os.path.exists(marker + ".ran"))

# n. the embedded Python is isolated (python3 -I): planted stdlib look-alikes in the cwd are not imported
plant = os.path.join(BASE, "g-n-plant")
shutil.rmtree(plant, ignore_errors=True)
os.makedirs(plant)
for mod in ("json", "shutil", "tempfile", "os", "time", "shlex"):
    write(os.path.join(plant, mod + ".py"), "import sys\nsys.stderr.write('PLANTED " + mod + "\\n')\nraise SystemExit(99)\n")
h = fake_home("n-isolated", PRE)


def run_in(cwd, *args, extra_env=None):
    env = dict(os.environ, HOME=h, TMPDIR=os.path.join(h, "tmp"))
    env.update(extra_env or {})
    p = subprocess.run(["bash", RUNNER, *args], env=env, cwd=cwd, capture_output=True, text=True)
    return p.returncode, p.stdout, p.stderr


with open(RUNNER, encoding="utf-8") as fh:
    embedded = fh.read().split("<<'PY'\n", 1)[1].rsplit("\nPY\n", 1)[0]
ctl = subprocess.run(["python3", "-", "check", sp(h), os.path.join(h, "tmp/herdr")], input=embedded, cwd=plant,
                     env=dict(os.environ, HOME=h, TMPDIR=os.path.join(h, "tmp")), capture_output=True, text=True)
check("n: control: without -I the planted json.py/shutil.py in the cwd DOES shadow the stdlib (the plant works)",
      "PLANTED" in ctl.stderr and ctl.returncode != 0, (ctl.returncode, ctl.stderr))
check("n: the runner invokes the embedded Python as python3 -I", "python3 -I - " in open(RUNNER, encoding="utf-8").read())
rc, out, err = run_in(plant)
check("n: check from a cwd with planted stdlib modules: exit 0, normal output, no PLANTED",
      rc == 0 and "alert hooks to guard: 11" in out and "PLANTED" not in out + err and err == "", (rc, out, err))
rc, out, err = run_in(plant, "--yes", extra_env={"PYTHONPATH": plant})
check("n: --yes from that cwd with PYTHONPATH pointing at the plants: OK, no PLANTED",
      rc == 0 and out.strip().splitlines()[-1].startswith("RESULT: OK, 11") and "PLANTED" not in out + err, (rc, out, err))
check("n: result equals the expected guarded file", read(sp(h)) == POST)

failed = [n for n, ok in results if not ok]
print(f"\n{len(results) - len(failed)} passed, {len(failed)} failed")
for n in failed:
    print("FAILED:", n)
# Remove the fake homes this run made (tests/g-*), as the allow-rules suite does.
for d in os.listdir(BASE):
    if d.startswith("g-") and os.path.isdir(os.path.join(BASE, d)):
        shutil.rmtree(os.path.join(BASE, d), ignore_errors=True)
sys.exit(1 if failed else 0)
