# Sourced by the orchestrate scripts: find and load the project config.
# The config lives outside the repo (never a machine path in a repo): ~/.config/orchestrate/<project>.env,
# or the file $ORCH_CONFIG names. <project> is the git root's basename unless ORCH_PROJECT is set.
orch_load() {
  # The config: $ORCH_CONFIG if set, else ~/.config/orchestrate/<project>.env where <project> is the main
  # checkout's basename (git-common-dir is the main .git, so this works from inside a worktree too).
  local cfg=${ORCH_CONFIG:-} root=""
  if [ -z "$cfg" ]; then
    local common; common=$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null) || { echo "orchestrate: not in a git repo and ORCH_CONFIG is unset" >&2; return 1; }
    root=$(dirname "$common"); cfg=$HOME/.config/orchestrate/${ORCH_PROJECT:-$(basename "$root")}.env
  fi
  [ -r "$cfg" ] || { echo "orchestrate: no config at $cfg (run init.sh in the repo first)" >&2; return 1; }
  # shellcheck disable=SC1090
  . "$cfg"
  : "${ORCH_REPO:=${root:?ORCH_REPO must be set in $cfg}}"; : "${ORCH_WORK:?ORCH_WORK (the scratch/targets root) must be set in $cfg}"
  : "${ORCH_COORD:=$ORCH_WORK/coord}"; : "${ORCH_TARGETS:=$ORCH_WORK/targets}"
  # Where task and review scratch dirs are made: the work drive (ORCH_SCRATCH) when set, else the work dir.
  ORCH_TASK_SCRATCH=${ORCH_SCRATCH:-$ORCH_WORK}
  if [ -z "${ORCH_WORKTREES:-}" ]; then
    if [ -d "$ORCH_REPO/.claude/worktrees" ] && [ ! -d "$ORCH_REPO/.worktrees" ]; then
      ORCH_WORKTREES=$ORCH_REPO/.claude/worktrees
    else
      ORCH_WORKTREES=$ORCH_REPO/.worktrees
    fi
  fi
  : "${ORCH_BRANCH_PREFIX:=arch/}"
  : "${ORCH_INTEGRATION_BRANCH:=main}"; : "${ORCH_INTEGRATION_WORKTREE:=$ORCH_REPO}"
  : "${ORCH_AGENT_SUFFIX:=$(whoami)}"; : "${ORCH_CAP:=2}"
  : "${ORCH_ISSUE_PROJECT:=euhedral/${ORCH_PROJECT:-$(basename "$ORCH_REPO")}}"
  export ORCH_ISSUE_PROJECT ORCH_LOCAL_CHECKS ORCH_AGENT_MCP
  export ORCH_REPO ORCH_WORK ORCH_SCRATCH ORCH_TASK_SCRATCH ORCH_COORD ORCH_TARGETS ORCH_WORKTREES ORCH_BRANCH_PREFIX ORCH_INTEGRATION_BRANCH ORCH_INTEGRATION_WORKTREE ORCH_AGENT_SUFFIX ORCH_CAP ORCH_GATE ORCH_DEPLOY ORCH_HEAVY_PREFIX ORCH_PROJECT
  ORCH_PROJECT=${ORCH_PROJECT:-$(basename "$ORCH_REPO")}
}

# orch_fill TEMPLATE KEY=VALUE...: print the template with every {{KEY}} replaced by VALUE, in the order given
# (so list a value that may hold text like {{X}} last). Pure bash: no sed, so a value may hold any character, and
# no temp file. The template's trailing newline is kept.
orch_fill() {
  local s k v out rest kv
  s=$(cat -- "$1"; printf x); s=${s%x}; shift
  for kv in "$@"; do
    k=${kv%%=*}; v=${kv#*=}; out=""; rest=$s
    while [[ $rest == *"{{$k}}"* ]]; do out+=${rest%%"{{$k}}"*}$v; rest=${rest#*"{{$k}}"}; done
    s=$out$rest
  done
  printf '%s' "$s"
}
