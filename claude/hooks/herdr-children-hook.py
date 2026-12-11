#!/usr/bin/env python3
# ==============================================================================
#  Title        : Herdr close reminder hook
#  File         : ~/.claude/hooks/herdr-children-hook.py
#  Description  : UserPromptSubmit and Stop hook: reminds a Herdr parent to close
#                 children that are done and not held. Reads only; never kills.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Version      : 1.0.1
#  Created      : 2026-12-05
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : Python >= 3.9  |  hc (herdr-core)
# ==============================================================================
# Claude Code hook (UserPromptSubmit and Stop): remind a Herdr parent to close children
# that are done and not held. Sergio Farfan, 2026-12-05, 1.0.1. Reads only; never kills.
# Tested on Claude Code 2.1.336. Docs (code.claude.com/docs/en/hooks, checked 2026-12-05):
#   UserPromptSubmit additionalContext is added alongside the prompt (no extra turn; a child's
#   report arriving while the parent is idle is a prompt too). Stop hookSpecificOutput.
#   additionalContext is "non-error feedback ... the conversation continues", so it costs one
#   more turn: given at most once per child (address@status_ms), never when stop_hook_active.
# Any failure exits 0 silently. Does nothing outside Herdr or with no closable child.
import json, os, re, subprocess, sys, tempfile, time


def main():
    if not os.environ.get("HC_TERMINAL_ID"):
        return
    ev = json.load(sys.stdin)
    name = ev.get("hook_event_name")
    if name == "Stop" and ev.get("stop_hook_active"):
        return
    r = subprocess.run([os.path.expanduser("~/bin/herdr/herdr-children"), "--json"],
                       capture_output=True, text=True, timeout=25)
    data = json.loads(r.stdout)
    text = data.get("reminder") or ""
    if not text:
        return
    if name == "UserPromptSubmit":
        print(json.dumps({"hookSpecificOutput": {"hookEventName": "UserPromptSubmit", "additionalContext": text}}))
        return
    if name != "Stop":
        return
    kids = {k["address"]: k for k in data.get("children", [])}
    keys = {"%s@%s" % (a, kids.get(a, {}).get("status_ms")) for a in data.get("closable", [])}
    state_dir = os.path.expanduser("~/.local/state/herdr-children")
    os.makedirs(state_dir, exist_ok=True)
    for old in os.listdir(state_dir):  # prune after 7 days
        p = os.path.join(state_dir, old)
        if time.time() - os.path.getmtime(p) > 7 * 86400:
            os.remove(p)
    sid = ev.get("session_id") or ("terminal-" + os.environ["HC_TERMINAL_ID"])
    f = os.path.join(state_dir, "stop-reminded-%s.json" % re.sub(r"[^A-Za-z0-9_-]", "_", sid))
    try:
        seen = set(json.load(open(f)))
    except (OSError, ValueError):
        seen = set()
    if keys <= seen:
        return
    fd, tmp = tempfile.mkstemp(dir=state_dir)
    with os.fdopen(fd, "w") as out:
        json.dump(sorted(seen | keys), out)
    os.replace(tmp, f)
    print(json.dumps({"hookSpecificOutput": {"hookEventName": "Stop", "additionalContext": text}}))


try:
    main()
except Exception:
    pass
sys.exit(0)
