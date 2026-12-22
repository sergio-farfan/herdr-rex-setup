# Code review: findings, rounds and dispositions (all projects, operator decision 2026-12-02; tiers, rounds and severity recalibrated 2026-12-06)

Applies to every review (hc reviewer templates, Agent-tool reviewers, Codex and OpenCode reviewers, `/code-review`) and to the session that owns the change. Adopted from "How the Claude Code team does code review" (claude.dev blog): review converges in a few rounds, old bugs are told apart from new ones, every finding gets an answer, and every miss improves a layer. A repository's `REVIEW.md` (at `git rev-parse --show-toplevel`) adds rules for that repository.

Lives at `~/.claude/rules/code-review.md` (every project on the operator's machine). A repository can keep an identical copy at `.claude/rules/code-review.md`; change both together.

## Review tiers: impact and size (operator, 2026-12-03; recalibrated 2026-12-06)

Size the review to the risk. The controller picks the tier from **impact** (the higher of what the change touches and what the diff does) and **size and complexity**, and names it in the brief and in the review record or commit message. Small: under about 80 changed lines and one concern. Large or complex: more files or lines, or concurrency, persisted state, a new design or a migration.

| Impact | Small | Large or complex |
|---|---|---|
| Low: text, docs, records, templates without logic, local tools with a backup and restore, scratch scripts, offline tests | **Tier 0**: tests plus the controller's own read of the diff (at most `/code-review` at medium) | **Tier 1**: one reviewer at medium |
| Shared, not prod: kits, read-only runners and checks, CI, offline tooling others use | **Tier 1**: one reviewer at medium | **Tier 2**: one reviewer at high |
| Prod, security, IAM, secrets, network rules, deploy and rollout, dependency bumps, a hard rule's guard | **Tier 2**: one reviewer at high | **Tier 2**: one reviewer at high; **Tier 3** (`reviewer-fable` plus a second family, Codex) only for a prod change over about 300 changed lines, or on the operator's request |

- **One reviewer per change** by default. OpenCode Nemotron may be that reviewer at tier 0 or 1 (verify each finding); it is not used at tier 2 or 3 and not added as an extra voice on higher tiers. A second family only as the table says or on request.
- Instruction files (CLAUDE.md, rules, skills, agent templates, hook settings) take the prod row when the change touches a gate, a guard or a hard rule, else the shared row. When unsure between two rows, take the higher one.
- Where a repo's `REVIEW.md` defines its own tiers (for example low, medium, high), its tiers and the reviewers it names replace this table there; low, medium and high take the efforts and report sizes of tiers 0, 1 and 2.
- **Final whole-branch review** of a plan: `reviewer-final` at high, except that the controller does it inline when every task was tier 0 or 1 and the whole diff is under about 300 lines.

**Reports stay short.** Findings only: no summary of the diff, no restating what is fine. About 3 KB for a tier-1 report, 6 KB for tier 2 or 3.

**Re-reviews are narrow.** A later round goes only to the reviewer whose blocker or major was fixed or closed, and covers only the lines changed since the last round. Minor and nit fixes get no re-review. A fix of under about 15 lines that a test pins (red on the old code, green on the new) gets no reviewer round either: the test is the check, and the disposition names it. A change the operator adds after round 1, other than the fix of a blocker or major, gets its own tier: tier 0 needs no new round.

**Rounds and time box (2026-12-06).** Two rounds by default, three at most, and every pass by a reviewer counts: suffixes such as r4b are rounds too. A third round happens only when a blocker or major from round 2 was fixed and the fix is over about 15 lines or not pinned by a test; otherwise the open items go to the operator after round 2. At the cap of three, or when a change under about 200 lines has used about an hour of reviewer time, the review stops and the open items go to the operator in one message with the controller's recommendation for each.

## Reviewer

1. **Severity.** Blocker: cannot be applied or run safely as written. Major: applied or run, it does real damage (the repo's `REVIEW.md` says what that is there); breaking a hard rule or gate is at least major. Minor: wrong but contained. Nit: style or wording. `/code-review` labels map as important = blocker or major, pre_existing = the origin below.
   **Calibration (2026-12-06):** a major needs a concrete path to real damage where the change actually runs (prod, shared systems, data loss, a broken gate) and a reproduction or exact steps. A race or edge case in a single-user local tool is minor unless reproduced. A major raised again without new evidence does not reopen a round: it stays with its earlier disposition.
2. **Origin.** *New*: on a line the diff adds or changes, or behaviour the change newly triggers. *Pre-existing*: outside the diff (`git blame` confirms where available). The diff is the change against its base, in every round. A bug class with any instance on the diff is new; list its other instances under it as "also at". Pre-existing findings go in their own section; the verdict rests on the new ones.
3. **Bug class.** On finding a bug, search the scope for the same pattern and report every instance in one finding. When the pattern comes from a shared template or library, name it, so the fix lands at the source.
4. **Evidence.** Each finding cites file:line (repo-relative; scratch as `$TMPDIR/...`) and its evidence: the code, a command with its output, or an official-doc quote. A behaviour claim cites the line that does it. A blocker or major also states its blast radius: what breaks, for whom, and whether it can be undone.
5. **Nits.** At most five per review, the ones that matter most.
6. **Findings file.** First line: `Counts: blocker N, major N, minor N, nit N; new N, pre-existing N`, or `Nothing needs fixing.` Then one entry per finding: ID, severity, origin, file:line, what is wrong, evidence, fix. Last, the verdict: changes needed while a new blocker or major is open; approve with nits when only minor or nit remain; approve otherwise.
7. **Re-review (round 2 and later).** Cover the diff since the previous round and the lines the fixes touch, and check the author's claims table. A blocker or major the author closed without a code change stays open until you agree: agree when the stated reason holds against the code, otherwise quote the line that contradicts it; a reason that cites a decision outside the code (operator, ticket) closes it only when that source is named. Any other closed finding stays closed; a wrong fix is a new finding on the fix.

## Controller (the session that owns the change)

1. **Brief.** Name the rules and the repo's `REVIEW.md` in every review task, as a path the reviewer can read: the repository's `.claude/rules/code-review.md` when it has one, else `~/.claude/rules/code-review.md`. OpenCode reviewers cannot read `~/.claude/` (one-shot Codex may not either): copy the file into a folder they can read and give that path, `$TMPDIR/adv-<topic>/` for talking helpers (their own `herdr-helpers` folder is emptied at launch) and `$TMPDIR/opencode/<topic>/` for one-shot OpenCode. With the operator's `~/bin/herdr/herdr-agent` (1.8.0 on) the launcher names the path and makes the OpenCode copy itself; by hand, copy as above.
2. **Disposition.** Answer every finding in a table: ID, severity, origin, round, disposition: `fixed in this change (<path or version>)`, `wrong: <reason>`, `intentional: <reason>`, `doesn't matter: <reason>`, or, for a minor or nit only, `deferred: <where it is tracked or who decides>`. Commit only when every finding has one and each blocker or major closed without a fix has the reviewer's agreement or the operator's OK; the commit holding the table is its record.
3. **Rounds.** A re-review is due whenever a blocker or major was fixed or closed (minor and nit fixes, and small fixes pinned by a test, need none). It goes to the same reviewer as a follow-up naming the round, the diff range since the last round, a new findings file (`<name>-r2.md`) and the table, labelled *claims to check*. IDs continue across rounds. The count belongs to the change (its diff range): a replacement reviewer continues it. Two rounds by default, three at most (suffixed rounds count): a blocker or major open at the cap goes to the operator with the approach itself and the controller's recommendation.
4. **Final review.** The whole-branch review at the end of a plan has the whole branch as its range, so it is a new reviewer and its own count from round 1.
5. **Report and record.** Tell the operator every blocker or major closed without a code change. Findings files in `$TMPDIR/reviews/` are wiped at restart: where the repo's `REVIEW.md` names a record location, copy the findings with the table there before the commit.

## Misses

When a lesson, a revert, an incident or a later review shows that a problem got through, name the **layer** that should have caught it: the author's own checks (tests, dry run, plan), the reviewer, the repo's `REVIEW.md`, a hook or linter, a runner gate, or the operator gate. Write it into the lesson (a `Layer:` entry; in a feedback memory, a `**Layer:**` line) and, in the same task, change that layer: a `REVIEW.md` line, a test, a hook rule, a `CLAUDE.md` line or a skill step. When the change cannot be made yet, the lesson says so and names it as open.
