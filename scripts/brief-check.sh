#!/usr/bin/env bash
# brief-check.sh: a Claude Code PreToolUse hook (in ~/.claude/settings.json, on Agent|Task, beside
# designer-gate.sh tool). The shared orch-* agent types carry only the general rules; the project's rules ride
# in the brief. This hook refuses a launch of an orch-* type whose prompt lacks the rules block that
# brief-rules.sh prints (its marker line starts "<!-- orch-rules "), or whose block is cut off (no end marker
# "<!-- /orch-rules -->") or differs from what was rendered (the marker's sha is of the lines between the two
# markers; no env lookup needed), and says to render the brief with
# new-task.sh or new-brief.sh. Every other agent type passes untouched, so does a message to a running agent
# (SendMessage is another tool), and a Workflow script is not checked: pass it rendered briefs.
# Optional, off by default: ORCH_BRIEF_CHECK_SHA=1 also refuses a prompt whose marker rules= differs from the
# sha256 of that project's current RULES.md (stale rules; ORCH_CONFIG_DIR, default ~/.config/orchestrate,
# holds <project>.env, found case-insensitively, which names ORCH_COORD or ORCH_WORK).
# Deny-only: it reads the hook's JSON on stdin, prints nothing unless it denies, and never fails the call on
# its own errors (no jq, broken JSON, an unreadable file): a broken check must not block ordinary agents.
set -u
command -v jq >/dev/null || exit 0
input=$(cat)
tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null) || exit 0
case $tool in Agent | Task) ;; *) exit 0 ;; esac
type=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // ""' 2>/dev/null) || exit 0
case $(printf '%s' "$type" | tr '[:upper:]' '[:lower:]') in orch-*) ;; *) exit 0 ;; esac
prompt=$(printf '%s' "$input" | jq -r '.tool_input.prompt // ""' 2>/dev/null) || exit 0

deny() {
  jq -n --arg t "$type" --arg why "$1" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
    permissionDecisionReason: ("Refused by the brief check: " + $why + " The agent type \($t) carries only the general rules; the project'"'"'s rules ride in the brief. Render the brief with scripts/new-task.sh (an implementer) or scripts/new-brief.sh (a review, runner or design), and pass its text as the prompt.")}}' 2>/dev/null
  exit 0
}

marker=$(printf '%s\n' "$prompt" | grep -m1 '^<!-- orch-rules ' || true)
[ -n "$marker" ] || deny "the prompt has no project rules block (the line <!-- orch-rules project=... sha=... -->)."
printf '%s\n' "$prompt" | grep -qx '<!-- /orch-rules -->' || deny "the project rules block has no end marker (<!-- /orch-rules -->): it was cut off."
psha=$(printf '%s' "$marker" | sed -n 's/.* sha=\([0-9a-f]*\) .*/\1/p')
bsha=$(printf '%s\n' "$prompt" | awk '/^<!-- orch-rules /{f=1;next} /^<!-- \/orch-rules -->$/{exit} f' |
  awk 'NF{while(n>0){print "";n--}print;next}{n++}' | sha256sum 2>/dev/null | cut -d' ' -f1)
[ -n "$bsha" ] || exit 0
[ "$bsha" = "$psha" ] || deny "the rules block in the prompt is not the one that was rendered (truncated, summarized or edited)."

if [ "${ORCH_BRIEF_CHECK_SHA:-}" = 1 ]; then
  project=$(printf '%s' "$marker" | sed -n 's/.* project=\([A-Za-z0-9_.-]*\) .*/\1/p')
  rsha=$(printf '%s' "$marker" | sed -n 's/.* rules=\([0-9a-f]*\) .*/\1/p')
  [ -n "$project" ] && [ -n "$rsha" ] || exit 0
  cfg=""; for f in "${ORCH_CONFIG_DIR:-$HOME/.config/orchestrate}"/*.env; do n=${f##*/}; if [ "${n,,}" = "${project,,}.env" ]; then cfg=$f; break; fi; done
  [ -n "$cfg" ] && [ -r "$cfg" ] || exit 0
  coord=$( (. "$cfg" >/dev/null 2>&1; printf '%s' "${ORCH_COORD:-${ORCH_WORK:+$ORCH_WORK/coord}}") ) || exit 0
  [ -n "$coord" ] && [ -r "$coord/RULES.md" ] || exit 0
  cur=$(sha256sum -- "$coord/RULES.md" 2>/dev/null | cut -d' ' -f1)
  [ -n "$cur" ] || exit 0
  [ "$cur" = "$rsha" ] || deny "the rules block is stale: $project's RULES.md has changed since the brief was rendered."
fi
exit 0
