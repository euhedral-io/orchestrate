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
- **Designer (user-invoked only):** the strongest model (Fable), for one design problem: it reads the code, decides, and writes a design doc with numbered build steps that smaller models implement. **Launch it only when the user has said, in their own words and for this task, to use the designer / Fable. Never pick it yourself**, however hard the problem looks, and never as an escalation after a failure; a standing instruction or an earlier task's approval does not carry over. Without that word, planning and research go to the review model.
  A hook enforces it (`scripts/designer-gate.sh`); the details are in `references/coordinator-rules.md`.
- **Reviewer:** a stronger model (Opus), read-only, given the diff and the claims, told to read code and run at most a few targeted tests, never the implementer's gates. It ranks findings HIGH/MED/LOW with file:line, scenario and fix, says which it confirmed and how, and gives a verdict.
- **The user:** decides product direction, approves merges to the main branch where that is their rule, answers the questions only they can (design intent, their own tools), and is told outcomes faithfully.

Agent cap: as the project config says (`ORCH_CAP`, often 2). Reviews and implementers share it; never exceed it to go faster.

## Standing rules (the user's, every project; the reasons are in `references/coordinator-rules.md`)

- You orchestrate; agents read, investigate, measure and review. Answer light questions yourself; never review code yourself unless it is tiny.
- Escalate a model on capability failures, never on running out of context; more than two reviews with MED-or-higher fixes move the task to an Opus implementer. Follow-ups to the same agent while it is under about 150k; never put a context stop in a brief. After two failed rounds of one design, redesign.
- Briefs inline in the Agent prompt. A correction that must land now: message, then kill the command the agent is blocked on. TaskStop a reported agent that still has background work.
- Issue status is yours: claim an agent's issues when it starts, close them after the merge with the commit; the conventions are in the global CLAUDE.md, "Tickets: Gitea issues".
- PRs and merges as the global CLAUDE.md's standing rules say (drafts, the user's word for each merge, the issue in every PR, `scripts/pr-merge` only); the reasons are there too.
- Heavy work through the arbiter, a series as one short job per run; clean worktrees, targets and scratch after each merge.

## The loop

