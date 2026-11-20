#!/usr/bin/env bash
# brief-rules.sh: print the project's rules block that ends every brief (the shared orch-* agent types carry
# only the general rules; the project's facts ride in the brief):
#   ## <Project>'s rules (every one applies)
#   <!-- orch-rules project=<P> sha=<sha256 of RULES.md> -->
#   Project <P>. Agent cap <CAP>. Issues: <issue repo>.
#
#   <RULES.md without its first heading>
# The project comes from the env file orch_load reads (ORCH_CONFIG, or ORCH_PROJECT / the repo's name), never
# from the working directory alone. brief-check.sh looks for the marker line; the sha is of the whole file.
set -euo pipefail
. "$(dirname "$0")/lib.sh"; orch_load
rules=$ORCH_COORD/RULES.md
[ -r "$rules" ] || { echo "brief-rules: no project rules file at $rules (run init.sh)" >&2; exit 1; }
sha=$(sha256sum -- "$rules" | cut -d' ' -f1)
printf "## %s's rules (every one applies)\n<!-- orch-rules project=%s sha=%s -->\nProject %s. Agent cap %s. Issues: %s.\n\n" \
  "$ORCH_PROJECT" "$ORCH_PROJECT" "$sha" "$ORCH_PROJECT" "$ORCH_CAP" "$ORCH_ISSUE_PROJECT"
sed '1{/^# /d}' "$rules"
