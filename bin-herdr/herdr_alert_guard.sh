#!/bin/bash
# ==============================================================================
#  Title        : Make the Claude Code alert hooks skip inside Herdr
#  File         : herdr_alert_guard.sh
#  Description  : Wraps hook commands in ~/.claude/settings.json so they run only
#                 outside Herdr ($HC_TERMINAL_ID unset): every hook (any event)
#                 whose command is exactly the iTerm2 cc-status script, and the
#                 one Notification osascript/afplay alert. Each command C becomes
#                     [ -n "$HC_TERMINAL_ID" ] || { C; }
#                 (a brace group, so stdin still reaches C when it runs). Every
#                 other hook is left alone, including subagent-track.sh. Only
#                 the text of the matching JSON string literals is replaced, so
#                 every other byte of the file stays as it is.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Version      : 1.1.2
#  Created      : 2026-11-09
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : bash  |  Python >= 3.9
# ==============================================================================
# Usage:
#   bash ~/bin/herdr/herdr_alert_guard.sh          # check: show what would change, write nothing
#   bash ~/bin/herdr/herdr_alert_guard.sh --yes    # apply (backup first)
# Exit: 0 OK or nothing to do, 1 FAIL (one RESULT: FAIL line), 2 usage.
#   Before the write a FAIL leaves the file untouched. After the write (os.replace)
#   the file is never changed again: a FAIL line then names the backup and gives the
#   exact cp command to restore it.
#
# Scope: the literals are located through hooks.<Event>[].hooks[].command (any event), not
# by a whole-file search, so the same text elsewhere in the file (prose, other keys) is never
# touched. Count-agnostic for cc-status (10 today); the osascript command must occur exactly
# once, in Notification. Everything found original -> guard all; everything found guarded ->
# nothing to do; any mix, or a missing osascript/cc-status command -> refused.
#
# Known limit: a write by another process that lands between the changed-since-read
# check and os.replace is silently lost and the run still reports OK. It is in neither
# the new file nor the backup (the backup is taken before the check), so it cannot be
# recovered. Rename has no compare-and-swap; the window is well under a millisecond.
# Run --yes only when no other session is editing settings.json.
#
# Change log:
#   (2026-11-09) moved to ~/bin/herdr/ (local to this laptop, not in a repo); backups still go
#                to ~/tmp/herdr/.
#   (2026-11-28) backups moved to $TMPDIR/herdr/ (~/tmp removed); tests set TMPDIR per fake HOME.
#   1.1.2 2026-11-09  Final review finding 2: header states the lost-write window as in
#                     add_herdr_allow_rules.sh (not recoverable from the backup, well under a
#                     millisecond) and both post-write failures use its single wording.
#   1.1.1 2026-11-09  Review finding 5: the embedded Python runs as python3 -I (isolated: no
#                     cwd or PYTHONPATH on sys.path), so a json.py/shutil.py/tempfile.py in the
#                     current directory cannot shadow the stdlib.
#   1.1.0 2026-11-09  Scope widened (operator): every cc-status hook of any event, not only
#                     Notification/Stop/StopFailure/SubagentStop; count-agnostic.
#   1.0.0 2026-11-09  First version, structured like add_herdr_allow_rules.sh 1.2.0.
set -euo pipefail

MODE=check
case "${1:-}" in
  "") ;;
  --yes) MODE=apply ;;
  *) echo "unknown argument: $1 (use --yes, or nothing for a check)" >&2; exit 2 ;;
