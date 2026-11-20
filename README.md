# orchestrate

A Claude Code skill for running a multi-agent engineering workflow on any repo: a coordinator who never implements or reviews, implementers in their own worktrees from written briefs, an independent read-only reviewer on a stronger model, a small-model runner for measurements and mechanical changes, and a user-invoked designer.

Install: clone into `~/.claude/skills/orchestrate`. Set a repo up with `scripts/init.sh` run inside it; the per-machine config goes to `~/.config/orchestrate/<project>.env`, never into the repo. The four agent types (`orch-implementer`, `orch-reviewer`, `orch-runner`, `orch-designer`) are the same for every project: `scripts/make-agent-types.sh` writes them once to `~/.claude/agents/`, and the project's rules ride in every brief.

- `SKILL.md`: the roles, the loop, the coordinator's standing rules.
- `references/agent-rules.md`: the rules every agent follows in every project (built into the `orch-*` agent types).
- `references/coordinator-rules.md`: the coordinator's rules with the reasons.
- `references/workflow.md`: details, the env keys, a worked cycle.
- `scripts/`: `init.sh`, `make-agent-types.sh`, `new-task.sh`, `new-brief.sh`, `brief-rules.sh`, `end-task.sh`, `designer-gate.sh` (the hook that keeps the designer user-invoked), `brief-check.sh` (the hook that refuses an `orch-*` launch without the project's rules block); `make-agents.sh` is the retired per-project generator.
- `assets/`: the briefs (implementer, review, runner, design), project RULES and env templates.
- `scripts/tests/`: `run.sh` (the PR scripts and job-log against a stub of the Gitea API) and `shared-types.sh` (the designer gate, the brief check, brief rendering and the agent-type generator). Both need `TMPDIR` or `FORGE_TEST_DIR` set to a scratch directory.
