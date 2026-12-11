#!/bin/bash
# ==============================================================================
#  Title        : Add read-only Herdr allow rules to Claude Code user settings
#  File         : add_herdr_allow_rules.sh
#  Description  : Keeps ~/.claude/settings.json permissions.allow in line with
#                 the narrow, read-only rule set for the Herdr CLIs (herdr-app
#                 ls/status/commands/--skill/--version, hc --skill/--help/ls/
#                 wait/templates/machine ls): adds missing rules and
#                 removes retired ones by editing only the allow array's text,
#                 so every other byte of the file stays as it is.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Version      : 1.2.2
#  Created      : 2026-11-08
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : bash  |  Python >= 3.9
# ==============================================================================
# Usage:
#   bash ~/bin/herdr/add_herdr_allow_rules.sh          # check: show what would change, write nothing
#   bash ~/bin/herdr/add_herdr_allow_rules.sh --yes    # apply (backup first)
# Exit: 0 OK or nothing to do, 1 FAIL (one RESULT: FAIL line), 2 usage.
#   Before the write a FAIL leaves the file untouched. After the write (os.replace)
#   the file is never changed again: a FAIL line then says settings.json was NOT restored,
#   names the backup and gives the exact cp command (restoring it is the operator's call).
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
#   1.2.2 2026-11-09  Final review finding 1: a backup taken in the same second as an earlier
#                     one (for example herdr_alert_guard.sh just before) gets a -1, -2 suffix
#                     instead of overwriting it.
#   1.2.1 2026-11-09  Fix round after the 1.2.0 review (~/tmp/reviews/allow-rules-v1.2.0.md,
#                     findings 1-3; nits 4-5 stay open): header and change log no longer
#                     promise recovery of the lost write (it is in neither file nor backup;
#                     run --yes when no other session edits settings.json), window stated as
#                     well under a millisecond; both post-write failures use one message
#                     ("settings.json was NOT restored ..."); the embedded Python runs as
#                     python3 -I - so a json.py in the cwd cannot shadow the stdlib.
#   1.2.0 2026-11-09  Operator-approved changes after the 1.1.x reviews: Bash(hc get *) and
#                     Bash(hc read *) moved from RULES to RETIRED (11 rules remain; reading
#                     other terminals goes back to review) and are removed when present;
#                     no automatic restore any more: on any failure after os.replace the
#                     file is left as it is and one RESULT: FAIL line gives the backup
#                     path and the cp command; the changed-since-read lost-write window is
#                     documented in the header. All other review findings stay open.
#   1.1.1 2026-11-09  Second review (~/tmp/reviews/add_herdr_allow_rules_v1.1.0.md, minor 1):
#                     after the write, restore only if the file is empty or unreadable,
#                     atomically; a valid but different file (another writer) is left
#                     alone and reported.
#   1.1.0 2026-11-09  Review fixes (~/tmp/reviews/add_herdr_allow_rules.md, findings 1-5):
#                     textual splice of the allow array instead of re-serialising the
#                     whole file; semantic pre-write check, byte re-read and restore on
#                     failure; atomic temp-file + os.replace with a changed-since-read
#                     guard; one-line errors, no side effects in check mode; the two
#                     "herdr-app shot" rules are retired (a wildcard cannot keep them
#                     inside ~/tmp/herdr) and removed when present.
#   1.0.0 2026-11-08  First version.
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

RULES = [
    "Bash(herdr-app --skill)",
    "Bash(herdr-app --version)",
    "Bash(herdr-app ls *)",
    "Bash(herdr-app status *)",
    "Bash(herdr-app commands *)",
    "Bash(hc --skill)",
    "Bash(hc --help)",
    "Bash(hc ls *)",
    "Bash(hc wait *)",
    "Bash(hc templates *)",
    "Bash(hc machine ls *)",
]
# Retired in 1.1.0: "*" also matches "../", so these allowed writes outside ~/tmp/herdr.
# Retired in 1.2.0: hc get/read let a session read other terminals; that goes back to review.
RETIRED = [
    "Bash(herdr-app shot ~/tmp/herdr/*)",
    "Bash(herdr-app shot /Users/<user>/tmp/herdr/*)",
    "Bash(hc get *)",
    "Bash(hc read *)",
]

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