1. **Pick** the next item: user-visible bugs first, then structural blockers of the current plan, then the plan's steps. Not micro-optimisations the user can't perceive.
2. **Set up:** `scripts/new-task.sh <task> [base]` makes the worktree, branch, scratch dir and a brief skeleton. Fill the brief (see "Briefs").
3. **Launch** the implementer in the background as the shared `orch-implementer` agent type (see "Agent types"), with the rendered brief as the prompt (the user can read it there) and a copy kept in the coord dir. In a headless session (`claude -p`, which ends with its turn) launch in the foreground instead. The Agent tool returns an agent id: follow-ups go to that id with SendMessage (not the `<task>-<suffix>` agent name), and a resumed agent reports by notification like a background one: wait for it, never poll its branch.
4. **On its report:** if the diff is tiny and mechanical, merge after a look. Otherwise render a review brief (`scripts/new-brief.sh review <task>`, from `assets/review-brief.md`), fill it and launch `orch-reviewer` with it. Runner and design briefs the same way (`new-brief.sh run|design`).
5. **On the review:** HIGH/MED go back to the implementer as a follow-up (no re-review for small fixes); LOW to an issue or the same follow-up; "fit to merge" means merge.
6. **Merge** into the integration branch with `--no-ff`, run the project's full gate yourself (lint, the touched crates' tests, and every device, parity, load and leak run the change calls for: this is the only place those run), send a failure back to the same implementer, push with retries, and deploy once per batch of merges (`ORCH_DEPLOY`), not after each.
7. **Record:** the issues (closed, or dropped, with the commit; a comment on the issue for what is running and what comes next; deferred findings added), and memory for any rule the user stated. No separate status file: a second record goes stale and nobody else can see it.
8. **Tear down:** `scripts/end-task.sh <task>` removes the worktree, scratch and every build target the task left (Bazel too: it stops the worktree's server and deletes its output base, and any output base whose workspace is gone) (its own, `<task>-*` ones, and cargo targets inside its scratch) once merged or parked. It also sweeps old targets: any target under ORCH_TARGETS, and any cargo target in a scratch dir under ORCH_SCRATCH, whose name belongs to no live worktree and that was not written in the last hour.

Run two things at once when they touch different files; a review of one branch beside the implementation of another is the common pairing.

## Agent types (where the tokens go)

An agent's cost is its context multiplied by its turns: every turn re-reads everything it has read so far. Measured over one long project (104 agents, 15,662 turns): 86% of agent input came from turns above 200k of context, the starting context (tool and skill lists, MCP servers, instructions) was 63k per turn before the brief, and three quarters of the prompt-cache rewrites followed a wait longer than the 5-minute cache. So the workflow fixes those four things once, in the agent definitions, not per brief:

- `scripts/make-agent-types.sh` writes four types once, for every project: `~/.claude/agents/orch-implementer.md`, `orch-reviewer.md`, `orch-runner.md` and `orch-designer.md` (user-invoked only). Each body is the role text and the skill's general agent rules (`references/agent-rules.md`); it names no project. Each type has only the tools and MCP servers it needs (no skills, no plugins, no CLAUDE.md), an auto-compact window (200k), the 1-hour prompt cache, its model and its effort (defaults in the script, or `~/.config/orchestrate/agents.env`). The general rules are the body, so they survive a compaction. Rerun the script after an edit of `agent-rules.md`. The first file in a new `~/.claude/agents` loads only after a Claude Code restart; check that the type is in the Agent tool's list before relying on it. If the `orch-*` types are not in the list (a session started before they were installed), restart the session; if that cannot wait, launch `general-purpose` with `model` and `effort` set and paste the text of `references/agent-rules.md` above the brief.
- **The project's rules ride in the brief.** `scripts/brief-rules.sh` prints the project's block (the marker line `<!-- orch-rules project=<P> sha=<sha256 of the body> rules=<sha256 of RULES.md> -->`, the project, its cap and issue repo, then `<coord>/RULES.md` without its first heading, then the end marker `<!-- /orch-rules -->`). `new-task.sh` puts it at the end of the implementer brief; `scripts/new-brief.sh <review|run|design> <task>` renders a review, runner or design brief from `assets/*-brief.md` the same way and prints the path of its on-disk copy. Every brief's first line names that copy; an agent re-reads it after a compaction, which restores the project's rules (a compaction summarises the first message, so the copy is the only verbatim source). Pass the rendered text as the Agent prompt. A hook, `scripts/brief-check.sh` (in `~/.claude/settings.json` as a `PreToolUse` hook on `Agent|Task`), refuses an `orch-*` launch whose prompt lacks the block, lacks the end marker, or holds a body whose sha differs from the marker's (a truncated or edited copy); with `ORCH_BRIEF_CHECK_SHA=1` it also refuses a block rendered from an older RULES.md. A Workflow script's launches are not checked: pass them rendered briefs. A follow-up by SendMessage needs no block. Render a new brief after RULES.md changes.
- Because the context is compacted, an implementer keeps a `NOTES.md` in its scratch dir and the brief names its own copy on disk; both are re-read after a compaction.
- **Implementers prove local correctness; the gate is the coordinator's** (`references/agent-rules.md`, "Checks while implementing", has the rule and the reason). A brief never asks for gate numbers as proof; a measurement task is the exception (the runs are the task), at one size.
- **A stale agent is replaced, not continued** (the 150k rule is in `references/coordinator-rules.md`). A message to an agent idle for longer than the cache lifetime re-reads its whole context at full price.
- **Pick the smallest model that can do the job.** Runner (Haiku) for measurements and mechanical changes, implementer (Sonnet) for real implementation, the strong model (Opus) only for planning, research and review, or after an implementer has failed significantly or has had more than two reviews with MED-or-higher fixes. The designer (Fable) is outside this ladder: it is the user's call, per task, never the coordinator's.
- The coordinator's own context costs the same way: hand reading (logs, diffs, transcripts) to an agent or a script that prints the answer, and compact early.

## Briefs

A brief is the only context the agent has. It names: the worktree and branch, the goal in one or two sentences (what the user would notice), the facts (file:line, measured numbers, the issues' text), what to do, the tests (each new test should fail on the old code where that makes sense, and the brief asks which do), the local checks (not the gate: see "Agent types"), the issues it covers (the coordinator claims them in the agent's name at the start and closes them itself after the merge; agents never change a status), and the report shape. Everything that is the same for every task lives in the general rules built into the agent types (`references/agent-rules.md`) and the project's RULES.md, which ends every rendered brief, so briefs stay short and each rule lives in one place.

Say explicitly what *not* to do when a nearby temptation exists (no RustEE changes, no speed tuning, no new locks). Decide the approach yourself when you can; ask the user only what the code and docs can't answer.

## Reviews

The review brief carries the diff range, the implementer's claims verbatim, the user's binding rules, and a numbered "look for" list aimed at where this change could hurt a user (lifecycle, ownership, order, leaks, a dropped guarantee). Tell the reviewer: read code; confirm by a targeted test or a revert-check, not by rerunning the implementer's gates; never use the implementer's worktree; never `git checkout` in the main checkout; don't push; defer findings as issues with its name in `created-by`.

## Bookkeeping

- **Issues:** every deferred finding gets an issue; closed issues get the commit; the PR and commit rules are the global CLAUDE.md's.
- **Handoff file** (`assets/HANDOFF.md.template`): written once, only when the user asks one session to set up the next (the role, the binding rules, where things are). It is not kept current; status lives in the issues.
- **Memory:** a user correction is remembered the same day and put in the right rules file (OpenViking user scope for a general rule, the project's memory for a project fact; `references/coordinator-rules.md`, "The machine").

## Setup for a new project

One command in the repo: `scripts/init.sh [<work dir>]`. It writes `~/.config/orchestrate/<project>.env` (repo, integration branch, work dir, gate, heavy-command prefix, cap, issue project; the gate and local checks are guessed from the repo's build files and can be edited), creates the coord dir with a project RULES.md skeleton, and checks that the shared agent types exist (`scripts/make-agent-types.sh` writes them, once for all projects). Then fill RULES.md's sections with the project's facts and use `new-task.sh`. Details, the env keys and a worked example: `references/workflow.md`.
