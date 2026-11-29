#!/usr/bin/env bash
# init.sh [<work dir>]: set a repo up for the orchestrate workflow in one command.
#   (work dir default: ~/.local/share/orchestrate/<project>; scratch, coord and build targets live there)
#   1. ~/.config/orchestrate/<project>.env  - the per-machine config (never in the repo); the integration
#      branch is the remote's default branch, the gate and local checks are guessed from the build files
#   2. <work>/coord/RULES.md                - the project's own rules, a skeleton to fill with its facts
#   (the four shared orch-* role definitions are the same for every project and configured once via your
#   harness adapter under adapters/; see adapters/README.md)
# Rerunning is safe: an existing config or RULES.md is kept as it is. Env overrides: ORCH_PROJECT (the
# config name and, under euhedral/, the default issue project; default the repo's basename), ORCH_GATE, ORCH_LOCAL_CHECKS.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "init: run inside the repo" >&2; exit 1; }
root=$(dirname "$common")
name=${ORCH_PROJECT:-$(basename "$root")}
work=${1:-${XDG_DATA_HOME:-$HOME/.local/share}/orchestrate/$name}
cfg=$HOME/.config/orchestrate/$name.env

# The gitea remote's default branch (origin only when there is no gitea remote), else the current one.
remote=origin; git -C "$root" remote | grep -qx gitea && remote=gitea
branch=$(git -C "$root" symbolic-ref --short "refs/remotes/$remote/HEAD" 2>/dev/null | sed "s|^$remote/||") || true
[ -n "$branch" ] || branch=$(git -C "$root" branch --show-current)

# Gate (the coordinator's, at the merge) and local checks (an implementer's, before a push), by build system.
guess_gate() {
  local r=$1
  if [ -f "$r/Cargo.toml" ]; then
    echo "cargo fmt --all --check && cargo clippy --workspace --all-targets -- -D warnings && cargo test --workspace"
    echo "cargo fmt --all, cargo clippy -D warnings, cargo test -p <changed crate>"
  elif [ -f "$r/go.mod" ]; then
    echo 'test -z "$(gofmt -l .)" && go vet ./... && go test ./...'
    echo "gofmt -w on changed files, go vet ./..., go test ./<changed package>/..."
  elif [ -x "$r/gradlew" ]; then
    echo "./gradlew check"
    echo "./gradlew :<changed module>:test"
  elif [ -f "$r/package.json" ]; then
    local lint=""; grep -q '"lint"' "$r/package.json" && lint="npm run lint && "
    echo "${lint}npm test"
    echo "${lint:+npm run lint, }npm test -- <changed area>"
  elif [ -f "$r/pyproject.toml" ] || [ -f "$r/setup.py" ]; then
    local lint=""; grep -qs 'ruff' "$r/pyproject.toml" && lint="ruff check . && ruff format --check . && "
    echo "${lint}python -m pytest -q"
    echo "${lint:+ruff check and ruff format on changed files, }python -m pytest -q tests/<changed tests>"
  elif [ -f "$r/Makefile" ] && grep -q '^test:' "$r/Makefile"; then
    echo "make test"
    echo "make test (or the target for the changed part)"
  else
    echo ""
    echo ""
  fi
}
{ read -r gate; read -r checks; } < <(guess_gate "$root")
gate=${ORCH_GATE:-$gate}; checks=${ORCH_LOCAL_CHECKS:-$checks}

mkdir -p "$(dirname "$cfg")"
if [ -e "$cfg" ]; then
  echo "config kept: $cfg"
else
  esc() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }
  sed -e "s|{{PROJECT}}|$(esc "$name")|g" -e "s|{{REPO}}|$(esc "$root")|g" -e "s|{{WORK}}|$(esc "$work")|g" \
      -e "s|{{SUFFIX}}|$(date +%s | tail -c 9)|g" -e "s|{{BRANCH}}|$(esc "$branch")|g" \
      -e "s|{{GATE}}|$(esc "$gate")|g" -e "s|{{LOCAL_CHECKS}}|$(esc "$checks")|g" \
      "$here/../assets/orchestrate.env" > "$cfg"
  echo "wrote $cfg (integration branch $branch; gate: ${gate:-none guessed, set ORCH_GATE})"
fi

# shellcheck disable=SC1090
. "$cfg"
work=${ORCH_WORK:-$work}; coord=${ORCH_COORD:-$work/coord}
mkdir -p "$coord" "${ORCH_TARGETS:-$work/targets}"
rules=$coord/RULES.md
if [ -e "$rules" ]; then
  echo "rules kept: $rules"
else
  esc() { printf '%s' "$1" | sed -e 's/[\\&|]/\\&/g'; }
  sed -e "s|{{PROJECT}}|$(esc "$name")|g" -e "s|{{HEAVY_PREFIX}}|$(esc "${ORCH_HEAVY_PREFIX:-none}")|g" \
      -e "s|{{GATE}}|$(esc "${ORCH_GATE:-not set}")|g" "$here/../assets/RULES.md.template" > "$rules"
  [ -n "${ORCH_LOCAL_CHECKS:-}" ] && sed -i "s|^\*\*Local checks.\*\* (the exact commands|**Local checks.** $(esc "$ORCH_LOCAL_CHECKS"). (the exact commands|" "$rules"
  echo "seeded $rules"
fi

# Agent worktrees live inside the repo by default: keep them out of git status without a commit.
wts=${ORCH_WORKTREES:-}
if [ -z "$wts" ]; then
  if [ -d "${ORCH_REPO:-$root}/.claude/worktrees" ] && [ ! -d "${ORCH_REPO:-$root}/.worktrees" ]; then
    wts=${ORCH_REPO:-$root}/.claude/worktrees
  else
    wts=${ORCH_REPO:-$root}/.worktrees
  fi
fi
case $wts in "$root"/*)
  rel=/${wts#"$root"/}/
  if ! git -C "$root" check-ignore -q "${wts#"$root"/}/x" 2>/dev/null; then
    echo "$rel" >> "$common/info/exclude"; echo "ignored $rel in $common/info/exclude"
  fi ;;
esac

echo "issue project: ${ORCH_ISSUE_PROJECT:-euhedral/$name}"
echo "next: fill $rules with $name's facts and then new-task.sh <task> (its brief ends with the rules block that brief-rules.sh renders from RULES.md)"; echo "(check $cfg too)"
echo "set ORCH_AGENT_SUFFIX in $cfg to the first 8 characters of the coordinator's session id (it holds a timestamp now): agent names are <task>-<suffix>, and unique names are a global rule"
echo "configure your harness adapter once for all projects (see $here/../adapters/README.md; for Claude Code, run $here/../adapters/claude-code/make-agent-types.sh)"
