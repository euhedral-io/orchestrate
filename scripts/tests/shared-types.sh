#!/usr/bin/env bash
# Tests of the shared agent types and what rides with them: designer-gate.sh, brief-check.sh, brief-rules.sh,
# new-brief.sh, new-task.sh, orch_fill (lib.sh), make-agent-types.sh.
#
#   shared-types.sh [GROUP]...        groups: gate check render types (default: all)
#
# Needs FORGE_TEST_DIR or TMPDIR (a directory for the temp files; never /tmp by default); with neither it refuses
# (exit 2). Every script runs under "env -i" with only PATH (real binaries first, never a mise shim), HOME (a fresh
# directory), TMPDIR and what the case sets, against a fixture repo, env file and RULES.md made in the temp dir.
# SCRIPTS_DIR: the scripts under test (default: the parent directory; point it at a mutated copy to see a group fail).
# No test reaches the network, the real ~/.claude, ~/.config or any project's files.
case $- in *x*) echo "shared-types.sh: do not run under xtrace" >&2; exit 2 ;; esac
root=${FORGE_TEST_DIR:-${TMPDIR:-}}
[ -n "$root" ] || { echo "shared-types.sh: set TMPDIR or FORGE_TEST_DIR to a directory for the temp files" >&2; exit 2; }
case $root in /*) ;; *) root=$PWD/$root ;; esac
mkdir -p -- "$root" || exit 2
W=$(mktemp -d "$root/shared-types-test.XXXXXX") && [ -d "$W" ] || { echo "shared-types.sh: cannot make a temp dir in $root" >&2; exit 2; }
trap 'rm -rf -- "$W"' EXIT
here=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
S=$(readlink -f -- "${SCRIPTS_DIR:-$here/..}")
SAFE_PATH=/usr/bin:/bin
mkdir -p "$W/home" "$W/tmp" "$W/gate" "$W/cfg" "$W/emptybin"

PASS=0 FAIL=0 CUR=""
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL [$CUR] $*"; }
# check DESC CMD...: ok when the command succeeds
check() { local d=$1; shift; if "$@" >/dev/null 2>&1; then ok; else bad "$d"; fi; }
has() { grep -qF -- "$2" "$1" 2>/dev/null && ok || bad "$1 lacks '$2'"; }
hasnt() { if grep -qF -- "$2" "$1" 2>/dev/null; then bad "$1 has '$2'"; else ok; fi; }
eq() { [ "$1" = "$2" ] && ok || bad "got '$1', wanted '$2'"; }

# runin ENV... -- CMD...: run under env -i with the safe PATH, a fresh HOME and TMPDIR; out in $W/out, err in $W/err
runin() {
  local envs=()
  while [ "$#" -gt 0 ] && [ "$1" != -- ]; do envs+=("$1"); shift; done
  shift
  RC=0
  env -i PATH="$SAFE_PATH" HOME="$W/home" TMPDIR="$W/tmp" LANG=C.UTF-8 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null \
    "${envs[@]}" "$@" >"$W/out" 2>"$W/err" || RC=$?
}
# hook TOOL TYPE SESSION [PROMPT]: the JSON a hook gets on stdin
hook() { jq -n --arg tool "$1" --arg type "$2" --arg sid "$3" --arg prompt "${4:-}" \
  '{session_id: $sid, tool_name: $tool, prompt: $prompt, tool_input: {subagent_type: $type, prompt: $prompt}}' 2>/dev/null; }
denied() { grep -q '"permissionDecision": "deny"' "$W/out"; }

# ---- fixture: a repo, a project env file, a coord dir with RULES.md
RULES_BODY='**Docs.** read the docs; a & b | c \ d $HOME `ticks`'
mkdir -p "$W/repo" "$W/work/coord"
git -C "$W/repo" init -q -b main
git -C "$W/repo" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
cat > "$W/cfg/demo.env" <<EOF
ORCH_PROJECT=demo
ORCH_ISSUE_PROJECT=euhedral/demo
ORCH_REPO=$W/repo
ORCH_INTEGRATION_BRANCH=main
ORCH_INTEGRATION_WORKTREE=$W/repo
ORCH_WORK=$W/work
ORCH_AGENT_SUFFIX=abc
ORCH_CAP=3
EOF
printf "# demo: the project's own rules\n\n%s\n\nLast line.\n" "$RULES_BODY" > "$W/work/coord/RULES.md"
CFG=ORCH_CONFIG=$W/cfg/demo.env

group_gate() {
  CUR=gate
  local g="ORCH_DESIGNER_GATE_DIR=$W/gate" gate="$S/designer-gate.sh"
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s1)
  denied && ok || bad "no approval: orch-designer must be denied"
  has "$W/out" "Refused by the designer gate"
  runin "$g" -- bash "$gate" tool < <(hook Agent rustee-designer s1)
  denied && ok || bad "any <name>-designer type must be denied"
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-reviewer s1)
  [ ! -s "$W/out" ] && ok || bad "orch-reviewer must pass untouched"
  runin "$g" -- bash "$gate" tool < <(hook Agent general-purpose s1)
  [ ! -s "$W/out" ] && ok || bad "general-purpose must pass untouched"
  # a grant: the user's own message names the designer
  runin "$g" -- bash "$gate" prompt < <(hook UserPromptSubmit x s1 "please use the designer for this one")
  [ ! -s "$W/out" ] && [ "$RC" = 0 ] && ok || bad "the prompt mode must print nothing and exit 0"
  check "a token file exists" test -s "$W/gate/s1"
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s2)
  denied && ok || bad "another session must not hold the approval"
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s1)
  [ ! -s "$W/out" ] && ok || bad "the first launch after a grant must pass"
  has "$W/gate/s1" used
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s1)
  [ ! -s "$W/out" ] && ok || bad "a relaunch inside the retry window must pass"
  runin "$g" ORCH_DESIGNER_RETRY_S=-1 -- bash "$gate" tool < <(hook Agent orch-designer s1)
  denied && ok || bad "a relaunch after the retry window must be denied"
  # an unused approval lapses
  runin "$g" -- bash "$gate" prompt < <(hook UserPromptSubmit x s3 "use Fable for the design")
  runin "$g" ORCH_DESIGNER_TTL_S=-1 -- bash "$gate" tool < <(hook Agent orch-designer s3)
  denied && ok || bad "a lapsed approval must be denied"
  # revoke
  runin "$g" -- bash "$gate" prompt < <(hook UserPromptSubmit x s4 "use the designer")
  runin "$g" -- bash "$gate" prompt < <(hook UserPromptSubmit x s4 "actually, don't use the designer")
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s4)
  denied && ok || bad "a revoked approval must be denied"
  # a message that names neither grants nothing
  runin "$g" -- bash "$gate" prompt < <(hook UserPromptSubmit x s5 "carry on with the review model")
  runin "$g" -- bash "$gate" tool < <(hook Agent orch-designer s5)
  denied && ok || bad "an unrelated message must grant nothing"
  # a workflow script that launches a designer type
  runin "$g" -- bash "$gate" tool < <(jq -n '{session_id:"s6", tool_name:"Workflow", tool_input:{script:"agent({subagent_type: \"orch-designer\"})"}}')
  denied && ok || bad "a workflow script naming orch-designer must be denied"
  runin "$g" -- bash "$gate" tool < <(jq -n '{session_id:"s6", tool_name:"Workflow", tool_input:{script:"agent({subagent_type: \"orch-reviewer\"})"}}')
  [ ! -s "$W/out" ] && ok || bad "a workflow script without a designer must pass"
  # a broken gate never blocks
  runin "$g" -- bash "$gate" tool < <(printf 'not json')
  [ ! -s "$W/out" ] && [ "$RC" = 0 ] && ok || bad "broken JSON must pass silently"
  runin "$g" -- bash "$gate" tool < <(hook Bash x s1)
  [ ! -s "$W/out" ] && ok || bad "another tool must pass"
}

group_check() {
  CUR=check
  local chk="$S/brief-check.sh" body bsha good
  # mkblock PROJECT BODY RULES_SHA: a block as brief-rules.sh prints it, with the body's real sha
  mkblock() {
    local h
    h=$(printf '%s\n' "$2" | awk 'NF{while(n>0){print "";n--}print;next}{n++}' | sha256sum | cut -d' ' -f1)
    printf '## x rules\n<!-- orch-rules project=%s sha=%s rules=%s -->\n%s\n<!-- /orch-rules -->\n' "$1" "$h" "$3" "$2"
  }
  body=$(printf 'Project demo. Agent cap 3. Issues: euhedral/demo.\n\n%s\n\nLast line.' "$RULES_BODY")
  good=$(mkblock demo "$body" "$(printf '%064d' 1)")
  runin -- bash "$chk" < <(hook Agent orch-runner s1 "do the job")
  denied && ok || bad "an orch-* launch without the block must be denied"
  has "$W/out" "new-brief.sh"
  [ "$RC" = 0 ] && ok || bad "a denial exits 0 (the decision is in the JSON)"
  runin -- bash "$chk" < <(hook Task orch-implementer s1 "do the job")
  denied && ok || bad "the Task tool name is checked too"
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "$(printf 'review it\n%s' "$good")")
  [ ! -s "$W/out" ] && ok || bad "an intact block must pass"
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "$(printf 'review it\n%s\nmore text after the block' "$good")")
  [ ! -s "$W/out" ] && ok || bad "text after the block must pass"
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "$(printf 'review it\n%s' "$good" | sed 's/^Last line\.$/Last lin/')")
  denied && ok || bad "an edited body must be denied"
  has "$W/out" "not the one that was rendered"
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "$(printf 'review it\n%s' "$good" | head -n 4)")
  denied && ok || bad "a truncated block (no end marker) must be denied"
  has "$W/out" "end marker"
  # a body "x" under a marker with a correct old-style sha (the sha of RULES.md): refused
  runin "$CFG" -- bash "$S/brief-rules.sh"
  local oldsha; oldsha=$(sha256sum "$W/work/coord/RULES.md" | cut -d' ' -f1)
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "$(printf '<!-- orch-rules project=demo sha=%s -->\nx\n<!-- /orch-rules -->' "$oldsha")")
  denied && ok || bad "body x with an old-style sha must be denied"
  # the real block from brief-rules.sh passes; the same block cut after the first rules line does not
  runin "$CFG" -- bash "$S/brief-rules.sh"
  cp "$W/out" "$W/block"
  runin -- bash "$chk" < <(hook Agent orch-runner s1 "job
$(cat "$W/block")")
  [ ! -s "$W/out" ] && ok || bad "the block brief-rules.sh prints must pass"
  runin -- bash "$chk" < <(hook Agent orch-runner s1 "job
$(sed '$d' "$W/block" | sed '$d')
<!-- /orch-rules -->")
  denied && ok || bad "a block missing its last rules line must be denied"
  runin -- bash "$chk" < <(hook Agent orch-reviewer s1 "quote: <!-- orch-rules project=demo mid-line only")
  denied && ok || bad "the marker must start a line"
  runin -- bash "$chk" < <(hook Agent general-purpose s1 "no block")
  [ ! -s "$W/out" ] && ok || bad "a non-orch type must pass"
  runin -- bash "$chk" < <(hook Agent rustee-implementer s1 "no block")
  [ ! -s "$W/out" ] && ok || bad "a non-orch type must pass"
  runin -- bash "$chk" < <(hook Bash orch-runner s1 "no block")
  [ ! -s "$W/out" ] && ok || bad "another tool must pass"
  runin -- bash "$chk" < <(jq -n '{tool_name:"Workflow", tool_input:{script:"agent({subagent_type: \"orch-runner\"})"}}')
  [ ! -s "$W/out" ] && ok || bad "a workflow script is not checked"
  runin -- bash "$chk" < <(printf 'not json')
  [ ! -s "$W/out" ] && [ "$RC" = 0 ] && ok || bad "broken JSON must pass silently"
  runin PATH="$W/emptybin" -- /usr/bin/bash "$chk" < <(hook Agent orch-runner s1 "no block")
  [ ! -s "$W/out" ] && [ "$RC" = 0 ] && ok || bad "no jq must pass silently"
  # the optional staleness check against RULES.md
  local stale fresh
  stale=$(mkblock demo "$body" "$(printf '%064d' 7)")
  fresh=$(mkblock demo "$body" "$oldsha")
  runin -- bash "$chk" < <(hook Agent orch-runner s1 "$stale")
  [ ! -s "$W/out" ] && ok || bad "the staleness check is off by default"
  runin ORCH_BRIEF_CHECK_SHA=1 ORCH_CONFIG_DIR="$W/cfg" -- bash "$chk" < <(hook Agent orch-runner s1 "$stale")
  denied && ok || bad "stale rules must be denied when the check is on"
  has "$W/out" "stale"
  runin ORCH_BRIEF_CHECK_SHA=1 ORCH_CONFIG_DIR="$W/cfg" -- bash "$chk" < <(hook Agent orch-runner s1 "$fresh")
  [ ! -s "$W/out" ] && ok || bad "current rules must pass"
  # the env file is found whatever its case (OneLattice.env)
  cp "$W/cfg/demo.env" "$W/cfg/Mixed.env"
  runin ORCH_BRIEF_CHECK_SHA=1 ORCH_CONFIG_DIR="$W/cfg" -- bash "$chk" < <(hook Agent orch-runner s1 "$(mkblock mixed "$body" "$(printf '%064d' 7)")")
  denied && ok || bad "an env file with another case must still be found"
  runin ORCH_BRIEF_CHECK_SHA=1 ORCH_CONFIG_DIR="$W/cfg" -- bash "$chk" < <(hook Agent orch-runner s1 "$(mkblock nosuch "$body" "$(printf '%064d' 7)")")
  [ ! -s "$W/out" ] && ok || bad "an unknown project must pass (the check never fails on its own errors)"
  rm -f "$W/cfg/Mixed.env"
}

group_render() {
  CUR=render
  local sha bsha rules last
  # orch_fill
  printf 'a {{A}} b {{A}} c {{B}} d {{NONE}}\n' > "$W/tpl"
  runin -- bash -c '. "$1/lib.sh"; orch_fill "$2" "A=x & y | z \ w" "B={{A}}"' _ "$S" "$W/tpl"
  eq "$(cat "$W/out")" 'a x & y | z \ w b x & y | z \ w c {{A}} d {{NONE}}'
  # brief-rules
  runin "$CFG" -- bash "$S/brief-rules.sh"
  eq "$RC" 0
  eq "$(sed -n 1p "$W/out")" "## demo's rules (every one applies)"
  sha=$(sha256sum "$W/work/coord/RULES.md" | cut -d' ' -f1)
  bsha=$(sed -n '3,$p' "$W/out" | sed '$d' | awk 'NF{while(n>0){print "";n--}print;next}{n++}' | sha256sum | cut -d' ' -f1)
  eq "$(sed -n 2p "$W/out")" "<!-- orch-rules project=demo sha=$bsha rules=$sha -->"
  eq "$(tail -n 1 "$W/out")" "<!-- /orch-rules -->"
  eq "$(sed -n 3p "$W/out")" "Project demo. Agent cap 3. Issues: euhedral/demo."
  has "$W/out" "$RULES_BODY"
  hasnt "$W/out" "# demo: the project's own rules"
  mv "$W/work/coord/RULES.md" "$W/work/coord/RULES.md.k"
  runin "$CFG" -- bash "$S/brief-rules.sh"
  [ "$RC" != 0 ] && ok || bad "a missing RULES.md must fail"
  mv "$W/work/coord/RULES.md.k" "$W/work/coord/RULES.md"
  # new-brief, three kinds
  local kind f
  for kind in review run design; do
    runin "$CFG" -- bash "$S/new-brief.sh" "$kind" "t-$kind"
    eq "$RC" 0
    f=$W/work/coord/t-$kind-$kind-brief.md
    eq "$(cat "$W/out")" "$f"
    check "$kind brief exists" test -s "$f"
    hasnt "$f" "{{"
    has "$f" "<!-- orch-rules project=demo sha=$bsha rules=$sha -->"
    has "$f" "$RULES_BODY"
    has "$f" "Agent name \`$kind-t-$kind-abc\`"
    case $(sed -n 1p "$f") in *"$f"*"re-read it"*) ok ;; *) bad "$kind brief: line 1 must name its copy $f and say re-read it" ;; esac
    eq "$(tail -n 2 "$f" | head -n 1)" "Last line."
    eq "$(tail -n 1 "$f")" "<!-- /orch-rules -->"
    runin "$CFG" -- bash "$S/new-brief.sh" "$kind" "t-$kind"
    [ "$RC" != 0 ] && ok || bad "an existing brief must not be overwritten"
  done
  has "$W/work/coord/t-review-review-brief.md" "git fetch gitea && git diff gitea/main..gitea/arch/t-review"
  runin "$CFG" -- bash "$S/new-brief.sh" review t-head abc1234
  has "$W/work/coord/t-head-review-brief.md" "main..abc1234"
  runin "$CFG" -- bash "$S/new-brief.sh" bogus t-x
  eq "$RC" 2
  # new-task: worktree, branch and a brief that ends with the block
  runin "$CFG" -- bash "$S/new-task.sh" t-impl
  eq "$RC" 0
  f=$W/work/coord/t-impl-brief.md
  check "worktree made at generic default" test -d "$W/repo/.worktrees/t-impl"
  hasnt "$f" "{{"
  has "$f" "references/agent-rules.md"
  hasnt "$f" "~/.claude/skills/orchestrate"
  has "$f" "<!-- orch-rules project=demo sha=$bsha rules=$sha -->"
  has "$f" "$RULES_BODY"
  case $(sed -n 1p "$f") in *"$f"*"re-read it"*"NOTES.md"*) ok ;; *) bad "implementer brief: line 1 must name its copy and say re-read" ;; esac
  hasnt "$f" "Never close an issue or change its claim labels"
  hasnt "$f" "Do not spawn sub-agents"
  mv "$W/work/coord/RULES.md" "$W/work/coord/RULES.md.k"
  runin "$CFG" -- bash "$S/new-task.sh" t-norules
  [ "$RC" != 0 ] && ok || bad "new-task without RULES.md must fail"
  [ ! -e "$W/repo/.worktrees/t-norules" ] && ok || bad "no worktree may be left behind"
  mv "$W/work/coord/RULES.md.k" "$W/work/coord/RULES.md"
  # backward-compat: if .claude/worktrees exists and .worktrees does not, lib.sh uses .claude/worktrees
  mkdir -p "$W/repo2/.claude/worktrees"
  git -C "$W/repo2" init -q -b main
  git -C "$W/repo2" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  sed "s|$W/repo|$W/repo2|g" "$W/cfg/demo.env" > "$W/cfg/demo2.env"
  runin "ORCH_CONFIG=$W/cfg/demo2.env" -- bash "$S/new-task.sh" t-legacy
  eq "$RC" 0
  check "legacy .claude/worktrees preserved when present" test -d "$W/repo2/.claude/worktrees/t-legacy"
  # the templates: every first line names the copy and says to re-read it
  for f in brief review-brief runner-brief design-brief; do
    case $(sed -n 1p "$S/../assets/$f.md") in *'{{BRIEF}}'*'re-read'*) ok ;; *) bad "assets/$f.md line 1 lacks {{BRIEF}} and re-read" ;; esac
    eq "$(tail -n 1 "$S/../assets/$f.md")" "{{PROJECT_RULES}}"
  done
  rules=$(grep -rl '/tmp' "$S"/brief-rules.sh "$S"/new-brief.sh "$S"/new-task.sh "$S/../adapters/claude-code"/brief-check.sh "$S/../adapters/claude-code"/make-agent-types.sh 2>/dev/null || true)
  [ -z "$rules" ] && ok || bad "these scripts mention /tmp: $rules"
  # core docs and templates stay harness-agnostic (no Claude model or tool lock-in)
  local core_hits
  core_hits=$(grep -rniE '\b(sonnet|opus|haiku|fable|AskUserQuestion|ToolSearch|TaskStop|SendMessage|SubagentHandback|omitClaudeMd|autoCompactWindow|CLAUDE\.md)\b' \
    "$S/../SKILL.md" "$S/../README.md" "$S/../references" "$S/../assets" 2>/dev/null || true)
  [ -z "$core_hits" ] && ok || bad "core docs/assets contain Claude-specific terms: $core_hits"
}

group_types() {
  CUR=types
  local out=$W/agents r f
  runin ORCH_AGENTS_DIR="$out" ORCH_AGENTS_ENV="$W/none.env" -- bash "$S/make-agent-types.sh"
  eq "$RC" 0
  for r in implementer reviewer runner designer; do
    f=$out/orch-$r.md
    check "$f exists" test -s "$f"
    has "$f" "name: orch-$r"
    has "$f" "omitClaudeMd: true"
    has "$f" "autoCompactWindow: 200000"
    has "$f" "cacheTtl: 1h"
    has "$f" "mcp__gitea__*, mcp__system-arbiter__*, mcp__openviking__*"
    has "$f" "SubagentHandback"
    has "$f" "**Your brief.**"
    hasnt "$f" "{{"
    for p in rustee onelattice mysphere qwenbed wedding backlog-mcp; do
      if grep -qi -- "$p" "$f"; then bad "$f names the project $p"; else ok; fi
    done
  done
  has "$out/orch-implementer.md" "model: sonnet"; has "$out/orch-implementer.md" "effort: medium"
  has "$out/orch-reviewer.md" "model: opus";      has "$out/orch-reviewer.md" "effort: high"
  has "$out/orch-runner.md" "model: haiku";       hasnt "$out/orch-runner.md" "effort:"
  has "$out/orch-designer.md" "model: fable";     has "$out/orch-designer.md" "effort: high"
  has "$out/orch-designer.md" "description: USER-INVOKED ONLY"
  has "$out/orch-designer.md" "WebSearch, WebFetch"
  hasnt "$out/orch-reviewer.md" "Edit, Write"
  hasnt "$out/orch-reviewer.md" "tools: Read, Edit"
  has "$out/orch-runner.md" "LSP, SubagentHandback"
  has "$out/orch-implementer.md" "LSP, SubagentHandback"
  # an environment file overrides the defaults
  printf 'ORCH_IMPL_MODEL=opus\nORCH_LIGHT_EFFORT=low\nORCH_AGENT_MCP="gitea"\n' > "$W/agents.env"
  runin ORCH_AGENTS_DIR="$W/agents2" ORCH_AGENTS_ENV="$W/agents.env" -- bash "$S/make-agent-types.sh"
  has "$W/agents2/orch-implementer.md" "model: opus"
  has "$W/agents2/orch-runner.md" "effort: low"
  has "$W/agents2/orch-runner.md" "SubagentHandback, mcp__gitea__*"
  hasnt "$W/agents2/orch-runner.md" "openviking"
  # the default output directory is under HOME, never the real one
  runin ORCH_AGENTS_ENV="$W/none.env" -- bash "$S/make-agent-types.sh"
  check "default dir is HOME/.claude/agents" test -s "$W/home/.claude/agents/orch-runner.md"
}

groups=("$@"); [ "${#groups[@]}" -gt 0 ] || groups=(gate check render types)
for g in "${groups[@]}"; do
  case $g in gate | check | render | types) "group_$g" ;; *) echo "unknown group $g" >&2; exit 2 ;; esac
done
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
