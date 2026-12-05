#!/usr/bin/env bash
# end-task.sh [--dry-run] [--sweep-unmarked] (<task> | --sweep): remove a finished task's worktree, scratch dir and
# every build target it left. Refuses a dirty worktree. Every run also sweeps what earlier tasks left (see "Stale
# sweep" below: what is done or merged goes, whatever its age); --sweep runs only the sweep.
#   --dry-run         print what would be removed, remove nothing.
#   --sweep-unmarked  also remove top-level folders of ORCH_WORK that lack the .orch-scratch marker, when no branch
#                     <prefix><folder> is left unmerged (all but coord, targets and folders holding .orch-keep). This
#                     deletes shared data kept in the work dir too: never the default, only when asked for.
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
# Sweep: what earlier tasks left. Nothing is judged by age. A task's worktree, branch, scratch dirs and briefs go once
# its branch is merged into the integration branch (or the branch is gone: the task was ended); a .orch-keep file
# keeps a scratch dir. Merged is judged against the remote, since the local integration branch is not kept current:
# ORCH_REMOTE (default the remote of the integration branch's upstream).
remote=${ORCH_REMOTE:-$( { git -C "$ORCH_REPO" rev-parse --abbrev-ref "$ORCH_INTEGRATION_BRANCH@{u}" 2>/dev/null || true; } | cut -d/ -f1)}
# Without a known remote nothing can be judged merged (a guessed one may be a stale mirror): no sweep.
sweep=1
if [ -z "$remote" ]; then
  echo "sweep: skipped: set ORCH_REMOTE (the remote that holds the integration branch), or give $ORCH_INTEGRATION_BRANCH an upstream" >&2; sweep=0
elif ! git -C "$ORCH_REPO" fetch --quiet --prune "$remote" 2>/dev/null; then
  echo "sweep: skipped: fetch of $remote failed" >&2; sweep=0
