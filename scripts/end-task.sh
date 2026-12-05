#!/usr/bin/env bash
# end-task.sh [--dry-run] [--sweep-unmarked] (<task> | --sweep): remove a finished task's worktree, scratch dir and
# every build target it left. Refuses a dirty worktree. Every run also sweeps what earlier tasks left (see "Stale
# sweep" below); --sweep runs only the sweep.
#   --dry-run         print what would be removed, remove nothing.
#   --sweep-unmarked  also remove every idle top-level folder of ORCH_WORK that lacks the .orch-scratch marker (all
#                     but coord, targets and folders holding .orch-keep). This deletes shared data kept in the work
#                     dir too: never the default, only when asked for.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
dry=0; unmarked=0; task=""; sweep_only=0
for a in "$@"; do
  case $a in
    --dry-run) dry=1 ;;
    --sweep-unmarked) unmarked=1 ;;
    --sweep) sweep_only=1 ;;
    -*) echo "end-task: unknown option $a" >&2; exit 2 ;;
    *) [ -z "$task" ] || { echo "end-task: one task only" >&2; exit 2; }; task=$a ;;
  esac
done
{ [ -n "$task" ] && [ "$sweep_only" = 0 ]; } || { [ -z "$task" ] && [ "$sweep_only" = 1 ]; } ||
  { echo "usage: end-task.sh [--dry-run] [--sweep-unmarked] (<task> | --sweep)" >&2; exit 2; }