esac
[ $# -le 1 ] || { echo "too many arguments" >&2; exit 2; }

SETTINGS="$HOME/.claude/settings.json"
TMP_BASE="${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}"; BACKUP_DIR="${TMP_BASE%/}/herdr"   # $TMPDIR since 2026-11-28 (~/tmp removed)

python3 -I - "$MODE" "$SETTINGS" "$BACKUP_DIR" <<'PY'
import json, os, shlex, shutil, sys, tempfile, time
from json.decoder import scanstring

OSA = ("osascript -e 'display notification \"Claude Code needs your attention\" "
       "with title \"Claude Code\"' & afplay ~/Library/Sounds/oldQuack.aiff")
CCS = "/Users/<user>/.config/iterm2/cc-status"
NAMES = [("osascript", OSA), ("cc-status", CCS)]
GUARD_HEAD = '[ -n "$HC_TERMINAL_ID" ] || { '
GUARD_TAIL = "; }"


def guarded(cmd):
    return GUARD_HEAD + cmd + GUARD_TAIL


WS = " \t\n\r"
DEC = json.JSONDecoder()


class Fail(Exception):
    pass


def skip_ws(t, i):
    while i < len(t) and t[i] in WS:
        i += 1
    return i


def parse_value(t, i):
    """End index of the JSON value that starts exactly at t[i]."""
    if i >= len(t):
        raise Fail("unexpected end of file")
    c = t[i]
    if c == "{":
        return parse_object(t, i)[0]
    if c == "[":
        return parse_array(t, i)[0]
    if c == '"':
        return scanstring(t, i + 1)[1]
    return DEC.raw_decode(t, i)[1]


def parse_object(t, i):
    """t[i] is '{'. Returns (end, {key: (key_start, value_start, value_end)}); last duplicate wins, as in json.loads."""
    members = {}
    i = skip_ws(t, i + 1)
    if t[i] == "}":
        return i + 1, members
    while True:
        if t[i] != '"':
            raise Fail(f"expected a key at offset {i}")
        key, j = scanstring(t, i + 1)
        key_start = i
        j = skip_ws(t, j)
        if t[j] != ":":
            raise Fail(f"expected ':' at offset {j}")
        vs = skip_ws(t, j + 1)
        ve = parse_value(t, vs)
        members[key] = (key_start, vs, ve)
        i = skip_ws(t, ve)
        if t[i] == ",":
            i = skip_ws(t, i + 1)
            continue
        if t[i] == "}":
            return i + 1, members
        raise Fail(f"expected ',' or '}}' at offset {i}")


def parse_array(t, i):
    """t[i] is '['. Returns (end, [(start, end), ...], index of ']')."""
    elems = []
    i = skip_ws(t, i + 1)
    if t[i] == "]":
        return i + 1, elems, i
    while True:
        s = i
        e = parse_value(t, s)
        elems.append((s, e))
        i = skip_ws(t, e)
        if t[i] == ",":
            i = skip_ws(t, i + 1)
            continue
        if t[i] == "]":
            return i + 1, elems, i
        raise Fail(f"expected ',' or ']' at offset {i}")


def command_spans(t):
    """[(event, value_start, value_end)] of every hooks.<event>[].hooks[].command whose value is a string."""
    start = skip_ws(t, 0)
    if start >= len(t) or t[start] != "{":
        raise Fail("settings.json is not a JSON object")
    end, top = parse_object(t, start)
    if skip_ws(t, end) != len(t):
        raise Fail("trailing content after the top-level object")
    if "hooks" not in top:
        raise Fail("no hooks object; nothing to guard")
    hvs = top["hooks"][1]
    if t[hvs] != "{":
        raise Fail("hooks is not an object")
    spans = []
    for event, (_, evs, _) in parse_object(t, hvs)[1].items():
        if t[evs] != "[":
            continue
        for gs, _ in parse_array(t, evs)[1]:
            if t[gs] != "{":
                continue
            _, group = parse_object(t, gs)
            if "hooks" not in group or t[group["hooks"][1]] != "[":
                continue
            for hs, _ in parse_array(t, group["hooks"][1])[1]:
                if t[hs] != "{":
                    continue
                _, hook = parse_object(t, hs)
                if "command" in hook and t[hook["command"][1]] == '"':
                    spans.append((event, hook["command"][1], hook["command"][2]))
    return spans


def classify(t):
    """(originals, guarded): lists of (event, name, original command, start, end) for the target commands."""
    originals, done = [], []
    for event, s, e in command_spans(t):
        val = json.loads(t[s:e])
        for name, old in NAMES:
            if val == old:
                originals.append((event, name, old, s, e))
            elif val == guarded(old):
                done.append((event, name, old, s, e))
    return originals, done


def count(items, name):
    return sum(1 for i in items if i[1] == name)


def read_text(p):
    with open(p, encoding="utf-8", newline="") as fh:
        return fh.read()


def apply_edits(t, edits):
    for s, e, rep in sorted(edits, key=lambda x: x[0], reverse=True):
        t = t[:s] + rep + t[e:]
    return t


def expected_data(raw):
    """json.loads(raw) with exactly the target commands replaced by their guarded form; returns (data, n)."""
    d = json.loads(raw)
    n = 0
    for groups in d["hooks"].values():
        if not isinstance(groups, list):
            continue
        for group in groups:
            for hook in (group.get("hooks", []) if isinstance(group, dict) and isinstance(group.get("hooks"), list) else []):
                if isinstance(hook, dict) and hook.get("command") in (OSA, CCS):
                    hook["command"] = guarded(hook["command"])
                    n += 1
    return d, n


def main():
    mode, path, backup_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    target = os.path.realpath(path)
    raw = read_text(target)
    json.loads(raw)
    originals, done = classify(raw)
    total = {name: count(originals, name) + count(done, name) for name, _ in NAMES}
    summary = (f"osascript original={count(originals, 'osascript')} guarded={count(done, 'osascript')}, "
               f"cc-status original={count(originals, 'cc-status')} guarded={count(done, 'cc-status')}")
    print(f"settings: {target}")
    if total["osascript"] != 1 or total["cc-status"] < 1 or any(e != "Notification" for e, n, *_ in originals + done if n == "osascript"):
        raise Fail("expected exactly one osascript command (in Notification) and at least one cc-status command; "
                   f"refusing to guess: {summary}")
    if originals and done:
        raise Fail(f"mixed state, some hooks guarded and some not; refusing to guess: {summary}")
    if done:
        print(f"alert hooks already guarded: {len(done)} (osascript 1, cc-status {total['cc-status']})")
        print("RESULT: nothing to do, nothing written")
        return 0

    n_cc = count(originals, "cc-status")
    print(f"alert hooks to guard: {len(originals)} (osascript 1, cc-status {n_cc})")
    for event, name, old, _, _ in originals:
        shown = old if len(old) <= 60 else old[:57] + "..."
        print(f"  ~ {event}: {name}: {shown}")
    if mode == "check":
        print("RESULT: check only, nothing written")
        return 0

    edits = [(s_, e_, json.dumps(guarded(old), ensure_ascii=False)) for _, _, old, s_, e_ in originals]
    new = apply_edits(raw, edits)

    # Self-checks before any write: same data apart from the target commands, same bytes elsewhere.
    expected, n_exp = expected_data(raw)
    if n_exp != len(originals):
        raise Fail(f"self-check failed (found {len(originals)} commands by position but {n_exp} by value); nothing written")
    if json.loads(new) != expected:
        raise Fail("self-check failed (result differs from the expected settings); nothing written")
    pos, shift = [], 0  # where each replacement sits in the new text
    for s_, e_, rep in sorted(edits, key=lambda x: x[0]):
        pos.append((s_ + shift, rep, raw[s_:e_]))
        shift += len(rep) - (e_ - s_)
    back = new
    for p, rep, orig in reversed(pos):  # undo from the end so earlier positions stay valid
        if back[p:p + len(rep)] != rep:
            raise Fail("self-check failed (a replacement is not where expected); nothing written")
        back = back[:p] + orig + back[p + len(rep):]
    if back != raw:
        raise Fail("self-check failed (bytes outside the guarded hook commands changed); nothing written")
    o2, d2 = classify(new)
    if o2 or len(d2) != len(originals):
        raise Fail("self-check failed (guarded hooks not found as expected in the result); nothing written")

    os.makedirs(backup_dir, exist_ok=True)
    stamp = time.strftime("%Y%m%d-%H%M%S")
    backup = os.path.join(backup_dir, f"claude-settings.json.bak-{stamp}")
    k = 1
    while os.path.exists(backup):  # never overwrite an earlier backup taken in the same second
        backup = os.path.join(backup_dir, f"claude-settings.json.bak-{stamp}-{k}")
        k += 1
    shutil.copy2(target, backup)

    fd, tmp = tempfile.mkstemp(prefix=".settings.json.", suffix=".tmp", dir=os.path.dirname(target))
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="") as fh:
            fh.write(new)
            fh.flush()
            os.fsync(fh.fileno())
        shutil.copymode(target, tmp)
        if read_text(target) != raw:
            raise Fail("settings.json changed while this ran (another session?); nothing written, run again")
        os.replace(tmp, target)
    except BaseException:
        if os.path.exists(tmp):
            os.unlink(tmp)
        raise

    # From here on the file is never touched again: on any problem report the backup and
    # the exact command to restore it, and let the operator decide.
    hint = f"backup at {backup}; to restore: cp -p {shlex.quote(backup)} {shlex.quote(target)}"
    try:
        after = read_text(target)
    except Exception as exc:
        raise Fail(f"settings.json was NOT restored (it is as the other writer or this run left it; re-read failed: {exc}); {hint}")
    if after != new:
        raise Fail(f"settings.json was NOT restored (it is as the other writer or this run left it); {hint}")
    print(f"backup: {backup}")
    print(f"RESULT: OK, {len(originals)} alert hooks guarded (osascript 1, cc-status {n_cc})")
    return 0


try:
    sys.exit(main())
except (Fail, OSError, ValueError, TypeError, KeyError, IndexError) as exc:
    print(f"RESULT: FAIL: {exc}", file=sys.stderr)
    sys.exit(1)
PY
