#!/usr/bin/env bash
# new-brief.sh <review|run|design> <task> [<head>]: render a brief for a review, a runner job or a design from
# its template (assets/review-brief.md, runner-brief.md, design-brief.md) to <coord>/<task>-<kind>-brief.md and
# print the path. The project's rules block (brief-rules.sh) ends it, and its first line names this copy, so an
# agent re-reads it after a compaction. Fill the placeholders' hints, then pass the file's text as the Agent
# prompt: brief-check.sh refuses an orch-* launch whose prompt lacks the rules block. An existing file is kept.
# The agent name in the brief and in a review's created-by footer is <kind>-<task>-<suffix> (e.g. review-subtract-9d7f26cc),
# never the implementer's <task>-<suffix>: names must be unique.
# <head> (review only): the commit or ref reviewed; default the task's branch. The implementer's brief is made
# by new-task.sh. A design brief names a worktree and branch: run new-task.sh <task> first to make them. This script
# makes the scratch dir the brief names (mkdir -p).
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
kind=${1:?kind: review, run or design}; task=${2:?task name}; head=${3:-}
case $kind in review | run | design) ;; *) echo "new-brief: kind must be review, run or design" >&2; exit 2 ;; esac
case $kind in run) tpl=runner-brief.md ;; *) tpl=$kind-brief.md ;; esac
tpl=$(dirname "$0")/../assets/$tpl
[ -r "$tpl" ] || { echo "new-brief: no template $tpl" >&2; exit 1; }
case $kind in review) scratch=$ORCH_TASK_SCRATCH/review-$task ;; *) scratch=$ORCH_TASK_SCRATCH/$task ;; esac
mkdir -p "$ORCH_COORD" "$scratch"
# Marks it as task scratch (only marked dirs are ever swept by end-task.sh). A review's names the reviewed branch, so
# it goes when that merges; a job's keeps the branch new-task.sh wrote, or stays empty for a job with no branch,
# which end-task.sh <task> removes.
if [ "$kind" = review ]; then printf '%s\n' "$ORCH_BRANCH_PREFIX$task" > "$scratch/.orch-scratch"
elif [ ! -e "$scratch/.orch-scratch" ]; then : > "$scratch/.orch-scratch"; fi
brief=$ORCH_COORD/$task-$kind-brief.md
[ -e "$brief" ] && { echo "new-brief: $brief exists" >&2; exit 1; }
branch=$ORCH_BRANCH_PREFIX$task
rules=$("$(dirname "$0")/brief-rules.sh")
orch_fill "$tpl" "TASK=$task" "BRANCH=$branch" "BASE=$ORCH_INTEGRATION_BRANCH" "HEAD=${head:-$branch}" \
  "WORKTREE=$ORCH_WORKTREES/$task" "SCRATCH=$scratch" "TARGET=$ORCH_TARGETS/$task" \
  "AGENT=$kind-$task-$ORCH_AGENT_SUFFIX" "PROJECT=$ORCH_PROJECT" "BRIEF=$brief" "PROJECT_RULES=$rules" > "$brief"
echo "$brief"
