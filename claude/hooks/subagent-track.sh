#!/bin/bash
# ==============================================================================
#  Title        : Subagent tracker for the status line
#  File         : ~/.claude/hooks/subagent-track.sh
#  Description  : SubagentStart/Stop and SessionStart/End hook: one file per running
#                 subagent under $TMPDIR/claude-subagents/<session>/.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Created      : 2026-11-09
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : bash (builtins only)
# ==============================================================================
# Track running subagents for the status line.
# Wired to SubagentStart / SubagentStop / SessionStart / SessionEnd hooks.
# State: one file per running subagent at
#   $TMPDIR/claude-subagents/<session_id>/<agent_id>   (content: agent_type)
# statusline.sh reads this directory to render the subagent segment.
#
# Bash builtins only (no cat/jq; rm/mkdir only when there is something to do):
# on this Mac each external command costs 0.5-1.5 s because the endpoint
# security agents inspect every exec, and with cat + 2-4 jq the SessionEnd run
# took 6-10 s and was cancelled at its timeout (2026-11-23). The fields read
# here are plain identifiers, so a regex on the hook's JSON input is enough;
# an escaped quote inside another string value cannot match it.

IFS= read -r -d '' input   # whole stdin; read returns 1 at EOF, which is expected

# field <key>: set REPLY to the string value of <key>; return 1 if the key is absent
field() {
    local re="\"$1\"[[:space:]]*:[[:space:]]*\"([^\"]*)\""
    REPLY=""
    [[ $input =~ $re ]] || return 1
    REPLY="${BASH_REMATCH[1]}"
}

field hook_event_name; EVENT=$REPLY
field session_id; SESSION=$REPLY
[ -z "$SESSION" ] && exit 0
# Session id becomes a path (and rm -rf target): accept only a plain id (UUIDs are)
case "$SESSION" in *[!A-Za-z0-9_-]*) exit 0 ;; esac

# Same base as statusline.sh: $TMPDIR; getconf only runs if it is unset (no exec otherwise)
TMP_BASE="${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}"; TMP_BASE="${TMP_BASE%/}"
STATE_DIR="$TMP_BASE/claude-subagents/${SESSION}"

# remove_state <path>: rm -rf only when the path exists (saves an exec otherwise)
remove_state() { if [ -e "$1" ] || [ -L "$1" ]; then rm -rf "$1"; fi; }

case "$EVENT" in
    SubagentStart)
        field agent_id; AGENT_ID=$REPLY
        field agent_type && AGENT_TYPE=$REPLY || AGENT_TYPE="agent"
        case "$AGENT_ID" in ''|.|..|*/*) exit 0 ;; esac
        [ -d "$STATE_DIR" ] || mkdir -p "$STATE_DIR"
        printf '%s\n' "$AGENT_TYPE" > "${STATE_DIR}/${AGENT_ID}"
        ;;
    SubagentStop)
        field agent_id; AGENT_ID=$REPLY
        case "$AGENT_ID" in ''|.|..|*/*) exit 0 ;; esac
        remove_state "${STATE_DIR}/${AGENT_ID}"
        ;;
    SessionStart)
        # Fresh start / resume / clear: no subagents are running, so reset.
        # A "compact" source can fire mid-session while subagents ARE running,
        # so leave the state untouched in that case.
        field source; SOURCE=$REPLY
        [ "$SOURCE" != "compact" ] && remove_state "$STATE_DIR"
        ;;
    SessionEnd)
        remove_state "$STATE_DIR"
        ;;
esac
exit 0
