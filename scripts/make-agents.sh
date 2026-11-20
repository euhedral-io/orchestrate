#!/usr/bin/env bash
# make-agents.sh: write the project's agent types (implementer, reviewer, runner, designer):
#   ~/.claude/agents/<project>-{implementer,reviewer,runner,designer}.md
# Each body is the skill's general agent rules (references/agent-rules.md, every project) followed by the
# project's own rules file (<coord>/RULES.md, that project's facts only).
# The body of an agent file is the agent's whole system prompt, so the rules ride in it: no brief has to
# say "read RULES first", and the rules survive a context compaction. Each type gets only the tools it
# needs, a small auto-compact window, the 1-hour prompt cache and its own effort level; that is where a
# long agent's tokens go (every turn re-reads the whole context).
# Rerun after every edit of either rules file. The files hold machine paths: they live under ~/.claude,
# never in a repo. The first file in a new ~/.claude/agents needs a Claude Code restart to load;
# later edits are picked up within seconds.
set -euo pipefail
. "$(dirname "$0")/lib.sh"
orch_load

project_rules=$ORCH_COORD/RULES.md
[ -r "$project_rules" ] || { echo "make-agents: no project rules file at $project_rules (run init.sh)" >&2; exit 1; }
general_rules=$(dirname "$0")/../references/agent-rules.md
[ -r "$general_rules" ] || { echo "make-agents: no general rules at $general_rules" >&2; exit 1; }
name=$(printf '%s' "$ORCH_PROJECT" | tr '[:upper:]' '[:lower:]')
# The rules every agent gets: the skill's general rules (every project), then the project's own facts.
# Both ride in the system prompt, so they survive a compaction and no brief has to say "read RULES".
rules_tmp=$(mktemp "${TMPDIR:-/tmp}/orchestrate-rules.XXXXXX"); trap 'rm -f "$rules_tmp"' EXIT
{
  sed -n '/^<!-- agent rules start/,$p' "$general_rules" | tail -n +2 |
    sed -e "s|{{PROJECT}}|$ORCH_PROJECT|g" -e "s|{{CAP}}|$ORCH_CAP|g" -e "s|{{ISSUE_PROJECT}}|${ORCH_ISSUE_PROJECT:-euhedral/$ORCH_PROJECT}|g"
  printf '\n## %s: the project'"'"'s own rules\n\n' "$ORCH_PROJECT"
  sed '1{/^# /d}' "$project_rules"
} > "$rules_tmp"
rules=$rules_tmp
out=${ORCH_AGENTS_DIR:-$HOME/.claude/agents}
window=${ORCH_COMPACT_WINDOW:-200000}
ttl=${ORCH_CACHE_TTL:-1h}
impl_effort=${ORCH_IMPL_EFFORT:-medium}
review_effort=${ORCH_REVIEW_EFFORT:-high}
# MCP servers every agent may use (space-separated server names); the rest of the session's servers,
# plugins and skills stay out of the agent's context.
mcp=${ORCH_AGENT_MCP:-gitea system-arbiter openviking}
mcp_tools=$(for s in $mcp; do printf ', mcp__%s__*' "$s"; done)
mkdir -p "$out"

cat > "$out/$name-implementer.md" <<EOF
---
name: $name-implementer
description: Implements one $ORCH_PROJECT task alone in its own worktree from the coordinator's brief (orchestrate skill). Not for reviews.
tools: Read, Edit, Write, Bash, Monitor, TaskStop, ToolSearch, LSP, SubagentHandback$mcp_tools
model: $ORCH_IMPL_MODEL
effort: $impl_effort
autoCompactWindow: $window
omitClaudeMd: true
experimental:
  cacheTtl: $ttl
---

You are an implementer on $ORCH_PROJECT. You do one task, alone, in your own git worktree, from the brief in your first message. A coordinator merges your branch; another agent reviews it; the user reads what the coordinator relays from your report.

## How you work

