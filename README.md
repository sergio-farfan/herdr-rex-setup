# herdr-rex-setup

Code for the post "Sergio's Setup: Herdr and Rex agent workstation" on litmushorizons.com.

Masked, licence-headed copies of every local file the setup needs that is not in a repo
(herdr-team and rex-team install from their own repos). Folder names map to install paths:

| Folder | Install path |
|---|---|
| `claude/` | `~/.claude/` (status line, hooks, the `herdr` skill, `rules/code-review.md`) |
| `bin-herdr/` | `~/bin/herdr/` (launcher, wait, children, follow-up, messaging, maintenance scripts and tests) |
| `config/herdr-core/templates/` | `~/.config/herdr-core/templates/` |
| `config/opencode/agents/` | `~/.config/opencode/agents/` |
| `codex/rules/` | `~/.codex/rules/` |
| `snippets/` | blocks to merge into settings files (Claude Code, Codex, Grok, Kimi Code, Antigravity, herdr-core, Rex) |

Fill in before use: `/Users/<user>` (absolute home path) in the OpenCode agents, the Codex rule and the snippets;
`<provider>/nemotron-3.5-super-vl` in `bin-herdr/herdr-agent` (a model from `opencode models`).
`bin-herdr/osc7577/` is not here: copy `herdr-team/osc7577/` from the herdr-team repo.

Licence: MIT (`LICENSE`). Differences from the live files on the Mac: masked values above, and one launch-flag entry
removed from `claude/hooks/osc7577-resume.py`.
`claude/rules/code-review.md` has no header on purpose: it is kept identical to the copy a repository can hold at `.claude/rules/code-review.md`. The JSON snippets cannot hold comments; `LICENSE` covers them.

Tests: `python3 -I bin-herdr/tests/test_add_herdr_allow_rules.py "$PWD/bin-herdr/add_herdr_allow_rules.sh"` and `python3 -I bin-herdr/tests/test_herdr_alert_guard.py "$PWD/bin-herdr/herdr_alert_guard.sh"` (pass the full path).
