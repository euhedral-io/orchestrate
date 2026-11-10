#!/usr/bin/env bash
# init.sh [<work dir>]: write ~/.config/orchestrate/<project>.env for this repo and seed its coord dir.
set -euo pipefail
common=$(git rev-parse --path-format=absolute --git-common-dir) || { echo "run inside the repo" >&2; exit 1; }; root=$(dirname "$common")
name=${ORCH_PROJECT:-$(basename "$root")}; work=${1:-$HOME/work/$name}
cfg=$HOME/.config/orchestrate/$name.env; mkdir -p "$(dirname "$cfg")"
if [ -e "$cfg" ]; then echo "config exists: $cfg"; else
  sed -e "s|{{PROJECT}}|$name|g" -e "s|{{REPO}}|$root|g" -e "s|{{WORK}}|$work|g" -e "s|{{SUFFIX}}|$(date +%s | tail -c 9)|g" \
    "$(dirname "$0")/../assets/orchestrate.env" > "$cfg"; echo "wrote $cfg (edit its values)"; fi
. "$cfg"; work=${ORCH_WORK:-$work}; coord=${ORCH_COORD:-$work/coord}; mkdir -p "$coord" "${ORCH_TARGETS:-$work/targets}"
for f in RULES.md; do [ -e "$coord/$f" ] || { sed "s|{{PROJECT}}|$name|g" "$(dirname "$0")/../assets/$f.template" > "$coord/$f"; echo "seeded $coord/$f"; }; done
echo "next: edit $cfg and $coord/RULES.md; run scripts/make-agents.sh (the agent types, rerun after each RULES edit; restart Claude Code after the first run); then scripts/new-task.sh <task>"
