# orchestrate

A harness-agnostic skill for running a multi-agent engineering workflow on any repo: a coordinator who never implements or reviews, implementers in their own worktrees from written briefs, an independent read-only reviewer on a strong model, a lightweight-model runner for measurements and mechanical changes, and a user-invoked designer.

Install: clone into your agent harness's skills directory (for example `~/.agents/skills/orchestrate` or `~/.claude/skills/orchestrate`). Set a repo up with `scripts/init.sh` run inside it; the per-machine config goes to `~/.config/orchestrate/<project>.env`, never into the repo. Harness-specific pieces (agent type generators, model tier mappings, tool mappings, and hooks) live under `adapters/` — see `adapters/README.md` for the adapter contract and `adapters/claude-code/README.md` for the Claude Code reference adapter.

- `SKILL.md`: the roles, the loop, the coordinator's standing rules.
- `references/agent-rules.md`: the rules every agent follows in every project (loaded into the `orch-*` role definitions by your harness adapter, or read directly from the brief fallback).
- `references/coordinator-rules.md`: the coordinator's rules with the reasons.
- `references/workflow.md`: details, the env keys, a worked cycle.
- `adapters/`: harness-specific adapters (`adapters/README.md` contract; `adapters/claude-code/` reference adapter with `make-agent-types.sh`, `brief-check.sh`, and `designer-gate.sh`).
- `scripts/`: `init.sh`, `new-task.sh`, `new-brief.sh`, `brief-rules.sh`, `end-task.sh`, `pr-open`, `pr-wait`, `pr-merge`, `pr-land`, `job-log` (plus compatibility wrappers for the Claude Code adapter scripts).
- `assets/`: the briefs (implementer, review, runner, design), project RULES and env templates.
- `scripts/tests/`: `run.sh` (the PR scripts and job-log against a stub of the Gitea API) and `shared-types.sh` (the designer gate, the brief check, brief rendering and the agent-type generator). Both need `TMPDIR` or `FORGE_TEST_DIR` set to a scratch directory.
