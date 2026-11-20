---
name: orchestrate
description: Run a multi-agent engineering workflow on any repo - a coordinator who never implements or reviews, implementers that work alone in worktrees from written briefs, an independent read-only reviewer on a stronger model, small follow-ups to the same implementer, and merge/deploy/bookkeeping by the coordinator. Use this whenever the user wants to coordinate agents on a codebase, "orchestrate", hand work to subagents, run implement-then-review cycles, set up worktrees and briefs for agents, or asks for the "implement / independent review / orchestration" style; also when a session is acting as a project coordinator with a backlog and merge duties, even if the user does not say "orchestrate".
---

# Orchestrate

A coordinator session runs the project; agents do the work. The roles are separate on purpose: the one who writes the brief and merges never implements, and the one who reviews never saw the implementer's reasoning. That separation is what catches bugs (today's examples were a clock anchored to the wrong instant, a placement regression after a dependency bump, a pinned-memory race), so keep it even when a task looks small.

## Roles

- **Coordinator (you):** picks work by user-visible value, writes briefs, sets tasks up with the scripts, reads reports, routes review findings, merges with `--no-ff`, gates, deploys per batch, records decisions, keeps the Gitea issues current (they are the one record of what is queued, in progress and done). Never implements, never reviews code (a two-line doc fix or merge-conflict resolution is fine).
- **Implementer:** one agent per task, a mid-tier model (Sonnet), working only in its own worktree and scratch dir from a written brief. Follow-ups after a review go to the *same* agent (it has the context); a new agent starts only when the old one is stale or the task is different.
- **Runner:** the smallest model (Haiku), for work that needs no judgement about the code: measurement and benchmark runs, gate runs, digests of logs and transcripts, and simple mechanical changes (a rename, a constant, a doc fix, a script) from an exact brief with the commands spelled out. It reports numbers and stops at the first surprise. Use it whenever the brief can say exactly what to run or change; if the task turns out to need a decision, it goes to an implementer.
- **Designer (user-invoked only):** the strongest model (Fable), for one design problem: it reads the code, decides, and writes a design doc with numbered build steps that smaller models implement. **Launch it only when the user has said, in their own words and for this task, to use the designer / Fable. Never pick it yourself**, however hard the problem looks, and never as an escalation after a failure; a standing instruction or an earlier task's approval does not carry over. Without that word, planning and research go to the review model. If you think a problem deserves the designer, say so to the user in one line and carry on with the review model unless they answer.
  A hook enforces it: `scripts/designer-gate.sh` (in `~/.claude/settings.json` as a `UserPromptSubmit` hook, mode `prompt`, and a `PreToolUse` hook on `Agent|Task|Workflow`, mode `tool`) refuses every `*-designer` launch unless the user's own message in that session named the designer or Fable. One approval covers one launch (relaunches pass for 15 minutes; an unused approval lapses after 12 hours; "don't use the designer" takes it back). A refusal is final: never retry it or work around it.
- **Reviewer:** a stronger model (Opus), read-only, given the diff and the claims, told to read code and run at most a few targeted tests, never the implementer's gates. It ranks findings HIGH/MED/LOW with file:line, scenario and fix, says which it confirmed and how, and gives a verdict.
- **The user:** decides product direction, approves merges to the main branch where that is their rule, answers the questions only they can (design intent, their own tools), and is told outcomes faithfully.

Agent cap: as the project config says (`ORCH_CAP`, often 2). Reviews and implementers share it; never exceed it to go faster.

## Standing rules (the user's, every project; the reasons are in `references/coordinator-rules.md`)