fi
int_ref=$remote/$ORCH_INTEGRATION_BRANCH
[ "$sweep" = 0 ] || git -C "$ORCH_REPO" rev-parse -q --verify "refs/remotes/$int_ref" >/dev/null || { echo "sweep: skipped: no $int_ref" >&2; sweep=0; }
g() { git -C "$ORCH_REPO" "$@"; }
merged() { g merge-base --is-ancestor "$1" "$int_ref" 2>/dev/null; }
# A branch has work of its own once it moved from where it was made (its oldest reflog entry). A fresh branch has
# none, so it is never "merged" just because it starts on the integration branch's head.
moved() {
  local n first; n=$(g reflog show --format=%H "refs/heads/$1" 2>/dev/null | wc -l)
  [ "$n" -gt 0 ] || return 0
  first=$(g rev-parse -q --verify "refs/heads/$1@{$((n - 1))}" 2>/dev/null) || return 0
  [ "$(g rev-parse "refs/heads/$1")" != "$first" ]
}
branch_done() { moved "$1" && merged "refs/heads/$1"; }
clean() { [ -z "$(git -C "$1" status --porcelain --untracked-files=no 2>/dev/null)" ]; }
live_wt() { [ -d "$1" ] && ! grep -qxF "$1" <<<"$removed_wts"; }
# done_branch BRANCH: the work on BRANCH is finished: merged, or the branch is gone (its task was ended).
done_branch() {
  if g rev-parse -q --verify "refs/heads/$1" >/dev/null; then branch_done "$1"
  elif g rev-parse -q --verify "refs/remotes/$remote/$1" >/dev/null; then merged "refs/remotes/$remote/$1"
  else return 0; fi
}
# Worktrees: a task worktree goes once its branch is done. A detached checkout (a job's, a review's or a gate's)
# never goes on its own commit, which may well be the integration head a running job works from; it goes only with
# its done scratch dir (below). Never one with uncommitted changes or untracked files (no --force here).
[ "$sweep" = 1 ] && while IFS=$'\t' read -r w h b; do
  [ -n "$w" ] && [ -d "$w" ] && [ -n "$b" ] || continue
  [ "$w" = "$ORCH_REPO" ] || [ "$w" = "$ORCH_INTEGRATION_WORKTREE" ] && continue
  case $w in "$ORCH_WORKTREES"/* | "$ORCH_WORK"/* | "$ORCH_TASK_SCRATCH"/*) ;; *) continue ;; esac
  branch_done "${b#refs/heads/}" || continue
  clean "$w" || { echo "kept worktree $w: uncommitted changes"; continue; }
  [ -z "$(git -C "$w" status --porcelain 2>/dev/null)" ] || { echo "kept worktree $w: untracked files"; continue; }
  x g worktree remove "$w" && echo "${W}removed worktree $w (merged)" && removed_wts+="$w"$'\n'
done < <(g worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^HEAD /{h=$2} /^branch /{b=substr($0,8)} /^detached/{b=""} /^$/{print w"\t"h"\t"b; w=h=b=""}')
# Task scratch: only directories the scripts made for a task carry .orch-scratch (new-task.sh and new-brief.sh write
# the task's branch into it; a branchless job's marker is empty, and its dir waits for end-task.sh <job>). Nothing is
# removed by elimination: an unmarked directory (shared data, caches, anything a person or another tool put there) is
# never touched, unless --sweep-unmarked asks for the sweep by elimination (work dir only; its branch is taken from
# the folder's name).
[ "$unmarked" = 1 ] && echo "sweep-unmarked: every folder in $ORCH_WORK whose task is done goes, marked or not, except coord, targets and .orch-keep ones" >&2
roots=("$ORCH_WORK"); [ "$ORCH_TASK_SCRATCH" != "$ORCH_WORK" ] && roots+=("$ORCH_TASK_SCRATCH")
if [ "$sweep" = 1 ]; then
# Briefs (<task>-brief.md, <task>-<review|run|design>-brief.md in the coord dir) of tasks that are done. The task's
# scratch marker says which branch (an empty one, a branchless job, waits for end-task.sh <job>); with no marker, only
# a branch <prefix><task> that still exists and is merged says so. A brief that matches neither (a relaunch brief
# under another name, a hand-written one) is kept. Run before the scratch dirs go, while their markers are there.
for f in "$ORCH_COORD"/*-brief.md; do
  [ -f "$f" ] || continue
  n=$(basename "$f" -brief.md); n=${n%-review}; n=${n%-run}; n=${n%-design}
  live_wt "$ORCH_WORKTREES/$n" && continue
  br=$ORCH_BRANCH_PREFIX$n; m=""
  for r in "${roots[@]}"; do [ -e "$r/$n/.orch-scratch" ] && { m=$r/$n/.orch-scratch; break; }; done
  if [ -n "$m" ]; then
    br=$(head -1 "$m"); [ -n "$br" ] || continue
  elif ! g rev-parse -q --verify "refs/heads/$br" >/dev/null && ! g rev-parse -q --verify "refs/remotes/$remote/$br" >/dev/null; then
    continue
  fi
  done_branch "$br" && gone "$f"
done
for r in "${roots[@]}"; do
  for s in "$r"/*/; do
    [ -d "$s" ] || continue
    s=${s%/}; n=$(basename "$s"); base=${n#review-}; base=${base%-review}
    [ "$s" = "$ORCH_COORD" ] || [ "$s" = "$ORCH_TARGETS" ] && continue
    if [ -e "$s/.orch-scratch" ]; then
      br=$(head -1 "$s/.orch-scratch")
      [ -n "$br" ] || continue
    elif [ "$unmarked" = 1 ] && [ "$r" = "$ORCH_WORK" ]; then
      br=$ORCH_BRANCH_PREFIX$base
    else
      continue
    fi
    [ -e "$s/.orch-keep" ] && continue
    live_wt "$ORCH_WORKTREES/$n" || live_wt "$ORCH_WORKTREES/$base" && continue
    done_branch "$br" || continue
    # A done task's review or gate checkouts inside its scratch go with it, unless they hold uncommitted changes.
    keep=0
    while read -r iw; do
      [ -n "$iw" ] || continue
      clean "$iw" || { echo "kept $s: $iw has uncommitted changes"; keep=1; continue; }
      x g worktree remove --force "$iw" && echo "${W}removed worktree $iw (in done scratch)" && removed_wts+="$iw"$'\n'
    done < <(g worktree list --porcelain | sed -n "s|^worktree \($s/.*\)|\1|p")
    [ "$keep" = 0 ] && gone "$s"
  done
done
fi
# Task branches with no worktree whose work is merged.
[ "$sweep" = 1 ] && g for-each-ref --format='%(refname:short)' "refs/heads/$ORCH_BRANCH_PREFIX" | while read -r b; do
  [ -n "$b" ] && [ "$b" != "$ORCH_BRANCH_PREFIX$task" ] || continue
  # Skip a branch still checked out in a worktree this run kept (git refuses to delete it anyway).
  bw=$(g worktree list --porcelain | awk -v r="branch refs/heads/$b" '/^worktree /{w=substr($0,10)} $0==r{print w}')
  [ -n "$bw" ] && live_wt "$bw" && continue
  branch_done "$b" && x g branch -D "$b" >/dev/null && echo "${W}deleted branch $b (merged)"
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
# The task's scratch, its review's scratch and its briefs go with it.
if [ -n "$task" ]; then
  for d in "$ORCH_WORK/$task" "$ORCH_TASK_SCRATCH/$task" "$ORCH_TASK_SCRATCH/review-$task"; do [ -e "$d" ] && gone "$d"; done
  for f in "$ORCH_COORD/$task-brief.md" "$ORCH_COORD/$task"-{review,run,design}-brief.md; do [ -e "$f" ] && gone "$f"; done
fi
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
