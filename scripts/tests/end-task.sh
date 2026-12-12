#!/usr/bin/env bash
# Tests of end-task.sh on a throwaway repo, work dir, forge remote and Bazel root. Nothing outside the temp dir is
# read or written: HOME is a fresh directory there, the forge is a folder of bare repos (FORGE_URL), and the open pull
# requests come from a stand-in for pr-branches (ORCH_PR_BRANCHES). No test sleeps or reaches a network.
#
#   end-task.sh            needs FORGE_TEST_DIR or TMPDIR for its temp dir (refuses without one)
set -euo pipefail
root=${FORGE_TEST_DIR:-${TMPDIR:-}}
[ -n "$root" ] || { echo "end-task tests: set FORGE_TEST_DIR or TMPDIR" >&2; exit 2; }
mkdir -p "$root"
T=$(mktemp -d "$root/end-task-test.XXXXXX"); T=$(readlink -f "$T")
trap 'chmod -R u+w "$T" 2>/dev/null || true; rm -rf "$T"' EXIT
script=$(readlink -f "$(dirname "$0")/../end-task.sh")
PASS=0 FAIL=0 CUR=""
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL [$CUR] $*"; }
has() { grep -qF -- "$2" "$1" && ok || bad "$(basename "$1") lacks '$2'"; }
lacks() { if grep -qF -- "$2" "$1"; then bad "$(basename "$1") has '$2'"; else ok; fi; }
exists() { [ -e "$1" ] || [ -L "$1" ] && ok || bad "$1 is gone"; }
absent() { [ ! -e "$1" ] && [ ! -L "$1" ] && ok || bad "$1 is still there"; }

export HOME=$T/home GIT_CONFIG_NOSYSTEM=1 GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@t GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@t
mkdir -p "$HOME" "$T/bazel" "$T/forge/o"
printf 'startup --output_user_root=%s/bazel\n' "$T" >"$HOME/.bazelrc"
export FORGE_URL=$T/forge ORCH_REMOTE=gitea ORCH_CONFIG=$T/cfg.env ORCH_PR_BRANCHES=$T/pr-branches
printf '#!/bin/sh\necho arch/in-pr\necho main\n' >"$T/pr-branches"; chmod +x "$T/pr-branches"
W=$T/work R=$T/repo
mkdir -p "$W/coord" "$W/targets"
cat >"$T/cfg.env" <<EOF
ORCH_PROJECT=t
ORCH_REPO=$R
ORCH_INTEGRATION_BRANCH=main
ORCH_WORK=$W
ORCH_SCRATCH=$W
ORCH_WORKTREES=$R/.worktrees
ORCH_BRANCH_PREFIX=arch/
EOF
git init -q --bare "$T/forge/o/r.git"; git init -q --bare "$T/mirror.git"
git init -q -b main "$R"; g() { git -C "$R" "$@"; }
g commit -q --allow-empty -m base
g remote add gitea "$T/forge/o/r.git"; g remote add mirror "$T/mirror.git"
# task BRANCH merged|open: a branch with a commit of its own, merged into main or not, pushed to both remotes.
task() {
  g branch "$1" main; g commit -q --allow-empty -m "$1"; g update-ref "refs/heads/$1" HEAD 2>/dev/null || true
  g checkout -q "$1"; g commit -q --allow-empty -m "work on $1"; g checkout -q main
  [ "$2" = merged ] && g merge -q --no-ff -m "merge $1" "$1"
  g push -q gitea "$1"; g push -q mirror "$1"
}
task arch/merged merged; task arch/in-pr merged; task arch/kept-wt merged; task arch/open open
g push -q gitea main; g push -q mirror main
g branch arch/at-tip main; g push -q gitea arch/at-tip; merged_sha=$(g rev-parse arch/merged)
g fetch -q gitea; g fetch -q mirror

