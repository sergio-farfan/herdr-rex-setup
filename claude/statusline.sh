#!/bin/bash
# ==============================================================================
#  Title        : Claude Code status line
#  File         : ~/.claude/statusline.sh
#  Description  : Up to three rows of at most 80 columns: folder, Herdr id and agents,
#                 Rex pane, host, model and advisor, effort; context bar, cache, clock,
#                 code changes; git, agent, subagents; then the daily quote.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Created      : 2026-03-17
#  Updated      : 2026-12-27
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : bash 3.2+  |  jq  |  git
# ==============================================================================
# Claude Code Status Line — up to three rows, each at most 80 columns
# Row 1: cwd │ Herdr id · agents │ Host │ Model +Advisor │ Effort
# Row 2: Context bar % (┃ = auto-compact point) · cache │ UTC clock │ Code changes │ Vim mode
# Row 3: Git branch+status │ Agent │ Subagents (only when there is something to show)
# Bottom: Daily Encouragement (Daisaku Ikeda, sokaglobal.org), up to 5 rows, dim italic,
#         ending with its reference (NHR, WND, ...), then a clickable link to the day's page
# A segment that does not fit moves to the next row, right after that row's first segment
# (see "Layout" at the end). Names are cut to a share of the row width.
# Privacy mode (screen sharing): touch ~/.claude/statusline.private, or launch with
# CLAUDE_STATUSLINE_PRIVATE=1. Hides folder, host, branch name, Herdr terminal id, Rex pane id, --agent name and subagent type names.
# Mirrors the shell PROMPT: %F{green}%/ (branch+status)

# ── Extract fields with fallbacks, in a single jq pass ─────────
# One jq process reads stdin instead of one per field. Every value is first turned
# into ONE string (s: arrays/objects/numbers become JSON text; @sh would split an
# array into several shell words), then single-quoted by @sh, so eval is safe for
# any content (spaces, quotes, newlines). The program
# sits in a single-quoted variable, not inline in "$(...)": bash 3.2 mangles
# some characters (e.g. {1,2}) in a single-quoted string inside a quoted $(...).
STATUS_JQ='
    def s: if type == "string" then . else tojson end;
    # Model label, derived from display_name (see comment below the eval)
    def model_label:
        (.model.display_name // "Unknown" | tostring) as $m
        | if ($m | test("^claude\\s"; "i")) then
              $m | sub("^[Cc]laude\\s+"; "") | sub("\\s*\\([^)]*\\)$"; "")
          elif ($m | test("^claude-")) then
              ($m[7:] | split("-")) as $p
              | (reduce $p[1:][] as $c ({v: [], stop: false};
                    if .stop or ($c | test("^[0-9][0-9]?$") | not) then .stop = true
                    else .v += [$c] end) | .v | join(".")) as $ver
              | ($p[0] // "") as $fam
              # The baseline only strips "claude-<[a-z]*>-" for a lowercase family
              | (if ($fam | test("^[a-z]*$")) then $ver else "" end) as $ver
              | ($fam[0:1] | ascii_upcase) + ($fam[1:] | ascii_downcase)
                + (if $ver == "" then "" else " " + $ver end)
          else $m end;
    @sh "MODEL_LABEL=\((try model_label catch (try (.model.display_name // "Unknown" | tostring) catch "Unknown")) | s)",
    @sh "MODEL_ID=\(((.model | objects | .id) // "") | s)",
    @sh "CTX_SIZE=\((.context_window.context_window_size // 0 | try floor catch 0) | s)",
    @sh "PC_OBSERVED=\(((.prompt_cache | objects | .caching_observed) // false) | s)",
    @sh "PC_WARM=\(((.prompt_cache | objects | .warm) // false) | s)",
    @sh "PC_EXPIRES=\(((.prompt_cache | objects | .expires_at) // "" | if type == "number" then floor else . end) | s)",
    @sh "PCT=\((.context_window.used_percentage // 0 | try floor catch 0) | s)",
    @sh "COST=\((.cost.total_cost_usd // 0) | s)",
    @sh "LINES_ADDED=\((.cost.total_lines_added // 0) | s)",
    @sh "LINES_REMOVED=\((.cost.total_lines_removed // 0) | s)",
    @sh "VIM_MODE=\((.vim.mode // "") | s)",
    @sh "AGENT=\((.agent.name // "") | s)",
    @sh "EFFORT=\((.effort.level // "") | s)",
    @sh "TRANSCRIPT=\((.transcript_path // "") | s)",
    @sh "CWD=\((.workspace.current_dir // .cwd // "") | s)",
    @sh "PROJECT_DIR=\((.workspace.project_dir // .workspace.current_dir // .cwd // "") | s)",
    @sh "SESSION_ID=\((.session_id // "") | s)",
    @sh "UTC_NOW=\(now | strftime("%H:%M") | s)",
    @sh "TODAY=\(now | strflocaltime("%Y-%m-%d") | s)",
    @sh "NOW_EPOCH=\(now | floor | s)"
'
eval "$(jq -r "$STATUS_JQ")"
# Malformed input makes jq print nothing: keep the arithmetic below valid.
# (MODEL_LABEL uses = not :=, so a genuinely empty label stays empty.)
: "${MODEL_LABEL=Unknown}" "${CTX_SIZE:=0}" "${PCT:=0}" "${COST:=0}" "${LINES_ADDED:=0}" "${LINES_REMOVED:=0}"
: "${UTC_NOW:=$(date -u +%H:%M)}"
case "$NOW_EPOCH" in ''|*[!0-9]*) NOW_EPOCH=$(date +%s) ;; esac
# Model label is computed in jq (no manual updates needed): from display_name.
# Handles "Claude Sonnet 4.6", "Claude Opus 5 (2)", "claude-haiku-4-5-20251001", etc.
#   human-readable: strip the "Claude " prefix and any trailing parenthetical
#   API ID: "claude-sonnet-4-6" → "Sonnet 4.6", "claude-opus-5-20251101" → "Opus 5"
[ "$CTX_SIZE" -ge 1000000 ] 2>/dev/null && MODEL_LABEL="${MODEL_LABEL} 1M"
HOST=${HOSTNAME%%.*}

# Character-based lengths below (${#x}, ${x:i:1}) need a working UTF-8 locale. Tested, not
# guessed from the name (a UTF-8 name that is not installed leaves bash counting bytes).
# Set only when needed; it reaches child commands only if LC_ALL was already exported.
_U8='é'; [ "${#_U8}" -eq 1 ] || LC_ALL=en_US.UTF-8

# ── Row width ──────────────────────────────────────────────────
# At most 80 columns (operator, 2026-12-01), or less in a narrow terminal: Claude Code
# needs the line 4 columns narrower than COLUMNS, plus twice statusLine.padding (2 in
# settings.json): code.claude.com/docs/en/statusline.md, "Size output to the terminal".
# bash 3.2 turns an empty or non-numeric COLUMNS into 0, hence the 0 case.
MAX_W=80
case "$COLUMNS" in ''|0|*[!0-9]*) ;; *) [ $((COLUMNS - 8)) -lt "$MAX_W" ] && MAX_W=$((COLUMNS - 8)) ;; esac
[ "$MAX_W" -lt 40 ] && MAX_W=40

