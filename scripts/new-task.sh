#!/usr/bin/env bash
# new-task.sh <task> [<base>]: a worktree, branch, scratch dir and brief skeleton for one agent task.
# base defaults to the integration branch's head in its worktree. The brief skeleton ends with the project's
# rules block (brief-rules.sh); launch the shared orch-implementer agent type with the filled brief as the prompt.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
task=${1:?task name}; base=${2:-}
wt=$ORCH_WORKTREES/$task; branch=$ORCH_BRANCH_PREFIX$task
[ -n "$base" ] || base=$(git -C "$ORCH_INTEGRATION_WORKTREE" rev-parse --short=8 HEAD)
[ -e "$wt" ] && { echo "worktree $wt exists" >&2; exit 1; }
# the brief ends with the project's rules block (the shared orch-* agent types carry only the general rules);
# render it first, so a missing RULES.md stops the script before it makes a worktree
rules=$("$(dirname "$0")/brief-rules.sh")
scratch=$ORCH_TASK_SCRATCH/$task
mkdir -p "$ORCH_WORKTREES" "$scratch" "$ORCH_COORD"
# Marks it as task scratch (only marked dirs are ever swept by end-task.sh), naming the branch whose merge ends it.
printf '%s\n' "$branch" > "$scratch/.orch-scratch"
git -C "$ORCH_REPO" worktree add -q -b "$branch" "$wt" "$base"
brief=$ORCH_COORD/$task-brief.md
agent_rules=$(cd "$(dirname "$0")/.." && pwd)/references/agent-rules.md
if [ ! -e "$brief" ]; then
  orch_fill "$(dirname "$0")/../assets/brief.md" "TASK=$task" "BRANCH=$branch" "BASE=$base" "WORKTREE=$wt" \
    "SCRATCH=$scratch" "TARGET=$ORCH_TARGETS/$task" "AGENT=$task-$ORCH_AGENT_SUFFIX" "PROJECT=$ORCH_PROJECT" \
    "BRIEF=$brief" "AGENT_RULES=$agent_rules" "PROJECT_RULES=$rules" > "$brief"
fi
printf 'worktree %s on %s at %s\nscratch  %s\ntarget   %s\nagent    %s\nbrief    %s\n' "$wt" "$branch" "$base" "$scratch" "$ORCH_TARGETS/$task" "$task-$ORCH_AGENT_SUFFIX" "$brief"
