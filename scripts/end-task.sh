#!/usr/bin/env bash
# end-task.sh [--dry-run] [--sweep-unmarked] (<task> | --sweep | --full): remove a finished task's worktree, scratch
# dir and every build target it left. Refuses a dirty worktree. Every run also sweeps what earlier tasks left (see
# "Stale sweep" below: what is done or merged goes, whatever its age), the merged task branches on the remote
# included; --sweep runs only the sweep.
#   --dry-run         print what would be removed, remove nothing. With --full it lists everything a full cleanup
#                     would remove.
#   --sweep-unmarked  also remove top-level folders of ORCH_WORK that lack the .orch-scratch marker, when no branch
#                     <prefix><folder> is left unmerged (all but coord, targets and folders holding .orch-keep). This
#                     deletes shared data kept in the work dir too: never the default, only when asked for.
#   --full            the full cleanup: --sweep with --sweep-unmarked.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
dry=0; unmarked=0; task=""; sweep_only=0
for a in "$@"; do
  case $a in
    --dry-run) dry=1 ;;
    --sweep-unmarked) unmarked=1 ;;
    --sweep) sweep_only=1 ;;
    --full) sweep_only=1; unmarked=1 ;;
    -*) echo "end-task: unknown option $a" >&2; exit 2 ;;
    *) [ -z "$task" ] || { echo "end-task: one task only" >&2; exit 2; }; task=$a ;;
  esac
done
{ [ -n "$task" ] && [ "$sweep_only" = 0 ]; } || { [ -z "$task" ] && [ "$sweep_only" = 1 ]; } ||
  { echo "usage: end-task.sh [--dry-run] [--sweep-unmarked] (<task> | --sweep | --full)" >&2; exit 2; }