# trunc TEXT MAX: TEXT cut to at most MAX columns with a trailing …, in REPLY. Every
# non-ASCII character counts as 2 columns: exact for CJK and emoji, merely early for
# accented letters, so a name can never make a row wider than planned.
trunc() {
    local s=$1 max=$2 out="" w=0 c cw i r=${1//[[:ascii:]]/}
    REPLY=$s
    [ $((${#s} + ${#r})) -le "$max" ] && return
    for ((i = 0; i < ${#s}; i++)); do
        c=${s:i:1}; cw=1; [[ $c == [[:ascii:]] ]] || cw=2
        [ $((w + cw + 1)) -gt "$max" ] && break
        out+=$c; w=$((w + cw))
    done
    REPLY="${out}…"
}

# Show only the last path component (e.g. ~/projects/Linux → Linux)
if [ "$CWD" = "$HOME" ]; then
    DIR_NAME="~"
else
    DIR_NAME="${CWD##*/}"
    [ -z "$DIR_NAME" ] && DIR_NAME="/"
fi
trunc "$DIR_NAME" $((MAX_W * 3 / 10)); DIR_NAME=$REPLY

# ── ANSI colors ────────────────────────────────────────────────
CYAN='\033[36m'; GREEN='\033[32m'; YELLOW='\033[33m'; RED='\033[31m'
BLUE='\033[34m'; MAGENTA='\033[35m'; DIM='\033[2m'; BOLD='\033[1m'
RESET='\033[0m'; ITALIC='\033[3m'

# Segments, filled in below and arranged into rows by the layout at the end
S_HC=""; S_REX=""; S_HOST=""; S_MODEL=""; S_EFFORT=""; S_CTX=""; S_CLOCK=""
S_DIFF=""; S_VIM=""; S_GIT=""; S_AGENT=""; S_SUBS=""

# ── Privacy mode ───────────────────────────────────────────────
# On when the flag file exists (toggle mid-session, no restart) or the env var is set
# at launch. Folder, host, branch name and Herdr id can carry private or device names.
PRIVATE=false
case "$CLAUDE_STATUSLINE_PRIVATE" in 1|[Tt][Rr][Uu][Ee]|[Oo][Nn]|[Yy][Ee][Ss]) PRIVATE=true ;; esac
[ -e "$HOME/.claude/statusline.private" ] && PRIVATE=true
if [ "$PRIVATE" = true ]; then
    FIRST_SEG="${RED}${BOLD}PRIVATE${RESET}"
else
    FIRST_SEG="${GREEN}${DIR_NAME}${RESET}"
    trunc "$HOST" 20
    S_HOST="${BLUE}${REPLY}${RESET}"
fi

# ── Caches ─────────────────────────────────────────────────────
# Where security software checks every program start, one costs 25-50 ms, and this script
# runs in every open session. So whatever changes slowly is kept in a file and read back
# with builtins.
TMP_BASE="${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}"; TMP_BASE="${TMP_BASE%/}"
CACHE_DIR="$TMP_BASE/claude-statusline-cache"
GIT_MAX_AGE=15; HC_MAX_AGE=60; ULTRA_MAX_AGE=30; SETTINGS_MAX_AGE=600
[ -d "$CACHE_DIR" ] || mkdir -p "$CACHE_DIR" 2>/dev/null

# Model id as modelSettings keys it: no [1m] suffix, no -YYYYMMDD date suffix
MID_NORM=${MODEL_ID%\[1m\]}
[[ $MID_NORM =~ ^(.+)-[0-9]{8}$ ]] && MID_NORM=${BASH_REMATCH[1]}

# ── Settings, read once: advisor model + ultracode baseline ────
# Claude Code precedence (later wins): user < project < project-local < managed.
# Each file is loaded raw and parsed per file, so a corrupt one is skipped and
# later files still win. (Not `last // empty`: // treats false as missing.)
SETTINGS_JQ='
    def adv_label: ltrimstr("claude-") | split("-") as $p | ($p[0] // "") as $f
        | (reduce $p[1:][] as $c ({v: [], stop: false};
              if .stop or ($c | test("^[0-9][0-9]?$") | not) then .stop = true
              else .v += [$c] end) | .v | join(".")) as $ver
        | ($f[0:1] | ascii_upcase) + ($f[1:] | ascii_downcase)
          + (if $ver == "" then "" else " " + $ver end);
    map(try fromjson catch null | objects) as $c
    | ([$c[] | select(has("advisorModel")) | .advisorModel] | .[-1]) as $a
    | ([$c[] | select(has("ultracode")) | .ultracode == true] | .[-1]) as $u
    # Auto-compact window: within a file modelSettings.<model> (exact id, then normalised)
    # beats the top-level key
    | ([$c[] | ((try ((.modelSettings[$raw] // .modelSettings[$mid]).autoCompactWindow) catch null) // .autoCompactWindow?) | select(. != null)] | .[-1]) as $w
    | ([$c[] | select(has("autoCompactEnabled")) | .autoCompactEnabled == false] | .[-1]) as $off
    | @sh "ADVISOR=\(if ($a | type) == "string" and (($a | ascii_downcase) | IN("", "off", "none", "false") | not) then (try ($a | adv_label) catch "") else "" end)",
      @sh "ULTRA_BASE=\($u | tostring)",
      @sh "ACW_SET=\(if ($w | type) == "number" then ($w | floor | tostring) elif $w == "auto" then "auto" else "" end)",
      @sh "AC_OFF=\($off | tostring)"
'
ADVISOR=""; ULTRA_BASE=""; ACW_SET=""; AC_OFF=""
SF_ARGS=(); SF_VARS=""; SF_N=0
for SF in "$HOME/.claude/settings.json" \
          "${PROJECT_DIR:+$PROJECT_DIR/.claude/settings.json}" \
          "${PROJECT_DIR:+$PROJECT_DIR/.claude/settings.local.json}" \
          "/Library/Application Support/ClaudeCode/managed-settings.json"; do
    [ -n "$SF" ] && [ -f "$SF" ] && [ -r "$SF" ] || continue
    SF_ARGS+=(--rawfile "s$SF_N" "$SF")
    SF_VARS="${SF_VARS:+$SF_VARS,}\$s$SF_N"
    SF_N=$((SF_N + 1))
done
# Parsed again when a settings file is not older than the cache (same second counts as
# changed), when the set of files differs, or after SETTINGS_MAX_AGE (a restored backup
# keeps its old date). Replaced by mv: another session may be reading it.
SET_KEY="${PROJECT_DIR}|${MODEL_ID}"; SET_KEY=${SET_KEY//\%/%25}; SET_KEY=${SET_KEY//\//%2F}
SET_CACHE="${CACHE_DIR}/settings-${SET_KEY}"; SET_FRESH=false
if [ "${#SET_KEY}" -le 200 ] && [ -f "$SET_CACHE" ]; then
    SC_TS=""; SC_N=""
    . "$SET_CACHE"
    case "$SC_TS" in ''|*[!0-9]*) ;; *) [ $((NOW_EPOCH - 10#$SC_TS)) -le "$SETTINGS_MAX_AGE" ] && [ "$SC_N" = "$SF_N" ] && SET_FRESH=true ;; esac
    for ((i = 1; i < ${#SF_ARGS[@]}; i += 3)); do
        [ "$SET_CACHE" -nt "${SF_ARGS[i + 1]}" ] || SET_FRESH=false
    done
fi
if [ "$SF_N" -gt 0 ] && [ "$SET_FRESH" = false ]; then
    ADVISOR=""; ULTRA_BASE=""; ACW_SET=""; AC_OFF=""
    SET_NEW=$(jq -rn --arg raw "$MODEL_ID" --arg mid "$MID_NORM" "${SF_ARGS[@]}" "[${SF_VARS}] | $SETTINGS_JQ" 2>/dev/null)
    eval "$SET_NEW"
    [ -n "$SET_NEW" ] && [ "${#SET_KEY}" -le 200 ] \
        && printf '%s\nSC_TS=%s\nSC_N=%s\n' "$SET_NEW" "$NOW_EPOCH" "$SF_N" > "${SET_CACHE}.$$" 2>/dev/null \
        && mv -f "${SET_CACHE}.$$" "$SET_CACHE" 2>/dev/null
fi

# ── Advisor marker: the CONFIGURED advisor, next to the model ──
# The status line JSON has no advisor field, so this reflects advisorModel, not
# proof that the advisor is attached. Not visible here: a --advisor launch flag,
# an API-refused pairing, Fable usage-credit consent, Remote Control picks,
# an availableModels allowlist (unset here) or third-party-provider sessions.
# Hidden when the advisor cannot run (code.claude.com/docs/en/advisor.md,
# env-vars.md): the tool is disabled, or feature-flag fetching is off.
case "$CLAUDE_CODE_DISABLE_ADVISOR_TOOL" in 1|true) ADVISOR="" ;; esac
case "$DISABLE_GROWTHBOOK" in 1|true) ADVISOR="" ;; esac
case "$DO_NOT_TRACK" in 1|true) ADVISOR="" ;; esac
[ -n "${DISABLE_TELEMETRY}${CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC}" ] && ADVISOR=""
ADV_SEG=""
if [ -n "$ADVISOR" ]; then
    # Family-level pairing check only (the advisor must rank at or above the main
    # model); the version-specific rows of the pairing table are left to Claude Code.
    case "$MODEL_LABEL" in Haiku*) M_RANK=1 ;; Sonnet*) M_RANK=2 ;; Opus*) M_RANK=3 ;; Fable*) M_RANK=4 ;; *) M_RANK=0 ;; esac
    case "$ADVISOR" in Haiku*) A_RANK=1 ;; Sonnet*) A_RANK=2 ;; Opus*) A_RANK=3 ;; Fable*) A_RANK=4 ;; *) A_RANK=0 ;; esac
    if [ "$M_RANK" -gt 0 ] && [ "$A_RANK" -gt 0 ] && [ "$A_RANK" -lt "$M_RANK" ]; then
        ADV_SEG=" ${YELLOW}+${ADVISOR}!${RESET}"   # ranks below the main model: not attached
    else
        ADV_SEG=" ${DIM}+${ADVISOR}${RESET}"
    fi
fi

# ── Model + advisor ────────────────────────────────────────────
trunc "$MODEL_LABEL" 30   # e.g. a Bedrock inference-profile ARN as display_name
S_MODEL="${CYAN}${BOLD}${REPLY}${RESET}${ADV_SEG}"

# ── Reasoning effort level (absent for models without effort param) ─
# Ultracode is not a distinct level: .effort.level reports its underlying "xhigh"
# (code.claude.com/docs/en/statusline.md, effort.level). It can be switched by
# /effort (writes a local-command-stdout record), by the /model picker, /config or the
# "ultracode" setting (write nothing), and it does not survive --resume. The harness
# itself appends an attachment record on the first user turn after every switch,
# "attachment":{"type":"ultra_effort_enter",...} / "ultra_effort_exit", so the truth is
# the LAST of {/effort stdout, enter, exit} written since this process started.
# grep only pre-filters candidate lines on unescaped JSON keys; jq then parses the
# record, so quoted copies in tool results, nested keys or truncation cannot fool it.
if [ "$EFFORT" = "xhigh" ]; then
    # Baseline: the "ultracode" setting (ULTRA_BASE, read with the settings above,
    # same precedence). Only JSON true counts.
    ULTRA=false
    case "$ULTRA_BASE" in true) ULTRA=true ;; esac
    # The search reads the whole transcript, so its answer is kept for ULTRA_MAX_AGE
    UL_CACHE="${CACHE_DIR}/ultra-${SESSION_ID//[!A-Za-z0-9_.-]/_}"; UL_FRESH=false
    if [ -n "$SESSION_ID" ] && [ -f "$UL_CACHE" ]; then
        UL_TS=""; UL_STATE=""
        IFS='|' read -r UL_TS UL_STATE < "$UL_CACHE"
        case "$UL_TS|$UL_STATE" in
            *[!0-9]*\|*|\|*) ;;
            *\|true|*\|false) [ $((NOW_EPOCH - 10#$UL_TS)) -le "$ULTRA_MAX_AGE" ] && { UL_FRESH=true; ULTRA=$UL_STATE; } ;;
        esac
    fi
    if [ "$UL_FRESH" = false ] && [ -f "$TRANSCRIPT" ]; then
        MARK_SET='"content":"<local-command-stdout>Set effort level to '
        MARK_ATT='"attachment":[{]"type":"ultra_effort_'
        # Last two candidate records, each parsed on its own; the last valid one wins
        # (a torn or corrupt line is skipped).
        EVENT_JQ='
            def word: .message.content | ltrimstr("<local-command-stdout>Set effort level to ") | split(" ")[0] | split("<")[0];
            fromjson? | try (
                (if .attachment.type == "ultra_effort_enter" then "on"
                 elif .attachment.type == "ultra_effort_exit" then "off"
                 elif (.message.content | type) == "string"
                      and (.message.content | startswith("<local-command-stdout>Set effort level to "))
                      then (if (word | ascii_downcase) == "ultracode" then "on" else "off" end)
                 else empty end)
                + " " + (try (.timestamp[0:19] + "Z" | fromdateiso8601 | tostring) catch ""))'
        EVENT=$(LC_ALL=C grep -a -E -- "${MARK_SET}[A-Za-z]+|${MARK_ATT}(enter|exit)" "$TRANSCRIPT" 2>/dev/null | tail -2 | jq -R -r "$EVENT_JQ" 2>/dev/null | tail -1)
        if [ -n "$EVENT" ]; then
            STATE=${EVENT%% *}      # on | off
            EPOCH=${EVENT#* }       # record time as epoch seconds, or empty
            # Ultracode is session-only: ignore a record older than this process
            # (--resume/--continue). startedAt (epoch ms) comes from the live-process
            # file ~/.claude/sessions/<pid>.json for this session id; newest start wins.
            STALE=false
            START_MS=""
            # Newest start wins; an unreadable session file just skips the staleness check.
            SJ_LIST=$(LC_ALL=C grep -l -F -- "\"sessionId\":\"${SESSION_ID}\"" "$HOME"/.claude/sessions/*.json 2>/dev/null)
            if [ -n "$SJ_LIST" ]; then
                set -f; IFS=$'\n'; SJ_FILES=($SJ_LIST); unset IFS; set +f
                START_MS=$(jq -n '[inputs | .startedAt? | tonumber? | floor] | max // empty' "${SJ_FILES[@]}" 2>/dev/null)
                case "$START_MS" in ''|*[!0-9]*) START_MS="" ;; esac
            fi
            if [ -n "$START_MS" ] && [ -n "$EPOCH" ]; then
                case "$EPOCH" in *[!0-9]*) EPOCH="" ;; esac
                [ -n "$EPOCH" ] && [ "$EPOCH" -lt $((START_MS / 1000)) ] && STALE=true
            fi
            if [ "$STALE" = false ]; then
                if [ "$STATE" = on ]; then ULTRA=true; else ULTRA=false; fi
            fi
        fi
    fi
    [ "$UL_FRESH" = false ] && [ -n "$SESSION_ID" ] && echo "${NOW_EPOCH}|${ULTRA}" > "$UL_CACHE" 2>/dev/null
    [ "$ULTRA" = true ] && EFFORT="ultracode"
fi
if [ -n "$EFFORT" ]; then
    case "$EFFORT" in
        low)       EFFORT_COLOR="$DIM" ;;
        medium)    EFFORT_COLOR="$GREEN" ;;
        high)      EFFORT_COLOR="$YELLOW" ;;
        xhigh)     EFFORT_COLOR="$MAGENTA" ;;
        ultracode) EFFORT_COLOR="${MAGENTA}${BOLD}" ;;
        max)       EFFORT_COLOR="$RED" ;;
        *)         EFFORT_COLOR="$CYAN" ;;
    esac
    S_EFFORT="${EFFORT_COLOR}⚡${EFFORT}${RESET}"
fi

# ── Auto-compaction point (marker on the context bar) ─────────
# code.claude.com/docs/en/model-config.md, "Default auto-compact thresholds": models
# with a native 1M window compact at about 967K tokens; others at the context limit
# (no marker then). Window precedence: CLAUDE_CODE_AUTO_COMPACT_WINDOW > --autocompact
# (not visible to this script) > modelSettings.<model>.autoCompactWindow > autoCompactWindow.
# CLAUDE_AUTOCOMPACT_PCT_OVERRIDE (1-100) only lowers it. No marker while auto-compaction
# is off (DISABLE_AUTO_COMPACT, DISABLE_COMPACT, autoCompactEnabled: false).
# used_percentage is measured against the full window, so the marker shows where on
# that scale compaction will run. MARK_CUSTOM: a non-default point, also printed as ⇥N%.
MARK_PCT=""; MARK_CUSTOM=false
AC_DISABLED=false
case "$DISABLE_AUTO_COMPACT" in 1|true) AC_DISABLED=true ;; esac
case "$DISABLE_COMPACT" in 1|true) AC_DISABLED=true ;; esac
[ "$AC_OFF" = true ] && AC_DISABLED=true
case "$CTX_SIZE" in ''|*[!0-9]*) CTX_SIZE=0 ;; esac
if [ "$AC_DISABLED" = false ] && [ "$CTX_SIZE" -gt 0 ]; then
    CUSTOM_WIN=""
    if [ -n "$CLAUDE_CODE_AUTO_COMPACT_WINDOW" ]; then
        # Plain count or k/M suffix; clamped to 100k..1M as Claude Code does; junk is ignored.
        # ENVIRON, not -v: awk would interpret backslash escapes in a -v value.
        CUSTOM_WIN=$(awk 'BEGIN { v = ENVIRON["CLAUDE_CODE_AUTO_COMPACT_WINDOW"]
            if (v ~ /^[0-9]+(\.[0-9]+)?[kKmM]?$/) {
                n = v + 0; s = substr(v, length(v))
                if (s == "k" || s == "K") n *= 1000; else if (s == "m" || s == "M") n *= 1000000
                n = int(n); if (n < 100000) n = 100000; if (n > 1000000) n = 1000000
                print n
            } }')
    fi
    if [ -z "$CUSTOM_WIN" ]; then
        case "$ACW_SET" in
            ''|auto|*[!0-9]*) ;;
            *) CUSTOM_WIN=$ACW_SET; [ "$CUSTOM_WIN" -lt 100000 ] && CUSTOM_WIN=100000 ;;
        esac
    fi
    [ -n "$CUSTOM_WIN" ] && [ "$CUSTOM_WIN" -gt "$CTX_SIZE" ] && CUSTOM_WIN=$CTX_SIZE
    if [ -n "$CUSTOM_WIN" ]; then
        ACW=$CUSTOM_WIN; MARK_CUSTOM=true
    else
        # About 967K only for models with a NATIVE 1M window (model-config.md list);
        # Opus/Sonnet 4.6 [1m] and unrecognised gateway ids compact at the limit.
        ACW=$CTX_SIZE
        if [ "$CTX_SIZE" -ge 1000000 ]; then
            case "$MID_NORM" in
                claude-fable-*|claude-sonnet-[5-9]*|claude-haiku-5-[5-9]*|claude-haiku-[6-9]*|claude-opus-4-[7-9]*|claude-opus-[5-9]*)
                    ACW=967000 ;;
            esac
        fi
    fi
    # Percent override: a percentage of the auto-compact window that can only lower the
    # point, and only in sessions that already compact before the context limit.
    ACP=$CLAUDE_AUTOCOMPACT_PCT_OVERRIDE
    case "$ACP" in
        ''|*[!0-9]*) ;;
        *) ACP=$((10#$ACP))
           if [ "$ACP" -ge 1 ] && [ "$ACP" -le 100 ] && [ "$ACW" -lt "$CTX_SIZE" ]; then
               ACP_CAND=$(( ${CUSTOM_WIN:-$CTX_SIZE} * ACP / 100 ))
               [ "$ACP_CAND" -lt "$ACW" ] && { ACW=$ACP_CAND; MARK_CUSTOM=true; }
           fi ;;
    esac
    [ "$ACW" -lt "$CTX_SIZE" ] && MARK_PCT=$((ACW * 100 / CTX_SIZE))
    [ "$MARK_PCT" = 0 ] && MARK_PCT=""
fi

# ── Context progress bar (10 cells) ────────────────────────────
# Colour by how close context is to the compaction point (or to the limit without one).
BAR_WIDTH=10
REL=$PCT
[ -n "$MARK_PCT" ] && REL=$((PCT * 100 / MARK_PCT))
if [ "$REL" -ge 90 ]; then BAR_COLOR="$RED"
elif [ "$REL" -ge 70 ]; then BAR_COLOR="$YELLOW"
else BAR_COLOR="$GREEN"; fi

FILLED=$((PCT * BAR_WIDTH / 100))
[ "$FILLED" -gt "$BAR_WIDTH" ] && FILLED=$BAR_WIDTH
MARK_CELL=-1
if [ -n "$MARK_PCT" ]; then
    MARK_CELL=$((MARK_PCT * BAR_WIDTH / 100))
    [ "$MARK_CELL" -ge "$BAR_WIDTH" ] && MARK_CELL=$((BAR_WIDTH - 1))
fi
BAR=""
for ((i = 0; i < BAR_WIDTH; i++)); do
    if [ "$i" -eq "$MARK_CELL" ]; then BAR="${BAR}${RESET}${YELLOW}┃${RESET}${BAR_COLOR}"
    elif [ "$i" -lt "$FILLED" ]; then BAR="${BAR}█"
    else BAR="${BAR}░"; fi
done

S_CTX="${BAR_COLOR}${BAR}${RESET} ${PCT}%"
[ "$MARK_CUSTOM" = true ] && [ -n "$MARK_PCT" ] && S_CTX="${S_CTX}${DIM}⇥${MARK_PCT}%${RESET}"

# ── Prompt cache (prompt_cache object, Claude Code v2.1.251+) ──
# Shown once a response reported cache tokens. Warm: minutes left on the TTL (Claude Code
# re-runs the script at expires_at; refreshInterval keeps the count moving). Cold: the
# next prompt re-reads the whole context at the uncached rate.
if [ "$PC_OBSERVED" = true ]; then
    case "$PC_EXPIRES" in ''|*[!0-9]*) PC_EXPIRES="" ;; esac
    if [ "$PC_WARM" = true ] && [ -n "$PC_EXPIRES" ]; then
        PC_LEFT=$((10#$PC_EXPIRES - NOW_EPOCH))
        if [ "$PC_LEFT" -ge 60 ]; then PC_SEG="${DIM}cache $(( (PC_LEFT + 59) / 60 ))m${RESET}"
        elif [ "$PC_LEFT" -gt 0 ]; then PC_SEG="${YELLOW}cache <1m${RESET}"
        else PC_SEG="${YELLOW}cache cold${RESET}"; fi
    elif [ "$PC_WARM" = true ]; then PC_SEG="${DIM}cache warm${RESET}"
    else PC_SEG="${YELLOW}cache cold${RESET}"; fi
    S_CTX="${S_CTX} ${DIM}·${RESET} ${PC_SEG}"
fi

# ── Format cost (disabled; uncomment both lines to show it again) ──
# COST is still extracted by the jq pass above, so nothing else needs changing.
# printf -v COST_FMT '$%.2f' "$COST"
# S_DIFF="${COST_FMT}${S_DIFF:+ $S_DIFF}"   # after the code-changes block

# ── UTC clock ──────────────────────────────────────────────────
# Kept current while idle by statusLine.refreshInterval in settings.json
# (event-driven updates alone go quiet when the session is idle).
S_CLOCK="${UTC_NOW} ${DIM}UTC${RESET}"

# ── Git branch + status (cached 5s, per-repo) ──────────────────
# Under $TMPDIR (macOS per-user temp dir, global scratch rule 2026-11-21), not /tmp;
# falls back to getconf DARWIN_USER_TEMP_DIR (the same folder) if TMPDIR is unset

# find_repo: GIT_DIR and GIT_TOPLEVEL of the current folder, by looking for .git upwards.
# A worktree's .git is a file, "gitdir: <path>".
find_repo() {
    local d g
    cd -P . 2>/dev/null; d=$PWD
    while [ -n "$d" ]; do
        if [ -d "$d/.git" ]; then GIT_DIR="$d/.git"; GIT_TOPLEVEL=$d; return 0
        elif [ -f "$d/.git" ]; then
            IFS= read -r g < "$d/.git"; g=${g#gitdir: }
            case "$g" in /*) ;; *) g="$d/$g" ;; esac
            GIT_DIR=$g; GIT_TOPLEVEL=$d; return 0
        fi
        d=${d%/*}
    done
    return 1
}
if find_repo; then
    # Path as the key, encoded injectively (% first, then /): no shasum (a Perl script) per run
    CACHE_KEY=${GIT_TOPLEVEL//\%/%25}
    CACHE_KEY=${CACHE_KEY//\//%2F}
    # Very deep paths would exceed the file-name limit: fall back to a checksum
    if [ "${#CACHE_KEY}" -gt 200 ]; then
        CK=$(printf '%s' "$GIT_TOPLEVEL" | cksum)
        CACHE_KEY="long-${CK// /-}"
    fi
    CACHE_FILE="${CACHE_DIR}/${CACHE_KEY}"

    # First cache field is the epoch it was written: no stat/date needed for the age check
    cache_stale=true
    if [ -f "$CACHE_FILE" ]; then
        IFS='|' read -r C_TS BRANCH STAGED MODIFIED UNTRACKED STASHES AHEAD BEHIND OP < "$CACHE_FILE"
        case "$C_TS" in
            ''|*[!0-9]*) ;;
            *) [ $((NOW_EPOCH - 10#$C_TS)) -le "$GIT_MAX_AGE" ] && cache_stale=false ;;
        esac
    fi

    if [ "$cache_stale" = true ]; then
        # One status call replaces branch/rev-parse/diff/ls-files/stash/rev-list.
        # --no-optional-locks: never take index.lock or rewrite the index, so this
        # background call cannot make a concurrent `git commit` fail.
        # Output: EPOCH|BRANCH|STAGED|MODIFIED|UNTRACKED|STASHES|AHEAD|BEHIND
        # Detached HEAD: short SHA prefixed with @
        GIT_ST=$(git --no-optional-locks status --porcelain=v2 --branch --show-stash -uall 2>/dev/null | awk '
            /^# branch.oid /  { oid = $3 }
            /^# branch.head / { head = $3 }
            /^# branch.ab /   { a = $3; b = $4; sub(/^\+/, "", a); sub(/^-/, "", b); ahead = a; behind = b }
            /^# stash /       { stash = $3 }
            /^[12u] /         { if (substr($2, 1, 1) != ".") staged++; if (substr($2, 2, 1) != "." && $3 != "S..U") modified++ }
            /^\? /            { untracked++ }
            END {
                srand(); t = srand()    # epoch when status finished (BSD awk)
                br = head
                if (head == "(detached)") br = "@" substr(oid, 1, 7)
                printf "%d|%s|%d|%d|%d|%d|%d|%d", t, br, staged, modified, untracked, stash, ahead, behind
            }')

        # In-progress operation (loud — easy to forget you're mid-op)
        OP=""
        if [ -f "${GIT_DIR}/MERGE_HEAD" ]; then OP="MERGING"
        elif [ -d "${GIT_DIR}/rebase-merge" ] || [ -d "${GIT_DIR}/rebase-apply" ]; then OP="REBASING"
        elif [ -f "${GIT_DIR}/CHERRY_PICK_HEAD" ]; then OP="CHERRY-PICK"
        elif [ -f "${GIT_DIR}/REVERT_HEAD" ]; then OP="REVERTING"
        elif [ -f "${GIT_DIR}/BISECT_LOG" ]; then OP="BISECTING"
        fi

        echo "${GIT_ST}|${OP}" > "$CACHE_FILE" 2>/dev/null
        IFS='|' read -r C_TS BRANCH STAGED MODIFIED UNTRACKED STASHES AHEAD BEHIND OP < "$CACHE_FILE"
    fi

    if [ -n "$BRANCH" ]; then
        GIT_STATUS=""
        [ "$STAGED" -gt 0 ] 2>/dev/null && GIT_STATUS="${GREEN}●${STAGED}${RESET}"
        [ "$MODIFIED" -gt 0 ] 2>/dev/null && GIT_STATUS="${GIT_STATUS}${YELLOW}✱${MODIFIED}${RESET}"
        [ "$UNTRACKED" -gt 0 ] 2>/dev/null && GIT_STATUS="${GIT_STATUS}${RED}…${UNTRACKED}${RESET}"
        [ "$STASHES" -gt 0 ] 2>/dev/null && GIT_STATUS="${GIT_STATUS}${CYAN}⚑${STASHES}${RESET}"

        TRACKING=""
        [ "$AHEAD" -gt 0 ] 2>/dev/null && TRACKING="${GREEN}↑${AHEAD}${RESET}"
        [ "$BEHIND" -gt 0 ] 2>/dev/null && TRACKING="${TRACKING}${RED}↓${BEHIND}${RESET}"

        OP_TAG=""
        [ -n "$OP" ] && OP_TAG=" ${RED}${BOLD}[${OP}]${RESET}"

        BRANCH_SHOW=$BRANCH
        [ "$PRIVATE" = true ] && BRANCH_SHOW="•••"
        trunc "$BRANCH_SHOW" $((MAX_W * 4 / 10)); BRANCH_SHOW=$REPLY
        S_GIT="${MAGENTA}🌿${BRANCH_SHOW}${RESET}${OP_TAG}"
        [ -n "${TRACKING}${GIT_STATUS}" ] && S_GIT="${S_GIT} ${TRACKING}${GIT_STATUS}"
    fi
fi

# ── Code changes ───────────────────────────────────────────────
if [ "$LINES_ADDED" -gt 0 ] || [ "$LINES_REMOVED" -gt 0 ]; then
    S_DIFF="${GREEN}+${LINES_ADDED}${RESET} ${RED}-${LINES_REMOVED}${RESET}"
fi

# ── Vim mode ───────────────────────────────────────────────────
if [ -n "$VIM_MODE" ]; then
    if [ "$VIM_MODE" = "NORMAL" ]; then
        S_VIM="${BLUE}${BOLD}◆N${RESET}"
    else
        S_VIM="${GREEN}${BOLD}◇I${RESET}"
    fi
fi

# ── Agent indicator ────────────────────────────────────────────
if [ -n "$AGENT" ]; then
    AGENT_SHOW=$AGENT
    [ "$PRIVATE" = true ] && AGENT_SHOW="•••"
    trunc "$AGENT_SHOW" $((MAX_W * 3 / 10)); AGENT_SHOW=$REPLY
    S_AGENT="🤖${CYAN}${AGENT_SHOW}${RESET}"
fi

# ── Running subagents ──────────────────────────────────────────
# State written by hooks/subagent-track.sh (SubagentStart/Stop hooks):
# one file per running subagent under $TMPDIR/claude-subagents/<session_id>/,
# each containing the agent type. Segment hidden when none are running.
SUB_DIR="$TMP_BASE/claude-subagents/${SESSION_ID}"
if [ -n "$SESSION_ID" ] && [ -d "$SUB_DIR" ]; then
    SUB_FILES=("$SUB_DIR"/*)
    if [ -e "${SUB_FILES[0]}" ]; then
        SUB_COUNT=${#SUB_FILES[@]}
        # Distinct agent types, deduplicated with counts: "Explore×2,general-purpose"
        SUB_TYPES=$(cat -- "${SUB_FILES[@]}" 2>/dev/null | sort | uniq -c | awk '{n=$1; $1=""; sub(/^ /,""); printf "%s%s", (NR>1?",":""), (n>1?$0"×"n:$0)}')
        [ "$PRIVATE" = true ] && SUB_TYPES=""   # custom agent type names can carry private names
        trunc "$SUB_TYPES" $((MAX_W / 2)); SUB_TYPES=$REPLY
        S_SUBS="${MAGENTA}${BOLD}⧉${SUB_COUNT}${RESET}${SUB_TYPES:+ ${DIM}${SUB_TYPES}${RESET}}"
    fi
fi

# ── Herdr terminal + live child count ──────────────────────────
# Shown only inside Herdr (HC_TERMINAL_ID set): this terminal's address and the
# number of live terminals whose parent is this one (omitted when 0). hc is wrapped
# in timeout 1 so a slow or dead core never hangs the status line; on any error
# only the terminal id is shown.
#
# The count is cached for CACHE_MAX_AGE seconds in $CACHE_DIR/herdr-kids-<id>
# ("EPOCH|COUNT"), so the refresh does not call hc on every render. When hc times out
# or fails, the last cached count (any age) is shown instead of dropping it.
# timeout -k 0.5 1: SIGKILL half a second after SIGTERM, for an hc that ignores TERM;
# </dev/null: hc never waits on the status line's stdin.
if [ -n "$HC_TERMINAL_ID" ]; then
    HC_CACHE="${CACHE_DIR}/herdr-kids-${HC_TERMINAL_ID//[!A-Za-z0-9_.-]/_}"
    HC_KIDS=""; HC_FRESH=false
    if [ -f "$HC_CACHE" ]; then
        IFS='|' read -r HC_TS HC_KIDS < "$HC_CACHE"
        case "$HC_TS" in
            ''|*[!0-9]*) HC_KIDS="" ;;
            *) [ $((NOW_EPOCH - 10#$HC_TS)) -le "$HC_MAX_AGE" ] && HC_FRESH=true ;;
        esac
    fi
    if [ "$HC_FRESH" != true ]; then
        HC_NEW=$(timeout -k 0.5 1 hc ls --json </dev/null 2>/dev/null | jq -r --arg me "$HC_TERMINAL_ID" \
            '[.terminals[]? | select(.parent == $me and .state == "live")] | length' 2>/dev/null)
        case "$HC_NEW" in
            ''|*[!0-9]*) ;;   # hc failed or timed out: keep the last cached count
            *) HC_KIDS=$HC_NEW
               echo "${NOW_EPOCH}|${HC_KIDS}" > "${HC_CACHE}.$$" 2>/dev/null \
                   && mv -f "${HC_CACHE}.$$" "$HC_CACHE" 2>/dev/null ;;
        esac
    fi
    trunc "$HC_TERMINAL_ID" 16
    if [ "$PRIVATE" = true ]; then HC_SEG="${CYAN}herdr${RESET}"; else HC_SEG="${CYAN}${REPLY}${RESET}"; fi
    case "$HC_KIDS" in
        ''|*[!0-9]*|0) ;;
        1) HC_SEG="${HC_SEG} ${DIM}·${RESET} 1 agent" ;;
        *) HC_SEG="${HC_SEG} ${DIM}·${RESET} ${HC_KIDS} agents" ;;
    esac
    # Second position, right after the folder name (2026-11-09, operator's choice)
    S_HC=$HC_SEG
fi

# ── Rex pane ───────────────────────────────────────────────────
# Shown only inside Rex (REX_BLOCK set, e.g. block:01a232da-047d-7a64-8871-f287ba0ebdc7):
# "rex" plus the last 8 hex digits of the pane id. The ids are UUIDv7, whose leading digits
# are a timestamp shared by panes opened close together, so the tail is the part that tells
# panes apart. Privacy mode shows "rex" alone. No rex call, so nothing to cache or time out.
if [ -n "$REX_BLOCK" ]; then
    REX_ID=${REX_BLOCK##*[!0-9A-Fa-f]}
    if [ "$PRIVATE" = true ] || [ ${#REX_ID} -lt 8 ]; then S_REX="${CYAN}rex${RESET}"
    else S_REX="${CYAN}rex ${REX_ID: -8}${RESET}"; fi
fi

# ── Ikeda one-liner (bottom rows) ──────────────────────────────
# A short Daisaku Ikeda line from ~/.claude/statusline-ikeda-quotes.tsv (quote TAB source TAB
# page URL, unused; 240 lines taken once from the Daily Encouragement pages, 2026-12-09).
# A new line every hour, picked by the hour number, so it stays put between refreshes.
# Off: touch ~/.claude/statusline.noquote
QROWS=()
QUOTE_MAX_ROWS=3      # quote plus reference usually fits 1-2 rows at 80 columns
QPOOL="$HOME/.claude/statusline-ikeda-quotes.tsv"
if [ ! -e "$HOME/.claude/statusline.noquote" ] && [ -s "$QPOOL" ]; then
    Q_TEXT=""; Q_SRC=""
    Q_HOUR=$((NOW_EPOCH / 3600)); Q_CACHE="${CACHE_DIR}/quote"; Q_AT=""
    [ -f "$Q_CACHE" ] && [ "$Q_CACHE" -nt "$QPOOL" ] && IFS=$'\t' read -r Q_AT Q_TEXT Q_SRC _ < "$Q_CACHE"
    if [ "$Q_AT" != "$Q_HOUR" ]; then
        Q_LINE=$(awk -v h="$Q_HOUR" 'NR==FNR{n++;next} FNR==(h*7919)%n+1{print;exit}' "$QPOOL" "$QPOOL" 2>/dev/null)
        IFS=$'\t' read -r Q_TEXT Q_SRC _ <<< "$Q_LINE"
        [ -n "$Q_TEXT" ] && printf '%s\t%s\n' "$Q_HOUR" "$Q_LINE" > "$Q_CACHE" 2>/dev/null
    fi
    if [ -n "$Q_TEXT" ]; then
        Q_TEXT="“${Q_TEXT}”"
        # qcols WORD: columns, typographic punctuation 1, other non-ASCII 2 (as trunc)
        qcols() { local r=${1//[[:ascii:]]/} t; for t in ’ ‘ “ ” — – …; do r=${r//$t/}; done; REPLY=$((${#1} + ${#r})); }
        # Reference from the page's source line, with the usual SGI short titles:
        # "From The New Human Revolution, Vol. 16, “Dialogue” chapter." -> "NHR, Vol. 16, “Dialogue” chapter"
        Q_REF=${Q_SRC//[[:cntrl:]]/ }
        Q_REF=${Q_REF#From }; Q_REF=${Q_REF#from }
        case "$Q_REF" in [Tt]he\ [0-9]*) Q_REF=${Q_REF#?he } ;; esac     # "the 2014 peace proposal"
        for pair in "New Human Revolution=NHR" "Human Revolution=HR" \
                    "Writings of Nichiren Daishonin=WND" "Record of the Orally Transmitted Teachings=OTT" \
                    "Lotus Sutra and Its Opening and Closing Sutras=LSOC" "Wisdom of the Lotus Sutra=WLS" \
                    "peace proposal=Peace Proposal"; do
            long=${pair%%=*}; short=${pair#*=}
            Q_REF=${Q_REF//The $long/$short}; Q_REF=${Q_REF//the $long/$short}; Q_REF=${Q_REF//$long/$short}
        done
        Q_REF=${Q_REF%.}
        Q_ATTR="— Daisaku Ikeda${Q_REF:+, $Q_REF}"
        # Kept as one unit when wrapping, so the reference never splits across rows
        Q_TEXT=${Q_TEXT//[[:cntrl:]]/ }       # the fetcher strips these too; a hand-edited cache may not
        set -f; Q_WORDS=($Q_TEXT); set +f     # split on whitespace, no globbing
        row=""; rw=0
        for w in "${Q_WORDS[@]}" "$Q_ATTR"; do
            qcols "$w"; ww=$REPLY
            # A word wider than a row (a URL, a sentence without spaces) is cut to fit
            if [ "$ww" -gt "$MAX_W" ]; then trunc "$w" "$MAX_W"; w=$REPLY; qcols "$w"; ww=$REPLY; fi
            if [ -z "$row" ]; then row=$w; rw=$ww
            elif [ $((rw + 1 + ww)) -le "$MAX_W" ]; then row="$row $w"; rw=$((rw + 1 + ww))
            else QROWS+=("$row"); row=$w; rw=$ww; fi
        done
        [ -n "$row" ] && QROWS+=("$row")
        if [ "${#QROWS[@]}" -gt "$QUOTE_MAX_ROWS" ]; then
            # Too long: keep QUOTE_MAX_ROWS rows, end the last with " … — Daisaku Ikeda"
            QROWS=("${QROWS[@]:0:$QUOTE_MAX_ROWS}")
            last=${QROWS[$((QUOTE_MAX_ROWS - 1))]}; tail=" … $Q_ATTR"
            qcols "$tail"; tw=$REPLY
            qcols "$last"
            while [ $((REPLY + tw)) -gt "$MAX_W" ] && [ "$last" != "${last% *}" ]; do
                last=${last% *}; qcols "$last"
            done
            QROWS[$((QUOTE_MAX_ROWS - 1))]="${last}${tail}"
        fi
    fi
fi

# ── Layout ─────────────────────────────────────────────────────
# Rows of at most MAX_W columns (set near the top).

# seg_width SEGMENT: display columns in REPLY. Colour codes are the literal \033[...m text
# the colour variables hold (printf %b turns them into escapes at the end). ASCII and the
# one-column glyphs this script draws count 1; anything else (⚡ 🌿 🤖, CJK in names) 2.
seg_width() {
    local s=$1 out="" r t
    while [[ $s == *'\033['* ]]; do out+=${s%%'\033['*}; s=${s#*'\033['}; s=${s#*m}; done
    out+=$s
    r=${out//[[:ascii:]]/}
    # One glyph at a time: bash 3.2 mismatches a bracket list of multibyte characters
    for t in │ ┃ █ ░ ⧉ ◆ ◇ ⇥ · • ✱ … ⚑ ↑ ↓ ● ×; do r=${r//$t/}; done
    REPLY=$((${#out} + ${#r}))
}

# pack SEGMENT...: one row. Order: this row's first segment (so row 2 always opens with
# the context bar), then segments carried over from the row above (they stay near their
# group), then this row's other segments. The first segment that does not fit, and
# everything after it, carries to the next row.
ROWS=(); CARRY=()
pack() {
    local s cur="" curw=0 spill=false
    local -a next=()
    for s in "$1" "${CARRY[@]}" "${@:2}"; do
        [ -n "$s" ] || continue
        seg_width "$s"
        if [ -z "$cur" ]; then cur=$s; curw=$REPLY
        elif [ "$spill" = false ] && [ $((curw + 3 + REPLY)) -le "$MAX_W" ]; then
            cur="${cur} ${DIM}│${RESET} ${s}"; curw=$((curw + 3 + REPLY))
        else spill=true; next+=("$s"); fi
    done
    CARRY=("${next[@]}")
    [ -n "$cur" ] && ROWS+=("$cur")
}
pack "$FIRST_SEG" "$S_HC" "$S_REX" "$S_HOST" "$S_MODEL" "$S_EFFORT"
pack "$S_CTX" "$S_CLOCK" "$S_DIFF" "$S_VIM"
pack "$S_GIT" "$S_AGENT" "$S_SUBS"
while [ "${#CARRY[@]}" -gt 0 ]; do pack; done

for r in "${ROWS[@]}"; do printf '%b\n' "$r"; done
# Quote rows: printed with %s inside a %b colour wrapper, so a backslash in the page text
# is shown as text, never read as an escape
for r in "${QROWS[@]}"; do printf '%b%s%b\n' "${DIM}${ITALIC}" "$r" "$RESET"; done
