# Claude Code Adapter for `orchestrate`

This adapter binds the generic `orchestrate` skill to Claude Code.

## Installation

1. Install the skill at `~/.claude/skills/orchestrate`.
2. Generate the four shared agent types once for all projects:
   ```bash
   ~/.claude/skills/orchestrate/adapters/claude-code/make-agent-types.sh
   ```
   (Compatibility wrapper also available at `scripts/make-agent-types.sh`.)
   This writes `~/.claude/agents/orch-{implementer,reviewer,runner,designer}.md`. The first file in a new `~/.claude/agents` directory loads only after a Claude Code restart; later edits are picked up automatically. If the `orch-*` types are not yet listed in the `Agent` tool, restart the session (or, if that cannot wait, launch `general-purpose` with `model` and `effort` set and paste `references/agent-rules.md` above the brief).
3. Wire the hooks in `~/.claude/settings.json`:
   - `UserPromptSubmit`: `adapters/claude-code/designer-gate.sh prompt`
   - `PreToolUse` on `Agent|Task|Workflow`: `adapters/claude-code/designer-gate.sh tool`
   - `PreToolUse` on `Agent|Task`: `adapters/claude-code/brief-check.sh`
   (Existing settings pointing at `scripts/designer-gate.sh` and `scripts/brief-check.sh` continue to work via compatibility wrappers.)

## Model Tier Mapping

Configured in `make-agent-types.sh` and overridable via `~/.config/orchestrate/agents.env` (or `ORCH_AGENTS_ENV`):

| Role | Env var | Default model | Default effort |
| --- | --- | --- | --- |
| `orch-runner` | `ORCH_LIGHT_MODEL` / `ORCH_LIGHT_EFFORT` | `haiku` | (model default) |
| `orch-implementer` | `ORCH_IMPL_MODEL` / `ORCH_IMPL_EFFORT` | `sonnet` | `medium` |
| `orch-reviewer` | `ORCH_REVIEW_MODEL` / `ORCH_REVIEW_EFFORT` | `opus` | `high` |
| `orch-designer` | `ORCH_DESIGN_MODEL` / `ORCH_DESIGN_EFFORT` | `fable` | `high` |

Escalation after more than two reviews with MED-or-higher fixes launches `orch-implementer` with `model: opus`.

## Context Hygiene and Runtime Settings

`make-agent-types.sh` configures each agent type with:
- `omitClaudeMd: true` (strips global/project `CLAUDE.md`, skills, and plugins; `references/agent-rules.md` is embedded in the agent body so it survives compaction).
- `autoCompactWindow: 200000` (`ORCH_COMPACT_WINDOW`), matching the ~150k follow-up threshold.
- `experimental.cacheTtl: 1h` (`ORCH_CACHE_TTL`).
- Scoped tools (`Read`, `Edit`, `Write`, `Bash`, `Monitor`, `TaskStop`, `ToolSearch`, `LSP`, `SubagentHandback`; `orch-reviewer` omits `Edit`/`Write`; `orch-designer` adds `WebSearch`/`WebFetch`) and scoped MCP servers (`ORCH_AGENT_MCP`, default `gitea system-arbiter openviking`, rendered as `mcp__<server>__*`).

## Harness Primitive Mapping

| Generic action | Claude Code primitive |
| --- | --- |
| Global agent instructions | `~/.claude/CLAUDE.md` |
| Launch subagent | `Agent` tool with `subagent_type: orch-<role>` (background by default; foreground in `claude -p` headless sessions) |
| Follow-up message | `SendMessage` to the agent ID returned by `Agent` (not the `<task>-<suffix>` name) |
| Stop background task / watcher | `TaskStop` (and `Monitor` for background watchers) |
| Ask the user | `AskUserQuestion` |
| List / message peer sessions | `ListAgents` and `SendMessage` |
| Load deferred tools / MCP | `ToolSearch` (e.g. `select:LSP`, `mcp__gitea__*`) |
| Background shell timeout | Default 30 minutes unless `timeout` is passed (e.g. `timeout: 7200000` for long `system-run` device runs) |
| Companion skills | `~/.claude/skills/euhedral-style/SKILL.md`, `~/.claude/skills/optimizing-performance/SKILL.md` |

## Claude Code-Specific Notes

- **Write-after-Read:** `new-task.sh` writes the brief skeleton to disk. Claude Code's `Write` tool refuses to overwrite a file not `Read` in the current conversation, so `Read` the skeleton before writing the filled brief, and launch the agent in a later turn after `Write` succeeds.
- **Workflow scripts:** `brief-check.sh` does not inspect `Workflow` scripts (pass them rendered briefs); `designer-gate.sh` inspects `Agent`, `Task`, and `Workflow`.
- **Designer trigger words:** `designer-gate.sh prompt` recognizes `designer` and `fable` (case-insensitive) in the user's message.
