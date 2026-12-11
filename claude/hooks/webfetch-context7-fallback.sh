#!/usr/bin/env bash
# ==============================================================================
# Title:    WebFetch -> context7 fallback reminder
# File:     webfetch-context7-fallback.sh
# Author:   Sergio Farfan <sergio.farfan@gmail.com>
# Version:  1.1
# Created:  2026-06-30
# Updated:  2026-12-10
# License:  MIT, Copyright (c) 2026 Sergio Farfan <sergio.farfan@gmail.com>
# Runtime:  jq (invoked via exec; no bash string logic, so it is immune to the
#           macOS bash-3.2 quirks that broke v1.0)
# Purpose:  PostToolUse hook on WebFetch. When a fetch fails or returns
#           incomplete content (HTTP 4xx/5xx, cross-host redirect, unretrieved
#           body, empty/null extraction), inject a reminder to fall back to
#           context7 before relying on memory or giving up. Enforces the global
#           CLAUDE.md "Documentation Fetch Fallback (context7)" rule.
#           Emits nothing (stays silent) on a successful fetch or malformed
#           input -- fail-safe, never a false reminder.
# ==============================================================================

# jq reads the hook-input JSON on stdin and prints the reminder object ONLY when
# a failure is positively detected; "else empty" prints nothing otherwise.
exec jq -c '
  (.tool_input.url // "the URL") as $url
  | (.tool_response
     | if   type == "string" then .
       elif type == "object" then (.result // .output // tostring)
       elif . == null        then ""
       else tostring end) as $resp
  | if ($resp | length) == 0
       or ($resp | test("server returned HTTP [45][0-9][0-9]|response body was not retrieved|returned to you rather than followed|cross-host redirect"; "i"))
    then {
      hookSpecificOutput: {
        hookEventName: "PostToolUse",
        additionalContext: ("WebFetch for " + $url + " failed or returned incomplete content. Per the global CLAUDE.md \"Documentation Fetch Fallback (context7)\" rule, fall back to context7 now (resolve-library-id then query-docs) before relying on memory or giving up. Do not retry the same dead URL. If context7 lacks the doc, use WebSearch to find the live URL, then WebFetch the clean page.")
      }
    }
    else empty end
' 2>/dev/null