# Kept data: a .orch-keep folder holding a merged clean worktree and an old cargo target; a done scratch holding a kept
# folder; a link named after a task that points at a read-only tree.
mkdir -p "$W/shared/build/target" "$T/data/ro/sub"
touch "$W/shared/.orch-keep" "$W/shared/build/target/.rustc_info.json"
touch -d '2 days ago' "$W/shared/build/target/.rustc_info.json" "$W/shared/build/target" "$W/shared/build"
g worktree add -q "$W/shared/wt" arch/kept-wt
mkdir -p "$W/done/inner"; echo arch/merged >"$W/done/.orch-scratch"; touch "$W/done/inner/.orch-keep"
mkdir -p "$W/plain"; echo arch/merged >"$W/plain/.orch-scratch"
chmod 500 "$T/data/ro/sub" "$T/data/ro"; ln -s "$T/data/ro" "$W/linked"
# A Bazel output base whose workspace is a worktree the sweep removes.
g worktree add -q "$R/.worktrees/merged" arch/merged 2>/dev/null || g worktree add -q "$R/.worktrees/merged" --detach arch/merged
g -C "$R/.worktrees/merged" checkout -q arch/merged 2>/dev/null || true
mkdir -p "$T/bazel/base1"; readlink -f "$R/.worktrees/merged" >"$T/bazel/base1/DO_NOT_BUILD_HERE"

CUR="the dry run of --full lists what the real run removes, and both end"
(cd "$R" && "$script" --dry-run --full) >"$T/dry" 2>&1 || bad "dry run exit $?"
has "$T/dry" "done"
has "$T/dry" "would remove"
has "$T/dry" "$T/bazel/base1"
(cd "$R" && "$script" --full) >"$T/real" 2>&1 || bad "real run exit $?"
has "$T/real" "done"
dl=$( { grep -E '^(would remove|would have)' "$T/dry" | sed -E 's/^would (remove|have) //; s/^[^ ]+  //' || true; } | sort)
rl=$( { grep -E '^([0-9.]+[KMGT]?|link|removed|deleted|stopped)' "$T/real" | sed -E 's/^[^ ]+  //' || true; } | sort)
[ "$dl" = "$rl" ] && ok || bad "dry and real differ: $(diff <(echo "$dl") <(echo "$rl") | tr '\n' ' ')"

CUR="a .orch-keep folder keeps everything inside it"
exists "$W/shared/build/target"; exists "$W/shared/wt"; exists "$W/shared/.orch-keep"
exists "$W/done/inner/.orch-keep"; has "$T/real" "kept $W/done: holds a folder marked .orch-keep"
absent "$W/plain"

CUR="the sweep leaves a link alone; ending it by name removes only the link"
exists "$W/linked"
(cd "$R" && "$script" linked) >"$T/link" 2>&1 || bad "exit $?"
absent "$W/linked"; exists "$T/data/ro/sub"
[ "$(stat -c %a "$T/data/ro")" = 500 ] && ok || bad "the link's target was made writable"

CUR="the remote sweep deletes only merged task branches no open PR uses, on the forge only"
rb() { git --git-dir="$1" rev-parse -q --verify "refs/heads/$2" >/dev/null; }
rb "$T/forge/o/r.git" arch/merged && bad "arch/merged not deleted" || ok
rb "$T/forge/o/r.git" arch/in-pr && ok || bad "a branch an open PR uses was deleted"
rb "$T/forge/o/r.git" arch/open && ok || bad "an unmerged branch was deleted"
rb "$T/forge/o/r.git" arch/at-tip && ok || bad "a branch at the integration tip was deleted"
rb "$T/forge/o/r.git" main && ok || bad "main was deleted"
has "$T/real" "kept remote branch arch/in-pr: an open pull request uses it"
(cd "$R" && ORCH_REMOTE=mirror "$script" --dry-run --sweep) >"$T/mirror" 2>&1 || true
has "$T/mirror" "remote branches: skipped: mirror"
rb "$T/mirror.git" arch/merged && ok || bad "a branch on a mirror was deleted"

CUR="a failed read of the open PRs deletes nothing on the remote"
g push -q gitea "$merged_sha:refs/heads/arch/merged"; g fetch -q gitea
(cd "$R" && ORCH_PR_BRANCHES=false "$script" --sweep) >"$T/nopr" 2>&1 || true
has "$T/nopr" "could not be read"; rb "$T/forge/o/r.git" arch/merged && ok || bad "deleted without the PR list"

CUR="an unmerged last task branch without a worktree does not end the run early"
g branch -q arch/zz-open arch/open
(cd "$R" && "$script" --dry-run --sweep) >"$T/last" 2>&1 || bad "exit $?"
has "$T/last" "done"

echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
