#!/bin/bash
# ==============================================================================
#  Title        : Daily Encouragement fetcher for the status line
#  File         : ~/.claude/statusline-quote.sh
#  Description  : Fetches today's passage from sokaglobal.org once a day and caches it
#                 under $TMPDIR/claude-statusline-cache for statusline.sh.
#  Author       : Sergio Farfan <sergio.farfan@gmail.com>
#  Created      : 2026-12-01
#  Updated      : 2026-12-10
#  License      : MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
#  Runtime      : bash  |  curl  |  python3
# ==============================================================================
# Daily Encouragement for the status line: today's Daisaku Ikeda passage from
# https://www.sokaglobal.org/resources/daily-encouragement/<month>-<day>.html
# (robots.txt allows these pages). Started in the background by statusline.sh at most
# once every 10 minutes until today's quote is cached; one request per day when it works.
# Writes $TMPDIR/claude-statusline-cache/daily-quote atomically, 4 lines:
#   YYYY-MM-DD | page URL | quote | source
# On any failure the previous cache stays as it is.
set -u
TMP_BASE="${TMPDIR:-$(getconf DARWIN_USER_TEMP_DIR)}"; TMP_BASE="${TMP_BASE%/}"
DIR="$TMP_BASE/claude-statusline-cache"
mkdir -p "$DIR" 2>/dev/null || exit 0
OUT="$DIR/daily-quote"
LOCK="$DIR/daily-quote.lock"

# One fetcher at a time; a lock older than 2 minutes is left over from a killed run
if ! mkdir "$LOCK" 2>/dev/null; then
    [ -n "$(find "$LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ] || exit 0
    rmdir "$LOCK" 2>/dev/null; mkdir "$LOCK" 2>/dev/null || exit 0
fi
HTML=""; NEW=""
trap 'rm -f "$HTML" "$NEW"; rmdir "$LOCK" 2>/dev/null' EXIT
# Temp files left by a killed run
find "$DIR" -maxdepth 1 -name 'dq-*' -mmin +60 -delete 2>/dev/null

# backoff SECONDS: no new attempt for that long (the status line gates on this stamp).
# A page error or a changed layout will not fix itself in minutes: wait 6 hours.
backoff() { echo $(( $(date +%s) + $1 )) > "$DIR/daily-quote.attempt" 2>/dev/null; exit 0; }

# One date call, so the stamp and the page slug cannot straddle midnight
read -r TODAY MONTH_NAME DAY < <(LC_ALL=C date '+%F %B %e')
MONTH=$(printf '%s' "$MONTH_NAME" | tr '[:upper:]' '[:lower:]')
URL="https://www.sokaglobal.org/resources/daily-encouragement/${MONTH}-${DAY}.html"

HTML=$(mktemp "$DIR/dq-html.XXXXXX") || exit 0
NEW=$(mktemp "$DIR/dq-new.XXXXXX") || exit 0
curl -fsS -L --max-redirs 3 --proto-redir =https --max-filesize 2000000 \
    --connect-timeout 5 -m 15 -A 'Mozilla/5.0 (Macintosh) statusline-daily-quote' \
    -o "$HTML" "$URL" 2>/dev/null
case $? in
    0) ;;
    22|63) backoff 21600 ;;   # HTTP error, page too large: wait 6 hours
    *) exit 0 ;;              # offline or timeout: the status line retries in 10 minutes
esac

# Parse the box01 block: div.date, the quote's div.text (the image one has a style
# attribute), div.name. Page content is untrusted: python3 -I, file passed as argument.
python3 -I - "$HTML" "$TODAY" "$URL" "$MONTH_NAME $DAY" > "$NEW" 2>/dev/null <<'PY' || backoff 21600
import html, re, sys, unicodedata
sys.stdout.reconfigure(encoding="utf-8")   # whatever LANG the session has
page = open(sys.argv[1], encoding="utf-8", errors="replace").read()
i = page.find('class="box01"')
if i < 0:
    sys.exit(1)
box = page[i:i + 20000]
def clean(s):
    s = re.sub(r"(?i)<br\s*/?>|</p>|</li>", " ", s)
    s = html.unescape(re.sub(r"<[^>]+>", "", s))
    # Untrusted text for a terminal: control characters become spaces, format
    # characters (zero-width, bidi overrides) are dropped
    s = "".join(" " if unicodedata.category(c) == "Cc" else c
                for c in s if unicodedata.category(c) != "Cf")
    return re.sub(r"\s+", " ", s).strip()
date = re.search(r'<div class="date">(.*?)</div>', box, re.S)
if not date or clean(date.group(1)).lower() != sys.argv[4].lower():
    sys.exit(1)   # not today's page (moved, redirected, or a different layout)
texts = [clean(t) for t in re.findall(r'<div class="text">(.*?)</div>', box, re.S)]
texts = [t for t in texts if t]
name = re.search(r'<div class="name">(.*?)</div>', box, re.S)
if not texts or len(texts[0]) > 2000:
    sys.exit(1)
print(sys.argv[2]); print(sys.argv[3]); print(texts[0]); print(clean(name.group(1)) if name else "")
PY
[ -s "$NEW" ] && mv -f "$NEW" "$OUT" && NEW=""
exit 0
