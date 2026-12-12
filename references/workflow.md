# The orchestrate workflow in detail

## Why the roles are split
The coordinator holds the whole picture (the user's rules, the plan, what is running) and so is the worst person to implement: it would carry its assumptions into the code. The implementer sees only the brief, so the brief must be complete. The reviewer never sees the implementer's reasoning, only the diff and the claims, which is why its findings are independent. Follow-ups go to the implementer because it has the context; a reviewer never fixes.

## Picking work
User-visible first: crashes, hangs, leaks, wasted memory, wrong output, stutter, failed seeks/switches, settings that don't apply. Then structural blockers of the plan the user chose. Then the plan's steps. Micro-optimizations the user cannot perceive are not work; a gate that fails on noise is noise to fix, not a hunt to run.

## The brief
Write it as the only context the agent has. The project's `RULES.md` ends every rendered brief (`new-task.sh` for an implementer, `new-brief.sh <review|run|design> <task>` for the others), and a harness adapter hook (if installed) refuses an `orch-*` launch without it; keep the brief to the task: goal, facts (file:line, numbers), do, don't, tests, local checks, issues, report.

## The review
Give the diff range, the claims verbatim, the binding rules, and a numbered "look for" list aimed at where a change could hurt a user. HIGH/MED go back to the implementer as a follow-up; a small fix needs no re-review; LOW becomes an issue unless the same follow-up can take it.

## Merging and deploying
`git merge --no-ff` into the integration branch (a PR goes in only through `scripts/pr-merge`: see the global agent instructions). Run the full gate yourself (lint, the touched crates' tests, and the device, parity, load and leak runs the change calls for; no implementer has run them), send a failure back to the same implementer, push with retries, and deploy once per batch of merges or before a hardware run. Resolve doc conflicts yourself; code conflicts go back to the implementer.

## Bookkeeping
The rules are in the global agent instructions ("Standing rules", "Tickets: Gitea issues") and in `coordinator-rules.md` ("Merging, PRs and issues").

## The rules files
- `references/agent-rules.md` (this skill): what every agent does in every project: no sub-agents, own worktree, the arbiter, local checks vs the merge gate, waiting by notification, data, the repo, commits, issues, the report. Change it here and regenerate your harness adapter's agent definitions: every project gets it.
- `<coord>/RULES.md` (one per project, outside the repo): that project's facts only, put at the end of every brief by `brief-rules.sh` (`new-task.sh` and `new-brief.sh`; an edit of it takes effect in the next brief, nothing to regenerate): docs to read, the heavy-command prefix and resources, the exact local checks, the merge gate and its noise, test data, repo rules, the user's architectural model, devices and servers.
- `references/coordinator-rules.md` (this skill): the coordinator's standing rules with the reasons; `SKILL.md` lists them in one line each.
- The global agent instructions hold the user's hard rules for every session. When a harness adapter strips ambient instruction files from subagents to save context, `agent-rules.md` repeats the parts agents need (PRs, issues, names, the token, scratch, the arbiter). Keep both in sync. A coordinator reads the global instructions itself, so this skill's coordinator files point to them instead of repeating them.

## The env keys (`~/.config/orchestrate/<project>.env`)
`ORCH_PROJECT`, `ORCH_ISSUE_PROJECT` (the Gitea repo of its issues, default `euhedral/ORCH_PROJECT`), `ORCH_REPO`, `ORCH_INTEGRATION_BRANCH`, `ORCH_INTEGRATION_WORKTREE`, `ORCH_WORK`, `ORCH_COORD` (default `<work>/coord`), `ORCH_TARGETS` (default `<work>/targets`), `ORCH_SCRATCH` (optional: the work-drive root where new-task.sh and new-brief.sh make task and review scratch; default ORCH_WORK), `ORCH_REMOTE` (the remote that the sweep in `end-task.sh` judges merged and pushed work against; default the remote of the integration branch's upstream; only a remote on the forge has its merged task branches deleted), `ORCH_KEEP_BRANCHES` (space-separated task branches the sweep never deletes on the remote, such as long-lived integration branches under the prefix), `ORCH_WORKTREES` (default `<repo>/.worktrees`, or `<repo>/.claude/worktrees` when that directory already exists), `ORCH_BRANCH_PREFIX`, `ORCH_AGENT_SUFFIX`, `ORCH_CAP`, `ORCH_HEAVY_PREFIX`, `ORCH_GATE`, `ORCH_LOCAL_CHECKS`, `ORCH_DEPLOY`. `init.sh` fills the integration branch from the remote's default branch and guesses `ORCH_GATE` and `ORCH_LOCAL_CHECKS` from the build files (Cargo, Go, Gradle, npm, Python, make).

The shared `orch-*` role definitions are not per project: their models (`ORCH_IMPL_MODEL`, `ORCH_REVIEW_MODEL`, `ORCH_LIGHT_MODEL`, `ORCH_DESIGN_MODEL`), efforts (`*_EFFORT`), `ORCH_COMPACT_WINDOW`, `ORCH_CACHE_TTL` and `ORCH_AGENT_MCP` are read by your harness adapter from its environment or from `~/.config/orchestrate/agents.env`, else from the adapter's defaults. A project env file does not set them.

## A worked cycle (from a VR player project)
1. `new-task.sh host-tier` → worktree, branch `arch/host-tier`, scratch, brief skeleton.
2. Brief: the audit's finding (shelves with keep flags racing drops), the user's model (one owner, drops offer into a queue), tests (a foreign-thread drop only enqueues; release then a late drop frees once), local checks (lint, the changed crate's unit tests); the coordinator's merge gate: 0 late, one leak run with release cycles.
3. Implementer (standard model) reports the head, what was removed, the leak run's pinned bytes at each release.
4. Review brief (strong model): the claims verbatim; look for a silent no-op, the re-ask loop's end, freeing under an in-flight copy, exactly-once. Verdict: fit, four LOW.
5. Four LOW → the same implementer as a follow-up; no re-review; merged, gated, pushed; deployed with the next batch; `end-task.sh host-tier`.