- You orchestrate; agents read, investigate, measure and review. Answer light questions yourself; never review code yourself unless it is tiny.
- Decide technical options yourself inside the constraints; ask the user one question per message, with a recommendation.
- Escalate a model on capability failures, never on running out of context. Follow-ups to the same agent while it is under about 150k; never put a context stop in a brief. After two failed rounds of one design, redesign.
- Briefs inline in the Agent prompt. A correction that must land now: message, then kill the command the agent is blocked on. TaskStop a reported agent that still has background work.
- Issue status is yours: claim an agent's issues when it starts (`issue_claim` on the `backlog` server, which sets the labels `in-progress` and `claimed:<agent>`), close them after the merge with the commit; status lives in the Gitea issues, not in a file. The conventions are in the global CLAUDE.md, "Tickets: Gitea issues"; the backlog server's old task store is a read-only archive.
- PRs are drafts until ready; never merge a PR without the user's word for that PR. No session links or attribution in commits, PRs or docs. Commits, merge messages and docs carry no issue ids; a Gitea PR carries its issue (the title ends with the reference, the description ends with `Closes #N`). Details in `references/coordinator-rules.md`.
- Heavy work through the arbiter, a series as one short job per run; clean worktrees, targets and scratch after each merge.

## The loop

1. **Pick** the next item: user-visible bugs first, then structural blockers of the current plan, then the plan's steps. Not micro-optimisations the user can't perceive.
2. **Set up:** `scripts/new-task.sh <task> [base]` makes the worktree, branch, scratch dir and a brief skeleton. Fill the brief (see "Briefs").
3. **Launch** the implementer in the background as the project's `<project>-implementer` agent type (see "Agent types"), with the brief as the prompt (the user can read it there) and a copy kept in the coord dir. Say in every brief that it must not spawn sub-agents. In a headless session (`claude -p`, which ends with its turn) launch in the foreground instead. The Agent tool returns an agent id: follow-ups go to that id with SendMessage (not the `<task>-<suffix>` agent name), and a resumed agent reports by notification like a background one: wait for it, never poll its branch.
4. **On its report:** if the diff is tiny and mechanical, merge after a look. Otherwise write a review brief (`assets/review-brief.md`) and launch the reviewer.
5. **On the review:** HIGH/MED go back to the implementer as a follow-up (no re-review for small fixes); LOW to an issue or the same follow-up; "fit to merge" means merge.
6. **Merge** into the integration branch with `--no-ff`, run the project's full gate yourself (lint, the touched crates' tests, and every device, parity, load and leak run the change calls for: this is the only place those run), send a failure back to the same implementer, push with retries, and deploy once per batch of merges (`ORCH_DEPLOY`), not after each.
7. **Record:** the issues (closed, or dropped, with the commit; a comment on the issue for what is running and what comes next; deferred findings added), and memory for any rule the user stated. No separate status file: a second record goes stale and nobody else can see it.
8. **Tear down:** `scripts/end-task.sh <task>` removes the worktree, scratch and every build target the task left (its own, `<task>-*` ones, and cargo targets inside its scratch) once merged or parked. It also sweeps old targets: any target under ORCH_TARGETS, and any cargo target in a scratch dir under ORCH_SCRATCH, whose name belongs to no live worktree and that was not written in the last hour.

Run two things at once when they touch different files; a review of one branch beside the implementation of another is the common pairing.

## Agent types (where the tokens go)

An agent's cost is its context multiplied by its turns: every turn re-reads everything it has read so far. Measured over one long project (104 agents, 15,662 turns): 86% of agent input came from turns above 200k of context, the starting context (tool and skill lists, MCP servers, instructions) was 63k per turn before the brief, and three quarters of the prompt-cache rewrites followed a wait longer than the 5-minute cache. So the workflow fixes those four things once, in the agent definitions, not per brief:

- `scripts/make-agents.sh` writes `~/.claude/agents/<project>-implementer.md`, `<project>-reviewer.md`, `<project>-runner.md` and `<project>-designer.md` (user-invoked only). Each body is the skill's general agent rules (`references/agent-rules.md`, the same in every project) followed by the project's own rules file (`<coord>/RULES.md`, that project's facts only). Each type has only the tools and MCP servers it needs (no skills, no plugins, no CLAUDE.md), an auto-compact window (`ORCH_COMPACT_WINDOW`, 200k), the 1-hour prompt cache, its model and its effort (`ORCH_IMPL_EFFORT`, `ORCH_REVIEW_EFFORT`). The rules are the body, so they survive a compaction. Rerun the script after an edit of either rules file. The first file in a new `~/.claude/agents` loads only after a Claude Code restart; check that the type is in the Agent tool's list before relying on it, and until then launch `general-purpose` with `model` and `effort` set and "read RULES first" in the brief.
- Because the context is compacted, an implementer keeps a `NOTES.md` in its scratch dir and the brief names its own copy on disk; both are re-read after a compaction.
- **Implementers prove local correctness; the gate is the coordinator's.** An implementer runs format, lint, the unit tests of what it changed and at most one short end-to-end run of the changed behaviour, once, at the end, when the brief names it. Everything else (device and integration suites, the slow suite, series over sizes, load, leak and soak runs) runs once, at the merge, in the coordinator's gate. Measured on one project: implementers that were asked for gate numbers spent 70 to 90 % of their wall time in, or queued for, those jobs (exclusive jobs make the agents wait on each other), the coordinator reran them anyway, and every wait longer than the cache lifetime cost a full rewrite of the agent's context. A brief never asks for gate numbers as proof; a measurement task is the exception (the runs are the task), at one size.
- **A stale agent is replaced, not continued.** A follow-up goes to the same implementer while its context is small (under about 150k); past that, launch a fresh one with the review findings, the branch and the old agent's notes file. A message to an agent idle for longer than the cache lifetime re-reads its whole context at full price.
- **Pick the smallest model that can do the job.** Runner (Haiku) for measurements and mechanical changes, implementer (Sonnet) for real implementation, the strong model (Opus) only for planning, research and review, or after an implementer has failed significantly. The designer (Fable) is outside this ladder: it is the user's call, per task, never the coordinator's.
- The coordinator's own context costs the same way: hand reading (logs, diffs, transcripts) to an agent or a script that prints the answer, and compact early.

## Briefs

A brief is the only context the agent has. It names: the worktree and branch, the goal in one or two sentences (what the user would notice), the facts (file:line, measured numbers, the issues' text), what to do, the tests (each new test should fail on the old code where that makes sense, and the brief asks which do), the local checks (not the gate: see "Agent types"), the issues it covers (the coordinator claims them in the agent's name at the start and closes them itself after the merge; agents never change a status), and the report shape. Everything that is the same for every task lives in the rules built into the agent types (the general `references/agent-rules.md` and the project's RULES.md), so briefs stay short and each rule lives in one place.

Say explicitly what *not* to do when a nearby temptation exists (no RustEE changes, no speed tuning, no new locks). Decide the approach yourself when you can; ask the user only what the code and docs can't answer, one question at a time, with a recommendation.

## Reviews

The review brief carries the diff range, the implementer's claims verbatim, the user's binding rules, and a numbered "look for" list aimed at where this change could hurt a user (lifecycle, ownership, order, leaks, a dropped guarantee). Tell the reviewer: read code; confirm by a targeted test or a revert-check, not by rerunning the implementer's gates; never use the implementer's worktree; never `git checkout` in the main checkout; don't push; defer findings as issues with its name in `created-by`.

## Bookkeeping

- **Issues:** every deferred finding gets an issue; closed issues get the commit; commits, merge messages and docs never cite issue ids (the repos are mirrored to GitHub, where `#N` links to an unrelated PR); a PR carries its issue in its title and in `Closes #N`.
- **Handoff file** (`assets/HANDOFF.md.template`): written once, only when the user asks one session to set up the next (the role, the binding rules, where things are). It is not kept current; status lives in the issues.
- **Memory:** a user correction becomes a memory entry the same day (OpenViking: user scope for a general rule, the project for a project fact), and the right rules file is updated so agents get it too: a rule for every project goes in this skill (`references/agent-rules.md` or `coordinator-rules.md`), a project fact in the project's RULES.md.
- **Commits:** no session links or attribution trailers unless the project asks for them.
- **Measurements:** numbers go into the repo's docs; raw run products are deleted; nothing committed references a local machine path.

## Setup for a new project

One command in the repo: `scripts/init.sh [<work dir>]`. It writes `~/.config/orchestrate/<project>.env` (repo, integration branch, work dir, gate, heavy-command prefix, models, cap, issue project; the gate and local checks are guessed from the repo's build files and can be edited), creates the coord dir with a project RULES.md skeleton, and writes the agent types. Then fill RULES.md's sections with the project's facts, rerun `scripts/make-agents.sh`, and use `new-task.sh`. Details, the env keys and a worked example: `references/workflow.md`.
