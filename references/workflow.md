# The orchestrate workflow in detail

## Why the roles are split
The coordinator holds the whole picture (the user's rules, the plan, what is running) and so is the worst person to implement: it would carry its assumptions into the code. The implementer sees only the brief, so the brief must be complete. The reviewer never sees the implementer's reasoning, only the diff and the claims, which is why its findings are independent. Follow-ups go to the implementer because it has the context; a reviewer never fixes.

## Picking work
User-visible first: crashes, hangs, leaks, wasted memory, wrong output, stutter, failed seeks/switches, settings that don't apply. Then structural blockers of the plan the user chose. Then the plan's steps. Micro-optimisations the user cannot perceive are not work; a gate that fails on noise is noise to fix, not a hunt to run.

## The brief
Write it as the only context the agent has. Point at the project's RULES file for the invariants; keep the brief to the task: goal, facts (file:line, numbers), do, don't, tests, local checks, issues, report. Ask an implementer for local correctness only (format, lint, the unit tests of what it changed, at most one short end-to-end run); the full gate is yours, once, at the merge. Decide the approach yourself when the code and docs answer it; ask the user one question at a time with a recommendation when only they can answer (design intent, their own tools).

## The review
Give the diff range, the claims verbatim, the binding rules, and a numbered "look for" list aimed at where a change could hurt a user. Reviewers read code and confirm by a targeted test or a revert-check. They never rerun the implementer's gates, never touch the implementer's worktree, never push. HIGH/MED go back to the implementer as a follow-up; a small fix needs no re-review; LOW becomes an issue unless the same follow-up can take it.

## Merging and deploying
`git merge --no-ff` into the integration branch (a PR goes in only through `scripts/pr-merge`, never the MCP merge or the web button; the title has the branch form `Merge branch '<head>' into '<base>'`, and the message says what changed for the user, without references; the rule is in `coordinator-rules.md`). Run the full gate yourself (lint, the touched crates' tests, and the device, parity, load and leak runs the change calls for; no implementer has run them), send a failure back to the same implementer, push with retries, and deploy once per batch of merges or before a hardware run. Resolve doc conflicts yourself; code conflicts go back to the implementer.

## Bookkeeping
- Issues: findings deferred as Gitea issues with file:line, scenario and fix; closed issues get the commit; commits, merge messages and docs never cite issue ids; every PR has an issue (create one if it is missing), named in its title and in `Closes #<n>`, also for a PR into an integration branch. A promotion PR into main has no `Closes` line.
- Status: in the Gitea issues (claims, comments on the issue in progress, closed or dropped with the commit). A handoff file is written once, when the user asks a session to set up its successor; it is not updated after that.
- Memory: every user correction the same day; RULES.md updated so agents get it.
- Measurements: the numbers go into the repo's docs; raw runs are deleted; no machine path in the repo.

## The rules files
- `references/agent-rules.md` (this skill): what every agent does in every project: no sub-agents, own worktree, the arbiter, local checks vs the merge gate, waiting by notification, data, the repo, commits, issues, the report. Change it here and every project gets it at its next `make-agents.sh`.
- `<coord>/RULES.md` (one per project, outside the repo): that project's facts only: docs to read, the heavy-command prefix and resources, the exact local checks, the merge gate and its noise, test data, repo rules, the user's architectural model, devices and servers.
- `references/coordinator-rules.md` (this skill): the coordinator's standing rules with the reasons; SKILL.md lists them in one line each.

## The env keys (`~/.config/orchestrate/<project>.env`)
ORCH_PROJECT, ORCH_ISSUE_PROJECT (the Gitea repo of its issues, default euhedral/ORCH_PROJECT), ORCH_REPO, ORCH_INTEGRATION_BRANCH, ORCH_INTEGRATION_WORKTREE, ORCH_WORK, ORCH_COORD (default <work>/coord), ORCH_TARGETS (default <work>/targets), ORCH_SCRATCH (optional: the work-drive root that holds task scratch; end-task.sh deletes the cargo targets left there), ORCH_WORKTREES (default <repo>/.claude/worktrees), ORCH_BRANCH_PREFIX, ORCH_AGENT_SUFFIX, ORCH_CAP, ORCH_IMPL_MODEL, ORCH_REVIEW_MODEL, ORCH_LIGHT_MODEL, ORCH_DESIGN_MODEL and their *_EFFORT, ORCH_COMPACT_WINDOW, ORCH_CACHE_TTL, ORCH_AGENT_MCP, ORCH_HEAVY_PREFIX, ORCH_GATE, ORCH_LOCAL_CHECKS, ORCH_DEPLOY. `init.sh` fills the integration branch from the remote's default branch and guesses ORCH_GATE and ORCH_LOCAL_CHECKS from the build files (Cargo, Go, Gradle, npm, Python, make).

## A worked cycle (from a VR player project)
1. `new-task.sh host-tier` → worktree, branch `arch/host-tier`, scratch, brief skeleton.
2. Brief: the audit's finding (shelves with keep flags racing drops), the user's model (one owner, drops offer into a queue), tests (a foreign-thread drop only enqueues; release then a late drop frees once), local checks (lint, the changed crate's unit tests); the coordinator's merge gate: 0 late, one leak run with release cycles.
3. Implementer (Sonnet) reports the head, what was removed, the leak run's pinned bytes at each release.
4. Review brief (Opus): the claims verbatim; look for a silent no-op, the re-ask loop's end, freeing under an in-flight copy, exactly-once. Verdict: fit, four LOW.
5. Four LOW → the same implementer as a follow-up; no re-review; merged, gated, pushed; deployed with the next batch; `end-task.sh host-tier`.
