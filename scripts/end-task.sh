#!/usr/bin/env bash
# end-task.sh <task>: remove a finished task's worktree, scratch dir and target. Refuses a dirty worktree.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
task=${1:?task name}; wt=$ORCH_WORKTREES/$task
if [ -e "$wt" ]; then
  dirty=$(git -C "$wt" status --short | grep -vc '^??' || true)
  [ "$dirty" = 0 ] || { echo "worktree $wt has $dirty uncommitted changes; not removing" >&2; exit 1; }
  git -C "$ORCH_REPO" worktree remove "$wt" && echo "removed worktree $wt"
fi
for d in "$ORCH_WORK/$task" "$ORCH_TARGETS/$task"; do
  [ -e "$d" ] && { printf '%s  %s\n' "$(du -sh "$d" | cut -f1)" "$d"; rm -rf "$d"; }
done
git -C "$ORCH_REPO" worktree prune; echo done
