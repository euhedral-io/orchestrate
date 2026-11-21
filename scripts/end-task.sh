#!/usr/bin/env bash
# end-task.sh <task>: remove a finished task's worktree, scratch dir and every build target it left. Refuses a dirty worktree.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
task=${1:?task name}; wt=$ORCH_WORKTREES/$task
gone() { printf '%s  %s\n' "$(du -sh "$1" | cut -f1)" "$1"; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }
# Bazel (forge build/CONTRACTS.md, C9): each workspace has its own server and output base under the machine rc's
# output user root (<root>/<md5 of the workspace's real path>), which names the workspace in DO_NOT_BUILD_HERE.
bazel_root=$(sed -n 's/^startup --output_user_root=//p' "$HOME/.bazelrc" 2>/dev/null | tail -1)
bazel_base=""
if [ -e "$wt" ]; then
  dirty=$(git -C "$wt" status --short | grep -vc '^??' || true)
  [ "$dirty" = 0 ] || { echo "worktree $wt has $dirty uncommitted changes; not removing" >&2; exit 1; }
  if [ -n "$bazel_root" ] && { [ -e "$wt/MODULE.bazel" ] || [ -e "$wt/REPO.bazel" ]; }; then
    bazel_base=$bazel_root/$(cd "$wt" && pwd -P | tr -d '\n' | md5sum | cut -c1-32)
    if [ -d "$bazel_base/server" ]; then (cd "$wt" && bazel shutdown >/dev/null 2>&1) && echo "stopped the bazel server of $wt"; fi
  fi
  git -C "$ORCH_REPO" worktree remove "$wt" && echo "removed worktree $wt"
fi
if [ -n "$bazel_base" ] && [ -d "$bazel_base" ]; then gone "$bazel_base"; fi
# Output bases of any workspace that no longer exists (worktrees removed by hand, review worktrees in scratch).
if [ -n "$bazel_root" ] && [ -d "$bazel_root" ]; then
  for m in "$bazel_root"/*/DO_NOT_BUILD_HERE; do
    [ -f "$m" ] || continue; ws=$(head -1 "$m"); b=$(dirname "$m")
    { [ -n "$ws" ] && [ ! -d "$ws" ]; } || continue
    if [ -f "$b/server/server.pid.txt" ]; then kill "$(cat "$b/server/server.pid.txt")" 2>/dev/null && sleep 2 || true; fi
    gone "$b"
  done
fi
[ -e "$ORCH_WORK/$task" ] && gone "$ORCH_WORK/$task"
# Build targets: the task's own and every <task>-* beside it (revert copies, base builds), unless the name
# belongs to another live task (its worktree is still there, e.g. ending "attn" keeps "attn-next-main").
live() { local w n; for w in "$ORCH_WORKTREES"/*; do n=$(basename "$w"); [ -d "$w" ] && [ "$n" != "$task" ] && { [ "$1" = "$n" ] || [[ $1 == "$n"-* ]]; } && return 0; done; return 1; }
for d in "$ORCH_TARGETS/$task" "$ORCH_TARGETS/$task"-*; do
  [ -e "$d" ] || continue
  if [ "$d" != "$ORCH_TARGETS/$task" ] && live "$(basename "$d")"; then echo "kept $d: another live task's"; continue; fi
  gone "$d"
done
# Cargo targets left inside the task's and its review's scratch on the work drive (ORCH_SCRATCH): every
# directory holding a CACHEDIR.TAG goes; logs and notes stay.
if [ -n "${ORCH_SCRATCH:-}" ]; then
  for s in "$ORCH_SCRATCH/$task" "$ORCH_SCRATCH/$task-review" "$ORCH_SCRATCH/review-$task"; do
    [ -d "$s" ] || continue
    { find "$s" -name CACHEDIR.TAG -printf '%h\n' 2>/dev/null || true; } | sort -u | while read -r t; do [ -e "$t" ] && gone "$t"; done
  done
fi
# Old build targets from earlier tasks accumulate (reviews, gates, tasks ended by hand). Every target under
# ORCH_TARGETS whose name belongs to no live task (worktree) goes too, as does every cargo target in a scratch
# directory under ORCH_SCRATCH whose name belongs to no live task. The integration worktree's target ("next") is live.
# A target written in the last hour is kept: a gate or comparison may still be running from it.
recent() { [ -n "$(find "$1" -maxdepth 3 -mmin -60 -print -quit 2>/dev/null)" ]; }
for d in "$ORCH_TARGETS"/*; do
  [ -d "$d" ] || continue; n=$(basename "$d")
  { live "$n" || live "${n#review-}"; } && continue
  # A comparison's frozen builds (a paired gate's arms) are written once and read for hours: they carry a .orch-keep file.
  if [ -e "$d/.orch-keep" ]; then echo "kept $d: marked .orch-keep"; continue; fi
  if recent "$d"; then echo "kept $d: written in the last hour"; continue; fi
  gone "$d"
done
if [ -n "${ORCH_SCRATCH:-}" ] && [ -d "$ORCH_SCRATCH" ]; then
  for s in "$ORCH_SCRATCH"/*/; do
    s=${s%/}; n=$(basename "$s"); b=${n#review-}; b=${b%-review}
    [ "$s" = "$ORCH_TARGETS" ] && continue
    { live "$n" || live "$b"; } && continue
    # Only cargo targets (they hold .rustc_info.json); other caches stay.
    { find "$s" -maxdepth 4 -name .rustc_info.json -printf '%h\n' 2>/dev/null || true; } | sort -u | while read -r t; do
      if recent "$t"; then echo "kept $t: written in the last hour"; else gone "$t"; fi
    done
  done
fi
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
