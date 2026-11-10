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
git -C "$ORCH_REPO" worktree prune
# The task branch goes too once it is merged into the integration branch (git branch -d refuses otherwise).
branch=$ORCH_BRANCH_PREFIX$task
if git -C "$ORCH_REPO" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
  if git -C "$ORCH_REPO" merge-base --is-ancestor "$branch" "$ORCH_INTEGRATION_BRANCH"; then
    git -C "$ORCH_REPO" branch -d "$branch" >/dev/null && echo "deleted merged branch $branch"
  else
    echo "kept branch $branch: not merged into $ORCH_INTEGRATION_BRANCH"
  fi
fi
echo done