def locate_allow(t):
    """Spans of permissions.allow: (allow_key_start, array_start, elems, close_index)."""
    start = skip_ws(t, 0)
    if start >= len(t) or t[start] != "{":
        raise Fail("settings.json is not a JSON object")
    end, top = parse_object(t, start)
    if skip_ws(t, end) != len(t):
        raise Fail("trailing content after the top-level object")
    if "permissions" not in top:
        raise Fail("no permissions object; add one by hand first, refusing to restructure the file")
    _, pvs, _ = top["permissions"]
    if t[pvs] != "{":
        raise Fail("permissions is not an object")
    _, pm = parse_object(t, pvs)
    if "allow" not in pm:
        raise Fail("no permissions.allow array; add one by hand first, refusing to restructure the file")
    aks, avs, _ = pm["allow"]
    if t[avs] != "[":
        raise Fail("permissions.allow is not an array")
    _, elems, close = parse_array(t, avs)
    return aks, avs, elems, close


def apply_edits(t, edits):
    for s, e, rep in sorted(edits, key=lambda x: x[0], reverse=True):
        t = t[:s] + rep + t[e:]
    return t


def remove_rules(t, retired):
    _, _, elems, _ = locate_allow(t)
    values = [json.loads(t[s:e]) for s, e in elems]
    drop = [k for k, v in enumerate(values) if v in retired]
    if not drop:
        return t
    if len(drop) == len(elems):
        return apply_edits(t, [(elems[0][0], elems[-1][1], "")])
    edits = []
    lead = 0
    while lead < len(elems) and lead in drop:
        lead += 1
    if lead:  # leading run: cut from the first element to the first kept one
        edits.append((elems[0][0], elems[lead][0], ""))
    for k in drop:
        if k >= lead:  # cut the separator before it together with the element
            edits.append((elems[k - 1][1], elems[k][1], ""))
    return apply_edits(t, edits)


def add_rules(t, missing):
    if not missing:
        return t
    aks, avs, elems, close = locate_allow(t)
    lits = [json.dumps(r, ensure_ascii=False) for r in missing]
    if not elems:
        line_start = t.rfind("\n", 0, aks) + 1
        base = t[line_start:aks]
        if base.strip():
            base = ""
        ind = base + "  "
        body = ",\n".join(ind + x for x in lits)
        return t[:avs + 1] + "\n" + body + "\n" + base + t[close:]
    last_s, last_e = elems[-1]
    before = elems[-2][1] if len(elems) > 1 else avs + 1
    gap = t[before:last_s].lstrip(",")
    if "\n" in gap:
        nl = "\r\n" if "\r\n" in gap else "\n"
        sep = "," + nl + gap.rsplit("\n", 1)[1]
    else:
        sep = ", "
    return t[:last_e] + "".join(sep + x for x in lits) + t[last_e:]


def read_text(p):
    with open(p, encoding="utf-8", newline="") as fh:
        return fh.read()


def main():
    mode, path, backup_dir = sys.argv[1], sys.argv[2], sys.argv[3]
    target = os.path.realpath(path)
    raw = read_text(target)
    data = json.loads(raw)
    locate_allow(raw)  # validates the shape before anything else
    allow = data["permissions"]["allow"]
    retired_present = [r for r in RETIRED if r in allow]
    kept = [x for x in allow if x not in RETIRED]
    missing = [r for r in RULES if r not in kept]

    print(f"settings: {target}")
    print(f"allow rules now: {len(allow)}; to add: {len(missing)}; retired to remove: {len(retired_present)}")
    for r in missing:
        print(f"  + {r}")
    for r in retired_present:
        print(f"  - {r}")
    if not missing and not retired_present:
        print("RESULT: nothing to do, nothing written")
        return 0
    if mode == "check":
        print("RESULT: check only, nothing written")
        return 0

    new = add_rules(remove_rules(raw, RETIRED), missing)
    expected = json.loads(raw)
    expected["permissions"]["allow"] = kept + missing
    if json.loads(new) != expected:
        raise Fail("splice self-check failed (result differs from the expected settings); nothing written")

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
    msg = (f"settings.json was NOT restored (it is as the other writer or this run left it); "
           f"backup at {backup}; to restore: cp -p {shlex.quote(backup)} {shlex.quote(target)}")
    try:
        after = read_text(target)
    except Exception:
        raise Fail(msg)
    if after != new:
        raise Fail(msg)
    print(f"backup: {backup}")
    print(f"RESULT: OK, {len(missing)} added, {len(retired_present)} removed, allow rules now {len(expected['permissions']['allow'])}")
    return 0


try:
    sys.exit(main())
except (Fail, OSError, ValueError, TypeError, KeyError, IndexError) as exc:
    print(f"RESULT: FAIL: {exc}", file=sys.stderr)
    sys.exit(1)
PY
