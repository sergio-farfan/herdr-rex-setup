-- Part of herdr-rex-setup (github.com/sergio-farfan/herdr-rex-setup).
-- Sergio Farfan, 2026-12-10. License: MIT, see LICENSE. A block to merge into your own config file.
-- Rex configuration, migrated from Ghostty, kitty and iTerm2 (2026-11-20).

-- cmd+k clears the terminal (by choice); the session picker moves to shift+cmd+k.
rex.bind("cmd+k", "com.superlogical.terminal.clear")
rex.bind("shift+cmd+k", "session.switch")

-- iTerm2 GlobalKeyMap 0xd-0x20000-0x24-0x1 (Action 12, text "\n"): shift+enter sends a linefeed.
rex.bind("shift+enter", "pane.send_key", { key = "ctrl+j" })

-- rex-team palette actions (repo ~/projects/git/rex-team, added 2026-12-03).
package.path = os.getenv("HOME") .. "/bin/rex/lua/?.lua;" .. package.path
local ok_rt, err_rt = pcall(require, "rexteam.actions")
if not ok_rt then rex.log("warn", "rex-team actions not loaded: " .. tostring(err_rt)) end
