#!/usr/bin/env bash
# new-task.sh <task> [<base>]: a worktree, branch, scratch dir and brief skeleton for one agent task.
# base defaults to the integration branch's head in its worktree.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
task=${1:?task name}; base=${2:-}
wt=$ORCH_WORKTREES/$task; branch=$ORCH_BRANCH_PREFIX$task
[ -n "$base" ] || base=$(git -C "$ORCH_INTEGRATION_WORKTREE" rev-parse --short=8 HEAD)
[ -e "$wt" ] && { echo "worktree $wt exists" >&2; exit 1; }
mkdir -p "$ORCH_WORKTREES" "$ORCH_WORK/$task" "$ORCH_COORD"
git -C "$ORCH_REPO" worktree add -q -b "$branch" "$wt" "$base"
brief=$ORCH_COORD/$task-brief.md
[ -e "$brief" ] || sed -e "s|{{TASK}}|$task|g" -e "s|{{BRANCH}}|$branch|g" -e "s|{{BASE}}|$base|g" \
  -e "s|{{WORKTREE}}|$wt|g" -e "s|{{SCRATCH}}|$ORCH_WORK/$task|g" -e "s|{{TARGET}}|$ORCH_TARGETS/$task|g" \
  -e "s|{{AGENT}}|$task-$ORCH_AGENT_SUFFIX|g" -e "s|{{RULES}}|$ORCH_COORD/RULES.md|g" -e "s|{{PROJECT}}|$ORCH_PROJECT|g" \
  -e "s|{{BRIEF}}|$brief|g" -e "s|{{IMPL_TYPE}}|$(printf '%s' "$ORCH_PROJECT" | tr '[:upper:]' '[:lower:]')-implementer|g" \
  "$(dirname "$0")/../assets/brief.md" > "$brief"
printf 'worktree %s on %s at %s\nscratch  %s\ntarget   %s\nagent    %s\nbrief    %s\n' "$wt" "$branch" "$base" "$ORCH_WORK/$task" "$ORCH_TARGETS/$task" "$task-$ORCH_AGENT_SUFFIX" "$brief"