W=""; [ "$dry" = 1 ] && W="would have " && echo "dry run: nothing is removed"
# x CMD...: run CMD, or in a dry run do nothing and succeed.
x() { [ "$dry" = 1 ] || "$@"; }
wt=$ORCH_WORKTREES/${task:-.orch-no-task}
removed_wts=""   # worktrees removed (or, in a dry run, that would be): no longer live
# A folder holding a .orch-keep file, and everything inside it, is never removed, whoever runs this and with whatever
# flags (shared data, the CI's dependency folder): not by gone(), not by a worktree remove. kept_why PATH prints why
# PATH is kept: a .orch-keep in PATH or in a folder above it, or (PATH is a folder) in a folder up to three levels
# below it, which removing PATH would take with it. A link is judged by where it sits, not by what it names.
kept_why() {
  local d k
  if [ -L "$1" ]; then d=$(dirname -- "$1"); else d=$1; fi
  d=$(readlink -f -- "$d") || return 1
  while :; do
    [ -e "$d/.orch-keep" ] && { echo "marked .orch-keep${d:+ ($d)}"; return 0; }
    [ "$d" = / ] || [ -z "$d" ] && break
    d=$(dirname -- "$d")
  done
  if [ ! -L "$1" ] && [ -d "$1" ]; then
    k=$(find "$1" -mindepth 2 -maxdepth 4 -name .orch-keep -print -quit 2>/dev/null || true)
    [ -n "$k" ] && { echo "holds a folder marked .orch-keep ($(dirname -- "$k"))"; return 0; }
  fi
  return 1
}
gone() {
  local why
  if why=$(kept_why "$1"); then echo "kept $1: $why"; return 0; fi
  if [ -L "$1" ]; then printf '%s%s  %s\n' "${W:+would remove }" "link" "$1"; [ "$dry" = 1 ] || rm -f -- "$1"; return 0; fi
  printf '%s%s  %s\n' "${W:+would remove }" "$(du -sh "$1" | cut -f1)" "$1"; [ "$dry" = 1 ] && return 0; chmod -R u+w "$1" 2>/dev/null || true; rm -rf "$1"
}
# wt_gone PATH [--force]: remove a worktree unless kept_why keeps it; records it (also by its real path) as removed.
wt_gone() {
  local why
  if why=$(kept_why "$1"); then echo "kept worktree $1: $why"; return 1; fi
  x git -C "$ORCH_REPO" worktree remove ${2:+"$2"} "$1" || return 1
  removed_wts+="$1"$'\n'"$(readlink -f -- "$1" 2>/dev/null || true)"$'\n'
}
# Bazel (forge build/CONTRACTS.md, C9): each workspace has its own server and output base under the machine rc's
# output user root (<root>/<md5 of the workspace's real path>), which names the workspace in DO_NOT_BUILD_HERE.
bazel_root=$( { sed -n 's/^startup --output_user_root=//p' "$HOME/.bazelrc" 2>/dev/null || true; } | tail -1)
bazel_base=""
if [ -e "$wt" ]; then
  dirty=$(git -C "$wt" status --short | grep -vc '^??' || true)
  [ "$dirty" = 0 ] || { echo "worktree $wt has $dirty uncommitted changes; not removing" >&2; exit 1; }
  if [ -n "$bazel_root" ] && { [ -e "$wt/MODULE.bazel" ] || [ -e "$wt/REPO.bazel" ]; }; then
    bazel_base=$bazel_root/$(cd "$wt" && pwd -P | tr -d '\n' | md5sum | cut -c1-32)
    if [ -d "$bazel_base/server" ]; then x eval '(cd "$wt" && bazel shutdown >/dev/null 2>&1)' && echo "${W}stopped the bazel server of $wt"; fi
  fi
  wt_gone "$wt" && echo "${W}removed worktree $wt"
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
if [ "$sweep" = 1 ]; then while IFS=$'\t' read -r w h b; do
  [ -n "$w" ] && [ -d "$w" ] && [ -n "$b" ] || continue
  [ "$w" = "$ORCH_REPO" ] || [ "$w" = "$ORCH_INTEGRATION_WORKTREE" ] && continue
  case $w in "$ORCH_WORKTREES"/* | "$ORCH_WORK"/* | "$ORCH_TASK_SCRATCH"/*) ;; *) continue ;; esac
  branch_done "${b#refs/heads/}" || continue
  clean "$w" || { echo "kept worktree $w: uncommitted changes"; continue; }
  [ -z "$(git -C "$w" status --porcelain 2>/dev/null)" ] || { echo "kept worktree $w: untracked files"; continue; }
  if wt_gone "$w"; then echo "${W}removed worktree $w (merged)"; fi
done < <(g worktree list --porcelain | awk '/^worktree /{w=substr($0,10)} /^HEAD /{h=$2} /^branch /{b=substr($0,8)} /^detached/{b=""} /^$/{print w"\t"h"\t"b; w=h=b=""}'); fi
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
    # A link to a folder (an old path kept for a reader that still uses it) is never swept: the folder it names is
    # judged where it lives.
    [ -L "$s" ] && continue
    # The task being ended is removed below, with its briefs.
    [ -n "$task" ] && [ "$n" = "$task" ] && continue
    if [ -e "$s/.orch-scratch" ]; then
      br=$(head -1 "$s/.orch-scratch")
      [ -n "$br" ] || { echo "kept $s: a branchless job's scratch (end-task.sh $n removes it)"; continue; }
    elif [ "$unmarked" = 1 ] && [ "$r" = "$ORCH_WORK" ]; then
      br=$ORCH_BRANCH_PREFIX$base
    else
      continue
    fi
    [ -e "$s/.orch-keep" ] && { echo "kept $s: marked .orch-keep"; continue; }
    live_wt "$ORCH_WORKTREES/$n" || live_wt "$ORCH_WORKTREES/$base" && { echo "kept $s: its worktree is live"; continue; }
    done_branch "$br" || { echo "kept $s: branch $br is not merged"; continue; }
    # A done task's review or gate checkouts inside its scratch go with it, unless they hold uncommitted changes.
    keep=0
    while read -r iw; do
      [ -n "$iw" ] || continue
      clean "$iw" || { echo "kept $s: $iw has uncommitted changes"; keep=1; continue; }
      if wt_gone "$iw" --force; then echo "${W}removed worktree $iw (in done scratch)"; else keep=1; fi
    done < <(g worktree list --porcelain | sed -n "s|^worktree \($s/.*\)|\1|p")
    [ "$keep" = 0 ] && gone "$s"
  done
done
fi
# Task branches with no worktree whose work is merged.
if [ "$sweep" = 1 ]; then while read -r b; do
  b=${b#refs/heads/}
  [ -n "$b" ] && [ "$b" != "$ORCH_BRANCH_PREFIX$task" ] || continue
  # Skip a branch still checked out in a worktree this run kept (git refuses to delete it anyway).
  bw=$(g worktree list --porcelain | awk -v r="branch refs/heads/$b" '/^worktree /{w=substr($0,10)} $0==r{print w}')
  [ -n "$bw" ] && live_wt "$bw" && continue
  if branch_done "$b" && x g branch -D "$b" >/dev/null; then echo "${W}deleted branch $b (merged)"; fi
done < <(g for-each-ref --format='%(refname)' "refs/heads/$ORCH_BRANCH_PREFIX"); fi
# Task branches on the remote whose work is merged into the integration branch there. Kept: the integration branch,
# any branch in ORCH_KEEP_BRANCHES (space-separated), a branch an open pull request uses as head or base (pr-branches;
# a stack's lower branch is a base), one whose tip is the integration head (no work of its own yet), one whose local
# branch of the same name holds unmerged work, and one checked out in a worktree this run keeps. When the open pull
# requests cannot be read, nothing is deleted on the remote. A branch the forge protects is refused and kept.
# Only a remote on the forge is swept (its URL starts with the forge's: FORGE_URL, else the first line of
# ~/.config/forge/url), and the pull requests read are that remote's own repo (OWNER/REPO from its URL): a mirror
# such as GitHub is never pushed to. ORCH_PR_BRANCHES replaces the pr-branches command (for the tests only).
if [ "$sweep" = 1 ]; then
  forge=${FORGE_URL:-$(head -1 "$HOME/.config/forge/url" 2>/dev/null || true)}; forge=${forge%/}
  rurl=$(g remote get-url "$remote" 2>/dev/null || true)
  rrepo=""; [ -n "$forge" ] && case $rurl in "$forge"/*/*) rrepo=${rurl#"$forge"/}; rrepo=${rrepo%.git} ;; esac
  if [ -z "$rrepo" ] || [[ ! $rrepo =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; then
    echo "remote branches: skipped: $remote ($rurl) is not a repo on the forge (${forge:-no forge URL})" >&2
  elif ! pr_used=$(${ORCH_PR_BRANCHES:-"$(dirname "$0")/pr-branches"} "$rrepo"); then
    echo "remote branches: skipped: the open pull requests of $rrepo could not be read" >&2
  else
    int_tip=$(g rev-parse "refs/remotes/$int_ref")
    # The delete is leased on the sha this run fetched: a branch pushed to since then is refused and kept.
    while read -r rb; do
      rb=${rb#refs/remotes/}; b=${rb#"$remote"/}
      [ -n "$b" ] && [ "$b" != "$ORCH_INTEGRATION_BRANCH" ] || continue
      case " ${ORCH_KEEP_BRANCHES:-} " in *" $b "*) continue ;; esac
      if grep -qxF -- "$b" <<<"$pr_used"; then echo "kept remote branch $b: an open pull request uses it"; continue; fi
      merged "refs/remotes/$rb" || continue
      [ "$(g rev-parse "refs/remotes/$rb")" != "$int_tip" ] || continue
      if g rev-parse -q --verify "refs/heads/$b" >/dev/null && ! merged "refs/heads/$b"; then
        echo "kept remote branch $b: the local branch has unmerged work"; continue
      fi
      bw=$(g worktree list --porcelain | awk -v r="branch refs/heads/$b" '/^worktree /{w=substr($0,10)} $0==r{print w}')
      if [ -n "$bw" ] && live_wt "$bw"; then echo "kept remote branch $b: checked out in $bw"; continue; fi
      sha=$(g rev-parse "refs/remotes/$rb")
      if [ "$dry" = 1 ]; then echo "would have deleted remote branch $remote/$b at $sha (merged)"
      elif g push --quiet --force-with-lease="refs/heads/$b:$sha" "$remote" ":refs/heads/$b" 2>/dev/null; then
        echo "deleted remote branch $remote/$b at $sha (merged)"
      else echo "kept remote branch $b: $remote refused the delete (protected, or pushed to since the fetch)"; fi
    done < <(g for-each-ref --format='%(refname)' "refs/remotes/$remote/$ORCH_BRANCH_PREFIX")
  fi
fi
if [ -n "$bazel_base" ] && [ -d "$bazel_base" ]; then gone "$bazel_base"; fi
# Output bases of any workspace that no longer exists (worktrees removed by hand, review worktrees in scratch).
if [ -n "$bazel_root" ] && [ -d "$bazel_root" ]; then
  for m in "$bazel_root"/*/DO_NOT_BUILD_HERE; do
    [ -f "$m" ] || continue; ws=$(head -1 "$m"); b=$(dirname "$m")
    # A workspace this run removed (or, in a dry run, would) counts as gone, so the dry run lists its base too.
    { [ -n "$ws" ] && { [ ! -d "$ws" ] || grep -qxF -- "$ws" <<<"$removed_wts"; }; } || continue
    if [ -f "$b/server/server.pid.txt" ] && [ "$dry" = 0 ]; then kill "$(cat "$b/server/server.pid.txt")" 2>/dev/null && sleep 2 || true; fi
    gone "$b"
  done
fi
# The task's scratch, its review's scratch and its briefs go with it.
if [ -n "$task" ]; then
  seen=""
  for d in "$ORCH_WORK/$task" "$ORCH_TASK_SCRATCH/$task" "$ORCH_TASK_SCRATCH/review-$task"; do
    [ -e "$d" ] && [ "$d" != "$seen" ] && gone "$d"; seen=$d
  done
  for f in "$ORCH_COORD/$task-brief.md" "$ORCH_COORD/$task"-{review,run,design}-brief.md; do [ -e "$f" ] && gone "$f"; done
fi
# Build targets: the task's own and every <task>-* beside it (revert copies, base builds), unless the name
# belongs to another live task (its worktree is still there, e.g. ending "attn" keeps "attn-next-main").
live() { local w n; for w in "$ORCH_WORKTREES"/*; do n=$(basename "$w"); live_wt "$w" && [ "$n" != "$task" ] && { [ "$1" = "$n" ] || [[ $1 == "$n"-* ]]; } && return 0; done; return 1; }
if [ -n "$task" ]; then for d in "$ORCH_TARGETS/$task" "$ORCH_TARGETS/$task"-*; do
  [ -e "$d" ] || continue
  if [ "$d" != "$ORCH_TARGETS/$task" ] && live "$(basename "$d")"; then echo "kept $d: another live task's"; continue; fi
  gone "$d"
done; fi
# Cargo targets left inside the task's and its review's scratch on the work drive (ORCH_SCRATCH): every
# directory holding a CACHEDIR.TAG goes; logs and notes stay.
if [ -n "${ORCH_SCRATCH:-}" ] && [ -n "$task" ]; then
  for s in "$ORCH_SCRATCH/$task" "$ORCH_SCRATCH/$task-review" "$ORCH_SCRATCH/review-$task"; do
    [ -d "$s" ] || continue
    { find "$s" -name CACHEDIR.TAG -printf '%h\n' 2>/dev/null || true; } | sort -u | while read -r t; do if [ -e "$t" ]; then gone "$t"; fi; done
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