W=""; [ "$dry" = 1 ] && W="would have " && echo "dry run: nothing is removed"
# x CMD...: run CMD, or in a dry run do nothing and succeed.
x() { [ "$dry" = 1 ] || "$@"; }
wt=$ORCH_WORKTREES/${task:-.orch-no-task}
removed_wts=""   # worktrees removed (or, in a dry run, that would be): no longer live
gone() { printf '%s%s  %s\n' "${W:+would remove }" "$(du -sh "$1" | cut -f1)" "$1"; [ "$dry" = 1 ] && return 0; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"; }
# Bazel (forge build/CONTRACTS.md, C9): each workspace has its own server and output base under the machine rc's
# output user root (<root>/<md5 of the workspace's real path>), which names the workspace in DO_NOT_BUILD_HERE.
bazel_root=$(sed -n 's/^startup --output_user_root=//p' "$HOME/.bazelrc" 2>/dev/null | tail -1)
bazel_base=""
if [ -e "$wt" ]; then
  dirty=$(git -C "$wt" status --short | grep -vc '^??' || true)
  [ "$dirty" = 0 ] || { echo "worktree $wt has $dirty uncommitted changes; not removing" >&2; exit 1; }
  if [ -n "$bazel_root" ] && { [ -e "$wt/MODULE.bazel" ] || [ -e "$wt/REPO.bazel" ]; }; then
    bazel_base=$bazel_root/$(cd "$wt" && pwd -P | tr -d '\n' | md5sum | cut -c1-32)
    if [ -d "$bazel_base/server" ]; then x eval '(cd "$wt" && bazel shutdown >/dev/null 2>&1)' && echo "${W}stopped the bazel server of $wt"; fi
  fi
  x git -C "$ORCH_REPO" worktree remove "$wt" && echo "${W}removed worktree $wt"; removed_wts+="$wt"$'\n'
fi
# Stale sweep: what tasks ended by hand (or never ended) leave behind. "Stale" means nothing in it was written in the
# last ORCH_STALE_HOURS (default 24). Merged and pushed work is judged against the remote, since the local
# integration branch is not kept current: ORCH_REMOTE (default the remote of the integration branch's upstream).
stale_h=${ORCH_STALE_HOURS:-24}
remote=${ORCH_REMOTE:-$( { git -C "$ORCH_REPO" rev-parse --abbrev-ref "$ORCH_INTEGRATION_BRANCH@{u}" 2>/dev/null || true; } | cut -d/ -f1)}
[ -n "$remote" ] || echo "sweep: no ORCH_REMOTE and no upstream for $ORCH_INTEGRATION_BRANCH; trying origin" >&2
git -C "$ORCH_REPO" fetch --quiet --prune "${remote:-origin}" 2>/dev/null || echo "sweep: fetch of ${remote:-origin} failed; judging against the last fetch" >&2
stale() { [ -z "$(find "$1" -mindepth 1 -newermt "-$stale_h hours" -print -quit 2>/dev/null)" ]; }
on_remote() { [ -n "$(git -C "$ORCH_REPO" for-each-ref --contains "$1" --format=x refs/remotes/ 2>/dev/null | head -1)" ]; }
clean() { [ -z "$(git -C "$1" status --porcelain --untracked-files=no 2>/dev/null)" ]; }
while IFS=$'\t' read -r w h b; do
  [ -n "$w" ] && [ -d "$w" ] || continue
  [ "$w" = "$ORCH_REPO" ] || [ "$w" = "$ORCH_INTEGRATION_WORKTREE" ] && continue
  case $w in "$ORCH_WORKTREES"/* | "$ORCH_WORK"/* | "${ORCH_SCRATCH:-$ORCH_WORK}"/*) ;; *) continue ;; esac
  stale "$w" || continue
  clean "$w" || { echo "kept worktree $w: uncommitted changes"; continue; }
  # A task worktree goes once its commits are on the remote; a detached one (a review's or a gate's checkout) holds no work.
  if [ -n "$b" ] && ! on_remote "$h"; then echo "kept worktree $w: ${b#refs/heads/} has commits on no remote"; continue; fi
  # git refuses a worktree with untracked files without --force, which is never used.
  [ -z "$(git -C "$w" status --porcelain 2>/dev/null)" ] || { echo "kept worktree $w: untracked files"; continue; }
  x git -C "$ORCH_REPO" worktree remove "$w" && echo "${W}removed stale worktree $w" && removed_wts+="$w"$'\n'
  if [ -n "$b" ] && git -C "$ORCH_REPO" rev-parse -q --verify "$b" >/dev/null && on_remote "$b"; then
    x git -C "$ORCH_REPO" branch -D "${b#refs/heads/}" >/dev/null && echo "${W}deleted branch ${b#refs/heads/} (on the remote)"
  fi
done < <(git -C "$ORCH_REPO" worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^HEAD /{h=$2} /^branch /{b=substr($0,8)} /^detached/{b=""} /^$/{print w"\t"h"\t"b; w=h=b=""}')
# Task branches left with no worktree whose commits are on the remote.
git -C "$ORCH_REPO" for-each-ref --format='%(refname:short)' "refs/heads/$ORCH_BRANCH_PREFIX" | while read -r b; do
  [ -n "$b" ] && [ "$b" != "$ORCH_BRANCH_PREFIX$task" ] || continue
  git -C "$ORCH_REPO" worktree list --porcelain | grep -qx "branch refs/heads/$b" && continue
  on_remote "refs/heads/$b" && x git -C "$ORCH_REPO" branch -D "$b" >/dev/null && echo "${W}deleted branch $b (on the remote, no worktree)"
done
# Task scratch: only directories the scripts made for a task (new-task.sh and new-brief.sh write .orch-scratch into
# them) are ever removed whole, once stale and their task has no worktree. Nothing is removed by elimination: a
# directory without the marker (shared data, caches, anything a person or another tool put there) is never touched,
# unless --sweep-unmarked asks for the old sweep by elimination.
[ "$unmarked" = 1 ] && echo "sweep-unmarked: every idle folder in $ORCH_WORK goes except coord, targets, live tasks' and .orch-keep ones" >&2
live_wt() { [ -d "$1" ] && ! grep -qxF "$1" <<<"$removed_wts"; }
for s in "$ORCH_WORK"/*/; do
  s=${s%/}; n=$(basename "$s"); b=${n#review-}; b=${b%-review}
  [ "$s" = "$ORCH_COORD" ] || [ "$s" = "$ORCH_TARGETS" ] && continue
  [ -e "$s/.orch-scratch" ] || [ "$unmarked" = 1 ] || continue
  [ -e "$s/.orch-keep" ] || live_wt "$ORCH_WORKTREES/$n" || live_wt "$ORCH_WORKTREES/$b" && continue
  [ -n "$(git -C "$ORCH_REPO" worktree list --porcelain | sed -n "s|^worktree \($s/.*\)|\1|p" | head -1)" ] && { echo "kept $s: holds a worktree"; continue; }
  stale "$s" && gone "$s"
done
if [ -n "$bazel_base" ] && [ -d "$bazel_base" ]; then gone "$bazel_base"; fi
# Output bases of any workspace that no longer exists (worktrees removed by hand, review worktrees in scratch).
if [ -n "$bazel_root" ] && [ -d "$bazel_root" ]; then
  for m in "$bazel_root"/*/DO_NOT_BUILD_HERE; do
    [ -f "$m" ] || continue; ws=$(head -1 "$m"); b=$(dirname "$m")
    { [ -n "$ws" ] && [ ! -d "$ws" ]; } || continue
    if [ -f "$b/server/server.pid.txt" ] && [ "$dry" = 0 ]; then kill "$(cat "$b/server/server.pid.txt")" 2>/dev/null && sleep 2 || true; fi
    gone "$b"
  done
fi
[ -n "$task" ] && [ -e "$ORCH_WORK/$task" ] && gone "$ORCH_WORK/$task"
# Build targets: the task's own and every <task>-* beside it (revert copies, base builds), unless the name
# belongs to another live task (its worktree is still there, e.g. ending "attn" keeps "attn-next-main").
live() { local w n; for w in "$ORCH_WORKTREES"/*; do n=$(basename "$w"); live_wt "$w" && [ "$n" != "$task" ] && { [ "$1" = "$n" ] || [[ $1 == "$n"-* ]]; } && return 0; done; return 1; }
[ -n "$task" ] && for d in "$ORCH_TARGETS/$task" "$ORCH_TARGETS/$task"-*; do
  [ -e "$d" ] || continue
  if [ "$d" != "$ORCH_TARGETS/$task" ] && live "$(basename "$d")"; then echo "kept $d: another live task's"; continue; fi
  gone "$d"
done
# Cargo targets left inside the task's and its review's scratch on the work drive (ORCH_SCRATCH): every
# directory holding a CACHEDIR.TAG goes; logs and notes stay.
if [ -n "${ORCH_SCRATCH:-}" ] && [ -n "$task" ]; then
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
x git -C "$ORCH_REPO" worktree prune
# The task branch goes too once it is merged into the integration branch (git branch -d refuses otherwise).
branch=$ORCH_BRANCH_PREFIX$task
if [ -n "$task" ] && git -C "$ORCH_REPO" rev-parse -q --verify "refs/heads/$branch" >/dev/null; then
  if git -C "$ORCH_REPO" merge-base --is-ancestor "$branch" "$ORCH_INTEGRATION_BRANCH" ||
    { [ -n "$remote" ] && git -C "$ORCH_REPO" merge-base --is-ancestor "$branch" "$remote/$ORCH_INTEGRATION_BRANCH" 2>/dev/null; }; then
    x git -C "$ORCH_REPO" branch -D "$branch" >/dev/null && echo "${W}deleted merged branch $branch"
  else
    echo "kept branch $branch: not merged into $ORCH_INTEGRATION_BRANCH"
  fi
fi
echo done
