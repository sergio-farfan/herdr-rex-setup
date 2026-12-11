#!/usr/bin/env python3
# ==============================================================================
#  Title        : OSC 7577 resume hook for Claude Code in Herdr
#  File         : ~/.claude/hooks/osc7577-resume.py
#  Description  : SessionStart hook: tells herdr-core how to resume this Claude Code
#                 session after a core stop, crash or reboot (OSC 7577).
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Created      : 2026-12-02
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : Python >= 3.9  |  hc (herdr-core) 0.1.23+
# ==============================================================================
"""Claude Code SessionStart hook: tell herdr-core how to resume this session (OSC 7577).

Sergio Farfan, 2 December 2026. Interim until Herdr's own Claude Code integration reports
through OSC 7577 (herdr-core issue #510); remove it then.

- Acts only in a herdr-core terminal (HC_TERMINAL_ID and OSC7577_TOKEN set); does nothing
  elsewhere, so Rex keeps using its own hook.
- Reports the long-lived claude process (not this hook) on that process's own tty, signed as
  sha256(body + ":" + token), per the OSC 7577 spec revision 0.5.
- Resume command: claude --resume <session id> plus the session-shaping flags it was started
  with, read exactly from hc (not ps). Prompts and session pickers are dropped; -p/--print
  sessions and sessions started with a flag not listed here are not reported (no resume).
Test: OSC7577_DRYRUN=1 prints the command instead of sending it.
"""
import base64, hashlib, json, os, shutil, subprocess, sys, time

KEEP = {  # flag -> number of values
    "--model": 1, "--effort": 1, "--permission-mode": 1, "--settings": 1, "--agent": 1,
    "--add-dir": "many", "--allowedTools": "many", "--allowed-tools": "many",
    "--disallowedTools": "many", "--disallowed-tools": "many",
    "--append-system-prompt": 1, "--system-prompt": 1, "--mcp-config": "many",
    "--strict-mcp-config": 0, "--verbose": 0, "--ide": 0,
}
DROP = {"--continue": 0, "-c": 0, "--resume": "optional", "-r": "optional", "--fork-session": 0, "--session-id": 1}
NEVER = {"-p", "--print"}

def ps(field, pid):
    return subprocess.run(["ps", "-o", field + "=", "-p", str(pid)], capture_output=True, text=True).stdout.strip()

def filtered(argv):
    out, i = [], 1
    while i < len(argv):
        a = argv[i]
        name, inline = (a.split("=", 1) + [None])[:2] if a.startswith("--") and "=" in a else (a, None)
        if name in NEVER:
            return None
        if name in KEEP or name in DROP:
            n = KEEP.get(name, DROP.get(name))
            take = [a]
            if inline is None:
                if n == 1:
                    take.append(argv[i + 1]) if i + 1 < len(argv) else None; i += 1
                elif n == "many":
                    while i + 1 < len(argv) and not argv[i + 1].startswith("-"):
                        take.append(argv[i + 1]); i += 1
                elif n == "optional" and i + 1 < len(argv) and not argv[i + 1].startswith("-"):
                    take.append(argv[i + 1]); i += 1
            if name in KEEP:
                out += take
        elif a == "--":
            break
        elif a.startswith("-"):
            return None  # a flag we do not know: do not resume
        # anything else is a prompt: never comes back
        i += 1
    return out

def main():
    if not os.environ.get("HC_TERMINAL_ID") or not os.environ.get("OSC7577_TOKEN"):
        return
    data = json.load(sys.stdin)
    sid, cwd = data.get("session_id"), data.get("cwd") or os.getcwd()
    if not sid:
        return
    pid = os.getppid()
    for _ in range(10):
        if os.path.basename(ps("comm", pid)) == "claude":
            break
        pid = int(ps("ppid", pid) or 1)
        if pid <= 1:
            return
    hc = shutil.which("hc") or os.path.expanduser("~/.local/bin/hc")
    t = json.loads(subprocess.run([hc, "get", os.environ["HC_TERMINAL_ID"], "--json"], capture_output=True, text=True).stdout or "{}")
    for cand in (t.get("foreground") or {}, t):
        if cand.get("pid") == pid and os.path.basename((cand.get("argv") or [""])[0]) == "claude":
            argv = cand["argv"]; break
    else:
        return  # cannot read this claude's exact command line: do not resume
    flags = filtered(argv)
    if flags is None:
        return
    cmd = ["claude", "--resume", sid] + flags
    if os.environ.get("OSC7577_DRYRUN"):
        print(json.dumps(cmd)); return
    tty = ps("tty", pid)
    if not tty or tty in ("?", "??"):
        return
    b = lambda s: base64.b64encode(s.encode()).decode()
    body = "pid=%d:time=%d:argv=%s:cwd=%s" % (pid, int(time.time()), ",".join(b(x) for x in cmd), b(cwd))
    mac = hashlib.sha256((body + ":" + os.environ["OSC7577_TOKEN"]).encode()).hexdigest()
    with open("/dev/" + tty, "w") as f:
        f.write("\x1b]7577;%s:mac=%s\x1b\\" % (body, mac))

if __name__ == "__main__":
    try:
        main()
    except Exception:
        pass  # a hook must never break a session
