# Orchestrate Adapters

The core `orchestrate` skill (`SKILL.md`, `references/`, `assets/`, and the core `scripts/`) is harness-agnostic. An adapter binds the workflow to a specific coding agent harness (Claude Code, Antigravity, Codex, Gemini CLI, OpenCode, etc.).

Available adapters:
- [`claude-code/`](claude-code/README.md): reference adapter for Claude Code (agent type generator, `PreToolUse` / `UserPromptSubmit` hooks, model and tool mappings).

## Adapter Contract

To adapt `orchestrate` to a new agent harness, create `adapters/<harness>/` with a `README.md` (and any generator or hook scripts the harness needs) covering these six areas:

### 1. Model tiers

Map the four abstract role tiers to concrete model identifiers (and optional reasoning/effort levels) supported by the harness:

| Role | Tier | Purpose |
| --- | --- | --- |
| `orch-runner` | Lightweight (smallest/fastest) | Gate, test, and measurement runs; log/transcript digests; issue bookkeeping; mechanical edits; small contained changes with clear tests |
| `orch-implementer` | Standard (mid-tier) | Implementation requiring design choices, cross-component changes, or concurrency |
| `orch-reviewer` | Strong | Read-only code review, planning, research requiring design choices, and escalation takeovers |
| `orch-designer` | Top / design tier (user-invoked only) | Architecture and design docs when explicitly requested by the user for a single task |

Support overriding defaults via `~/.config/orchestrate/agents.env` (or `ORCH_AGENTS_ENV`) using `ORCH_IMPL_MODEL`, `ORCH_REVIEW_MODEL`, `ORCH_LIGHT_MODEL`, `ORCH_DESIGN_MODEL`, and optional `*_EFFORT` variables.

### 2. Agent definitions and context hygiene

The workflow depends on keeping subagent contexts lean and role-scoped:

- **System prompt:** Inject the role description plus the general agent rules from `references/agent-rules.md` (everything below `<!-- agent rules start`). If the harness does not support custom agent types, the coordinator prepends `references/agent-rules.md` to the brief or tells the subagent to read it (the implementer brief template already includes that fallback via `{{AGENT_RULES}}`).
- **Tool scoping:** Give each role only the tools and MCP servers it needs. In particular, `orch-reviewer` must be read-only (no file edit/write tools) and no subagent should have subagent-spawning tools.
- **Context isolation:** Strip unused skills, plugins, and ambient instruction files from subagent contexts where the harness supports it. Configure compaction windows and prompt caching if available.

### 3. Brief-rules enforcement

`scripts/brief-rules.sh` appends a project rules block to every brief:

```markdown
<!-- orch-rules project=<P> sha=<sha256 of body> rules=<sha256 of RULES.md> -->
Project <P>. Agent cap <CAP>. Issues: <issue repo>.

<contents of RULES.md without its first heading>
<!-- /orch-rules -->
```

If the harness supports pre-tool hooks or launch wrappers, validate that every `orch-*` launch prompt contains both markers and that the body's SHA-256 matches `sha=` (and optionally that `rules=` matches the current `RULES.md` when `ORCH_BRIEF_CHECK_SHA=1`). If the harness has no hooks, enforce this in the coordinator's launch step.

### 4. Designer gate

`orch-designer` is strictly user-invoked per task. If the harness supports prompt and pre-tool hooks, block `*-designer` launches unless the user explicitly requested the designer in a message of their own in that session (one approval per launch, with a short retry window and an expiration TTL). Otherwise, enforce the rule via coordinator instructions and never auto-select the design tier.

### 5. Harness primitive mapping

Document how generic actions in `SKILL.md`, `references/coordinator-rules.md`, and `references/agent-rules.md` map to your harness's tools:

- **Launch subagent** (background by default; foreground in non-interactive/headless mode)
- **Message a running subagent** (by agent ID, for follow-ups and urgent corrections)
- **Stop a subagent or background task** (cleaning up leftover timers/watchers)
- **Ask the user** (question picker / interactive prompt)
- **List / message peer sessions** (coordinating across sessions on the same machine)
- **Language server / code intelligence** (definitions, references, diagnostics)
- **Deferred tool / MCP loading** (if MCP servers or tools are lazy-loaded)

### 6. Paths and sibling skills

- **Skill location:** Core scripts resolve paths relative to `$(dirname "$0")/..` so the skill can live in any directory (`~/.agents/skills/orchestrate`, `~/.claude/skills/orchestrate`, `~/.gemini/config/skills/orchestrate`, etc.).
- **Worktrees:** `scripts/lib.sh` defaults `ORCH_WORKTREES` to `<repo>/.worktrees` (falling back to `<repo>/.claude/worktrees` only if that directory already exists). Set `ORCH_WORKTREES` in `~/.config/orchestrate/<project>.env` if your harness expects a different path.
- **Sibling skills:** Document where companion skills (`euhedral-style`, `optimizing-performance`) live in your harness so briefs and rules can reference them.
