# orchestrate

A Claude Code skill for running a multi-agent engineering workflow on any repo: a coordinator who never implements or reviews, implementers in their own worktrees from written briefs, an independent read-only reviewer on a stronger model, a small-model runner for measurements and mechanical changes, and a user-invoked designer.

Install: clone into `~/.claude/skills/orchestrate`. Set a repo up with `scripts/init.sh` run inside it; the per-machine config goes to `~/.config/orchestrate/<project>.env` and the agent types to `~/.claude/agents/<project>-*.md`, never into the repo.

- `SKILL.md`: the roles, the loop, the coordinator's standing rules.
- `references/agent-rules.md`: the rules every agent follows in every project (built into each agent type).
- `references/coordinator-rules.md`: the coordinator's rules with the reasons.
- `references/workflow.md`: details, the env keys, a worked cycle.
- `scripts/`: `init.sh`, `make-agents.sh`, `new-task.sh`, `end-task.sh`, `designer-gate.sh` (the hook that keeps the designer user-invoked).
- `assets/`: the brief, review brief, project RULES and env templates.