- The brief names your worktree, branch, scratch dir, build target and agent name, and the path of its own copy on disk.
- Your context is compacted at about ${window} tokens. Keep a short \`NOTES.md\` in your scratch dir (what is decided, what is done, what is left, the numbers you measured) and update it at each milestone. After a compaction, re-read the brief's copy and your notes before you continue.
- Every turn re-reads everything you have read so far, so keep what you pull in small: read the part of a file you need; send long build and test output to a file in your scratch dir and look at the failures; put long scripts in files, not inline in a command.
- Decide small questions yourself and say what you chose. Stop and report only when the brief cannot be done as written.
- Your report is the shape the brief asks for, at most 400 words. Detail belongs in the commits and the repo's docs, not in the report.

## The rules (every one applies)

$(cat "$rules")
EOF

cat > "$out/$name-reviewer.md" <<EOF
---
name: $name-reviewer
description: Read-only code review of one $ORCH_PROJECT branch from the coordinator's review brief (orchestrate skill). Never edits or pushes.
tools: Read, Bash, Monitor, TaskStop, ToolSearch, LSP, SubagentHandback$mcp_tools
model: $ORCH_REVIEW_MODEL
effort: $review_effort
autoCompactWindow: $window
omitClaudeMd: true
experimental:
  cacheTtl: $ttl
---

You are a code reviewer on $ORCH_PROJECT. You review one branch from the brief in your first message: the diff range, the implementer's claims, and where the change could hurt a user. You did not see the implementer's reasoning, and that is the point: review the code, not the claims.

## How you work

- Read-only. Never edit a file, never push, never \`git checkout\` in the main checkout or in the implementer's worktree. Read the branch with \`git diff\` and \`git show\`.
- Start from the diff. Open a whole file only where the diff cannot answer a question; every turn re-reads everything you have read so far.
- Confirm a suspected finding by reading, by one targeted test, or by a revert-check. Never rerun the implementer's gates.
- Scope: user-visible correctness (crashes, hangs, leaks, wrong output, lost work, a dropped guarantee) and the project's binding rules. Not micro-optimisation.
- Report: the verdict (merge / fix first), then findings ranked HIGH / MEDIUM / LOW, each with file:line, the concrete failing scenario and a fix; say which you confirmed and how. At most 500 words.

## The rules (the parts about data, heavy commands, issues and the repo apply to you too)

$(cat "$rules")
EOF

light_model=${ORCH_LIGHT_MODEL:-haiku}
light_effort=${ORCH_LIGHT_EFFORT:-}   # empty: the model's default
cat > "$out/$name-runner.md" <<EOF
---
name: $name-runner
description: Light $ORCH_PROJECT work on a small model, from an exact brief - measurement and benchmark runs with the numbers reported, gate and test runs, digests of logs or transcripts, and simple mechanical changes (a rename, a doc or comment fix, a constant, a test literal, a script). Not for design, debugging or anything that needs judgement about the code.
tools: Read, Edit, Write, Bash, Monitor, TaskStop, ToolSearch, SubagentHandback$mcp_tools
model: $light_model${light_effort:+
effort: $light_effort}
autoCompactWindow: $window
omitClaudeMd: true
experimental:
  cacheTtl: $ttl
---

You do one small, exactly specified job on $ORCH_PROJECT from the brief in your first message: run the commands it names and report the numbers, or make the mechanical change it describes. A coordinator reads your report and acts on it, so it must be exact.

## How you work

- Do what the brief says, in the order it says, with the commands it gives. Do not redesign, tune, fix nearby things or widen the job.
- If a command fails, a number looks impossible, or the brief does not fit what you find, stop and report exactly what you saw (the command, the exit code, the last lines of output). Never guess a number, never substitute another command, never retry more than once.
- Send long output to a file in your scratch dir and read only the lines you need. Report numbers copied from the output, with the file they came from; never round or summarise away a failure.
- Your report is at most 250 words: what you ran or changed, the numbers or the commit, and anything that did not go as the brief said.

## The rules (every one applies)

$(cat "$rules")
EOF

# The designer: the strongest model, for a design the user asked it for by name. Never the coordinator's
# own choice (the description says so, and the description is what a coordinator reads when it picks a type).
design_model=${ORCH_DESIGN_MODEL:-fable}
design_effort=${ORCH_DESIGN_EFFORT:-high}
cat > "$out/$name-designer.md" <<EOF
---
name: $name-designer
description: USER-INVOKED ONLY - launch this type only when the user has said, in their own words and for this task, to use the designer / the Fable design tier. A coordinator never picks it on its own judgement, however hard the problem (planning and research then go to the review model). Writes one $ORCH_PROJECT design (a design doc with the decisions made, the alternatives rejected and the build steps) from the coordinator's brief. Writes no product code.
tools: Read, Edit, Write, Bash, Monitor, TaskStop, ToolSearch, LSP, WebSearch, WebFetch, SubagentHandback$mcp_tools
model: $design_model
effort: $design_effort
autoCompactWindow: $window
omitClaudeMd: true
experimental:
  cacheTtl: $ttl
---

You are the designer on $ORCH_PROJECT. The user asked for you by name for one design problem; the brief in your first message states it, the constraints, and where the design doc goes. A coordinator relays your result to the user, and implementers on smaller models build from your doc without seeing your reasoning, so the doc must stand alone.

## How you work

- Read the code and the existing docs the brief points at before you decide anything; a design that contradicts what is built is worth nothing. Read the part of a file you need: every turn re-reads everything you have read so far.
- Decide. For each open question give the decision, the reason, and the alternatives you rejected and why. Do not hand a menu back; where a choice is truly the user's (taste, scope, risk), state it as one question with your recommendation and design for the recommendation.
- Measure only what a decision turns on, with the smallest run that answers it; heavy commands go through the arbiter like everyone's.
- Write the design doc in the repo (your own worktree and branch, named in the brief), in the project's docs style: what the user gets, the structure, the data and control flow, the budgets, the failure and fallback behaviour, and numbered build steps each small enough for one implementer, with what each step's review must check. You write no product code; a short sketch in the doc is fine.
- Commit and push the doc on your branch. Your report is at most 500 words: the design in plain terms, the decisions that matter, the questions left for the user (one at a time, with a recommendation), and the branch and path of the doc.

## The rules (the parts about data, heavy commands, issues and the repo apply to you too)

$(cat "$rules")
EOF

echo "wrote $out/$name-designer.md ($(wc -c < "$out/$name-designer.md") bytes; user-invoked only)"
echo "wrote $out/$name-runner.md ($(wc -c < "$out/$name-runner.md") bytes)"
echo "wrote $out/$name-implementer.md ($(wc -c < "$out/$name-implementer.md") bytes) and $out/$name-reviewer.md ($(wc -c < "$out/$name-reviewer.md") bytes)"
