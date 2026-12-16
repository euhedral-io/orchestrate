#!/bin/bash -p
# Tests of pr-open, pr-wait, pr-merge, pr-land, job-log and pr-branches against a loopback stub of the Gitea API (forge_stub.py).
#
#   run.sh [GROUP]...        groups: lib open wait merge land joblog branches sens envself (default: all)
#
# No test sleeps or reaches a real forge. Each case starts the stub on a free port (the port comes back
# through a named pipe), runs a script with a made-up token in a temp env file (FORGE_ENV_FILE, mode 0600)
# and a curl shim that records every argument list, then checks exit code, output, the stub's request log
# and the curl argument log. A sleep shim first on the scripts' PATH records every pause and returns at once.
# Environment: FORGE_TEST_DIR (where the temp dir goes), else TMPDIR; with neither the suite refuses (exit 2)
# and creates nothing. FORGE_SCRIPTS_DIR: the scripts under test (default: the parent directory; point it at a
# mutated copy to see a group fail).
# The suite first runs itself again under "env -i" with only PATH, LANG=C.UTF-8, HOME (a fresh empty directory
# in the temp dir), TMPDIR (inside the temp dir), FORGE_SCRIPTS_DIR and the temp dir's path; nothing else of
# the caller's environment or home reaches the suite or anything it starts. Every script under test and the
# stub run under a second "env -i" with PATH, HOME (another fresh directory), LANG=C.UTF-8 and TMPDIR plus
# what the case sets.
# shellcheck disable=SC2015,SC2016  # "A && ok || bad" is intended: ok never fails; jq programs sit in single quotes
case $- in *x*) echo "run.sh: do not run the tests under xtrace" >&2; exit 2 ;; esac
# bash -p: no function from the environment, no BASH_ENV (see the scripts under test); then the run under env -i
case $- in
  *p*) ;;
  *) case ${_FORGE_SUITE_P-} in '') _FORGE_SUITE_P=1 exec /bin/bash -p -- "$0" "$@" ;; esac
     echo "run.sh: cannot run under /bin/bash -p" >&2; exit 2 ;;
esac
unset _FORGE_SUITE_P
if [ -z "${FORGE_SUITE_W+set}" ]; then   # set but empty is refused below
  _root=${FORGE_TEST_DIR:-${TMPDIR:-}}
  [ -n "$_root" ] || { echo "run.sh: set TMPDIR or FORGE_TEST_DIR to a directory for the suite's temp files" >&2; exit 2; }
  case $_root in /*) ;; *) _root=$PWD/$_root ;; esac
  _self=$(readlink -f -- "${BASH_SOURCE[0]}")
  _sdir=$(readlink -f -- "${FORGE_SCRIPTS_DIR:-${_self%/*}/..}")
  mkdir -p -- "$_root" || { echo "run.sh: cannot create the temp root $_root" >&2; exit 2; }
  _w=$(mktemp -d "$_root/forge-scripts-test.XXXXXX") && [ -n "$_w" ] && [ -d "$_w" ] \
    || { echo "run.sh: cannot create a temp dir in $_root" >&2; exit 2; }
  trap 'rm -rf -- "$_w"' EXIT   # runs only when the exec below fails or is not reached
  mkdir -- "$_w/hhome" "$_w/tmp" || { echo "run.sh: cannot create the directories of $_w" >&2; exit 2; }
  exec /usr/bin/env -i PATH="$PATH" LANG=C.UTF-8 HOME="$_w/hhome" TMPDIR="$_w/tmp" FORGE_SUITE_W="$_w" \
    FORGE_SCRIPTS_DIR="$_sdir" /bin/bash -p -- "$_self" "$@"
fi
set -Eeuo pipefail
# The run under env -i: its environment must be the allowlist, whatever set the marker FORGE_SUITE_W.
W=$FORGE_SUITE_W
_bad=""
while read -r _n; do
  case $_n in PATH|LANG|HOME|TMPDIR|FORGE_SUITE_W|FORGE_SCRIPTS_DIR|PWD|SHLVL|OLDPWD|_) ;; *) _bad="$_bad $_n" ;; esac
done < <(compgen -e)
[ -z "$_bad" ] || { echo "run.sh: the environment has more than the allowlist:$_bad" >&2; exit 2; }
[ "$HOME" = "$W/hhome" ] && [ "$TMPDIR" = "$W/tmp" ] && [ "$LANG" = C.UTF-8 ] && [[ ${W##*/} =~ ^forge-scripts-test\.[A-Za-z0-9]{6}$ ]] \
  && [ -d "$W" ] && [ ! -L "$W" ] && [ -O "$W" ] || { echo "run.sh: FORGE_SUITE_W, HOME or TMPDIR is not what the first run set" >&2; exit 2; }
[ -z "$(declare -F)" ] || { echo "run.sh: a shell function came from the environment" >&2; exit 2; }
unset FORGE_SUITE_W _bad _n
# /usr/bin and /bin first: a mise shim for jq run under the suite's fake HOME can exec the jq shim again for ever
PATH0=/usr/bin:/bin:$PATH
PATH=$PATH0
here=$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")
SCRIPTS=$FORGE_SCRIPTS_DIR
STUB_PID=""
STUB2_PID=""
cleanup() {
  [ -z "$STUB_PID" ] || kill "$STUB_PID" 2>/dev/null || true
  [ -z "$STUB2_PID" ] || kill "$STUB2_PID" 2>/dev/null || true
  rm -rf "$W"
}
trap cleanup EXIT
trap 'echo "run.sh: stopped by a failing command at line $LINENO" >&2' ERR
REAL_CURL=$(command -v curl)
REAL_JQ=$(command -v jq)
FTOK="tok$RANDOM$RANDOM-sEcReT$RANDOM"
SHA=$(printf 'a%.0s' {1..40})
SHA2=$(printf 'b%.0s' {1..40})
MC=$(printf 'c%.0s' {1..40})
CTX='ci / ci-ok (pull_request)'
mkdir -p "$W/bin" "$W/home" "$W/tmp"
# CENV: the only environment a script under test gets; cenv [VAR=value]... COMMAND...
CENV=(env -i PATH="$W/bin:$PATH0" HOME="$W/home" LANG=C.UTF-8 TMPDIR="$W/tmp")
cenv() { "${CENV[@]}" "$@"; }
# the shims run under bash -p, so a BASH_ENV or a function a case puts in the environment runs in none of them
cat >"$W/bin/curl" <<SHIM
#!/bin/bash -p
{ printf 'ARGV:'; printf ' %q' "\$@"; echo; } >>"$W/curl.args"
[ ! -e "$W/envlog" ] || env >>"$W/child.env"
exec "$REAL_CURL" "\$@"
SHIM
# the jq shim records its environment on request and fails when an argument holds \$JQ_FAIL_ON
cat >"$W/bin/jq" <<SHIM
#!/bin/bash -p
[ ! -e "$W/envlog" ] || env >>"$W/child.env"
if [ -n "\${JQ_FAIL_ON:-}" ]; then for a in "\$@"; do case \$a in *"\$JQ_FAIL_ON"*) exit 5 ;; esac; done; fi
exec "$REAL_JQ" "\$@"
SHIM
# the sleep shim records every pause the scripts ask for (one line of arguments per call) and returns at once;
# past 200 pauses since the stub started it fails and leaves $W/sleep.cap, which fails the case at its stop: a
# loop that should have ended fails fast instead of polling the stub until the timeout of 15 s
cat >"$W/bin/sleep" <<SHIM
#!/bin/bash -p
printf '%s\\n' "\$*" >>"$W/sleeps"
mapfile -t _l <"$W/sleeps"
if [ "\${#_l[@]}" -gt 200 ]; then echo "sleep shim: more than 200 pauses" >&2; : >>"$W/sleep.cap"; exit 1; fi
# a case that wants to interrupt a script while it waits makes the fifos sleep.gate and sleep.up: the shim then announces the
# pause on sleep.up and blocks on sleep.gate (an event, not a timer)
if [ -p "$W/sleep.gate" ]; then echo up >"$W/sleep.up"; read -r _ <"$W/sleep.gate"; fi
exit 0
SHIM
chmod +x "$W/bin/curl" "$W/bin/jq" "$W/bin/sleep"
printf 'OTHER=1\nGITEA_AGENTS_TOKEN=%s\n' "$FTOK" >"$W/env"
chmod 600 "$W/env"
printf 'Merge the change\n\nIt does a thing.\n' >"$W/msg"
printf 'Does a thing.\n\nCloses #12\n\n' >"$W/body"

PASS=0 FAIL=0 CUR=""
ok() { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL [$CUR] $*"; }
expect_rc() { [ "$RC" = "$1" ] && ok || { bad "exit code $RC, wanted $1 (stderr: $(head -c 300 "$W/err"))"; }; }
# expect_in FILE PATTERN: fixed-string match in out, err or log
expect_in() { grep -qF -- "$2" "$W/$1" 2>/dev/null && ok || bad "$1 lacks '$2' (has: $(head -c 300 "$W/$1" 2>/dev/null || true))"; }
expect_not_in() { if grep -qF -- "$2" "$W/$1" 2>/dev/null; then bad "$1 has '$2'"; else ok; fi; }
count_log() { grep -cE -- "$1" "$W/log" 2>/dev/null || true; }
expect_count() { local n; n=$(count_log "$1"); [ "$n" = "$2" ] && ok || bad "log has $n lines matching '$1', wanted $2"; }
expect_no_merge() { expect_count '^POST .*/merge ' 0; expect_in err "no merge request was sent"; }
# expect_sleeps "A B ...": the pauses asked for since the stub started, in order ("" for none)
expect_sleeps() { local got; got=$({ tr '\n' ' ' <"$W/sleeps"; } 2>/dev/null || true); [ "${got% }" = "$1" ] && ok || bad "pauses '${got% }', wanted '$1'"; }
expect_no_request() { [ ! -s "$W/log" ] && ok || bad "requests were sent: $(head -c 200 "$W/log")"; }

BASE='{user:"agents",
 prs:{"7":{title:"Add thing (#12)",state:"open",head_sha:$sha,head_ref:"feat",base_ref:"main",labels:[]}},
 issue_labels:{"7":[]},
 repo:{default_branch:"main"}, branches:{feat:{protected:false}},
 labels:[{id:1,name:"bug"},{id:2,name:"dup"},{id:3,name:"dup"},{id:4,name:"feature"}],
 statuses:[{id:1,context:$ctx,status:"success"}]}'
# sc FILTER: the base scenario with a jq filter applied
sc() { jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE | ${1:-.}" >"$W/scn.json"; }
# read_port FIFO VAR: the stub's port, with a hang guard of 10 s (a stub that dies before it opens the pipe
# would block a plain read for ever); an empty or unreadable answer ends the suite.
read_port() {
  local p
  p=$(timeout 10 head -n 1 "$1") || p=""
  [[ $p =~ ^[0-9]+$ ]] || { echo "run.sh: the stub did not report its port" >&2; exit 1; }
  printf -v "$2" '%s' "$p"
}
start() {
  rm -f "$W/pf" "$W/log" "$W/curl.args" "$W/out" "$W/err" "$W/child.env" "$W/sleeps" "$W/sleep.cap"; : >"$W/curl.args"
  mkfifo "$W/pf"
  ( exec "${CENV[@]}" STUB_TOKEN="$FTOK" python3 -I "$here/forge_stub.py" "$W/scn.json" "$W/pf" "$W/log" ) &
  STUB_PID=$!
  read_port "$W/pf" PORT
  : >"$W/log"
}
stop() {
  kill "$STUB_PID" 2>/dev/null || true; wait "$STUB_PID" 2>/dev/null || true; STUB_PID=""
  [ ! -e "$W/sleep.cap" ] || { bad "the sleep shim was called more than 200 times: a loop that should have ended did not"; rm -f "$W/sleep.cap"; }
}
# start2 / stop2: a second stub (the "proxy" that must receive nothing); its log is $W/log2, its port PORT2
start2() {
  rm -f "$W/pf2" "$W/log2"; mkfifo "$W/pf2"
  ( exec "${CENV[@]}" STUB_TOKEN="$FTOK" python3 -I "$here/forge_stub.py" "$W/scn.json" "$W/pf2" "$W/log2" ) &
  STUB2_PID=$!
  read_port "$W/pf2" PORT2
  : >"$W/log2"
}
stop2() { kill "$STUB2_PID" 2>/dev/null || true; wait "$STUB2_PID" 2>/dev/null || true; STUB2_PID=""; }
# run NAME ARGS...: RC, $W/out, $W/err
run() {
  local name=$1; shift
  RC=0
  cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="${ENV_OVERRIDE:-$W/env}" \
    "${EXTRA_ENV[@]}" timeout 15 "$SCRIPTS/$name" "$@" >"$W/out" 2>"$W/err" || RC=$?
}
EXTRA_ENV=(X_UNUSED=1)
# scrub: the token must be in no output, no log, no argument list; the curl calls must use a header file
expect_token_nowhere() {
  local f
  for f in out err log curl.args; do expect_not_in "$f" "$FTOK"; done
}
case_() { CUR=$1; }
fin() { expect_token_nowhere; stop; }
posted_body() { grep -E "$1" "$W/log" | head -n 1 | sed -e 's/^[A-Z]* [^ ]* body=//' -e 's/ auth=.*$//'; }

# ---------------------------------------------------------------- lib
g_lib() {
  local s
  case_ "help of every script"
  for s in pr-open pr-wait pr-merge job-log; do
    RC=0; cenv "$SCRIPTS/$s" --help >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 0; expect_in out "Exit codes of pr-open, pr-wait, pr-merge and job-log:"; expect_in out "$s"
    expect_in out "5     pr-wait   an HTTP or network error"; expect_in out "6     pr-merge  a merge request was sent"; expect_in out "        pr-open   the create request was sent"
    expect_in out "  128+, pr-merge  the script was killed by a signal"; expect_in out "can be the killed run's own merge"
  done

  case_ "no URL anywhere exits 2"
  RC=0; cenv FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "no forge URL"

  case_ "URL from ~/.config/forge/url (first line only)"
  sc; start
  mkdir -p "$W/home/.config/forge"
  printf 'http://127.0.0.1:%s/\nhttp://elsewhere.invalid\n' "$PORT" >"$W/home/.config/forge/url"
  RC=0; cenv FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 0; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1
  rm -rf "$W/home/.config"; fin

  case_ "FORGE_URL beats the file; bad scheme exits 2"
  RC=0; cenv FORGE_URL="ftp://x" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "http://"

  case_ "the base URL: userinfo, query, fragment and http:// to a host that is not this machine exit 2 with no request"
  sc; start
  local u
  for u in "http://user:pw@127.0.0.1:$PORT" "http://user@127.0.0.1:$PORT" "https://user@127.0.0.1:$PORT" "http://127.0.0.1:$PORT?x=1" "http://127.0.0.1:$PORT/?x=1" "http://127.0.0.1:$PORT#f" \
      "http://forge.example.invalid" "http://forge.example.invalid:$PORT" "http://127.0.0.1.example.invalid" "http://localhostx" "http://[::2]:1" "http://128.0.0.1" "http://127.0.0.300" "http://[::1]evil" "http://10.0.0.1:3000"; do
    RC=0; cenv FORGE_URL="$u" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "forge URL"
  done
  expect_no_request; [ ! -s "$W/curl.args" ] && ok || bad "curl ran: $(head -c 200 "$W/curl.args")"
  fin

  case_ "BASH_COMPAT=31 or POSIXLY_CORRECT=1 from the caller changes no pattern: http://127a0b0c1:9 is refused, a title ending in (#12) is accepted"
  local e
  for e in BASH_COMPAT=31 POSIXLY_CORRECT=1; do
    sc; start
    RC=0; cenv "$e" FORGE_URL="http://127a0b0c1:9" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "an http:// forge URL must point to this machine"
    [ ! -s "$W/curl.args" ] && ok || bad "$e: curl ran: $(head -c 200 "$W/curl.args")"
    EXTRA_ENV=("$e"); run pr-open o/r --head feat --base main --title "Add thing (#12)" --body-file "$W/body"
    expect_rc 0; expect_count '^POST /api/v1/repos/o/r/pulls ' 1
    run pr-open o/r --head feat --base main --title "Add thing (o/r#12)" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 0; expect_count '^POST /api/v1/repos/o/r/pulls ' 2
    fin
  done

  case_ "the base URL: loopback names over http://, any host over https://, and a path prefix are accepted"
  mkdir -p "$W/bin2"; printf '#!/bin/sh\ncase "$*" in *--version*) echo "curl 8.0.0"; exit 0 ;; esac\nexit 7\n' >"$W/bin2/curl"; chmod +x "$W/bin2/curl"
  for u in "http://localhost:1" "http://LocalHost:1" "http://127.0.0.2:1" "http://127.255.255.254" "http://[::1]:1" "http://127.0.0.1:1/sub" "http://127.0.0.1:1/sub/" "https://forge.example.invalid" "https://forge.example.invalid:8443/sub"; do
    RC=0; cenv PATH="$W/bin2:$W/bin:$PATH0" FORGE_URL="$u" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1 >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 5; expect_in err "cannot talk to the forge"
  done
  : >"$W/log"; fin

  case_ "xtrace is refused (bash -x, bash -p -x, SHELLOPTS=xtrace bash) with valid arguments, before any request or token read"
  sc; start
  local -A xargs=([pr-open]="o/r --head feat --base main --title Add_thing_(#12) --body-file $W/body"
    [pr-wait]="o/r 7 --sha ${SHA:0:7} --context x --timeout 0" [pr-merge]="o/r 7 --sha $SHA --base main --message-file $W/msg --no-checks"
    [job-log]="o/r 5 --out $W/xt-out")
  for s in pr-open pr-wait pr-merge job-log; do
    read -ra xa <<<"${xargs[$s]}"
    RC=0; cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 bash -x "$SCRIPTS/$s" "${xa[@]}" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "xtrace"; expect_token_nowhere
    RC=0; cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 /bin/bash -p -x "$SCRIPTS/$s" "${xa[@]}" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "xtrace"; expect_token_nowhere
    RC=0; cenv SHELLOPTS=xtrace FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 bash "$SCRIPTS/$s" "${xa[@]}" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "xtrace"; expect_token_nowhere
  done
  [ ! -e "$W/xt-out" ] && ok || bad "job-log made its directory"
  expect_no_request; stop

  case_ "SHELLOPTS=xtrace in the environment of a script run directly is ignored (bash -p): no trace, no token"
  sc; start
  for s in pr-open pr-wait pr-merge job-log; do
    read -ra xa <<<"${xargs[$s]}"
    RC=0; cenv SHELLOPTS=xtrace FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/$s" "${xa[@]}" >"$W/out" 2>"$W/err" || RC=$?
    expect_not_in err "+ "; expect_token_nowhere
  done
  rm -rf "$W/xt-out"; fin

  case_ "forge-lib.sh refuses to run outside privileged mode"
  RC=0; cenv bash -c 'PROG=probe; . "$1"; echo sourced' x "$SCRIPTS/forge-lib.sh" >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "probe: must run under /bin/bash -p"; expect_not_in out "sourced"

  case_ "the help is the header comment only, not the code that follows it"
  for s in pr-open pr-wait pr-merge job-log; do
    RC=0; cenv "$SCRIPTS/$s" --help >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 0; expect_not_in out "_FORGE_REEXEC"; expect_not_in out "esac"; expect_not_in out "shellcheck"
    RC=0; cenv bash "$SCRIPTS/$s" --help >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 0; expect_in out "Exit codes of pr-open"
  done

  case_ "functions exported by the caller (builtin, command, curl, jq, dirname, readlink, cat) and a BASH_ENV file never run in the shell that reads the token, run directly, as bash SCRIPT or as sh SCRIPT"
  local how
  printf '%s\n' 'echo "benv pid=$$ tok=${_FORGE_TOKEN-unset} p=$-" >>"'"$W"'/benvmark"' 'curl() { echo benv-curl >>"'"$W"'/leak"; return 7; }' 'export -f curl' >"$W/benv"
  for how in direct bash sh; do
    sc; start; rm -f "$W/leak" "$W/benvmark"
    local -a pre=(); [ "$how" = direct ] || pre=("$how")
    RC=0; cenv BASH_ENV="$W/benv" ENV="$W/benv" \
      'BASH_FUNC_builtin%%=() { echo builtin "$@" >>"'"$W"'/leak"; }' 'BASH_FUNC_command%%=() { echo command "$@" >>"'"$W"'/leak"; cat /dev/fd/* >>"'"$W"'/leak" 2>/dev/null; }' \
      'BASH_FUNC_curl%%=() { echo curl "$@" >>"'"$W"'/leak"; }' 'BASH_FUNC_jq%%=() { echo jq >>"'"$W"'/leak"; }' \
      'BASH_FUNC_dirname%%=() { echo dirname >>"'"$W"'/leak"; }' 'BASH_FUNC_readlink%%=() { echo readlink >>"'"$W"'/leak"; echo /nonexistent; }' \
      'BASH_FUNC_cat%%=() { echo cat >>"'"$W"'/leak"; }' \
      FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "${pre[@]}" "$SCRIPTS/pr-merge" o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 0; expect_in out "merged $MC"
    [ ! -e "$W/leak" ] && ok || bad "$how: a function from the environment ran: $(head -c 300 "$W/leak")"
    if [ "$how" = bash ]; then
      # bash reads BASH_ENV before the script's first line, in the shell that then runs /bin/bash -p: once, with no token
      [ "$(grep -c '^benv ' "$W/benvmark" 2>/dev/null)" = 1 ] && expect_in benvmark "tok=unset" && expect_not_in benvmark "p=hp" || bad "BASH_ENV: $(cat "$W/benvmark" 2>&1)"
    else
      [ ! -e "$W/benvmark" ] && ok || bad "$how: BASH_ENV or ENV ran: $(cat "$W/benvmark")"
    fi
    expect_not_in benvmark "$FTOK"; fin
  done

  case_ "exec and exit replaced by exported functions, or a marker set by the caller: the script stops (exit 1) before anything is read or sent"
  sc; start; rm -f "$W/leak"
  RC=0; cenv 'BASH_FUNC_exec%%=() { echo exec "$@" >>"'"$W"'/leak"; }' 'BASH_FUNC_exit%%=() { echo exit >>"'"$W"'/leak"; }' \
    FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 bash "$SCRIPTS/pr-merge" o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 1; expect_in err "must run under /bin/bash -p"; expect_in leak "exec /bin/bash -p -- $SCRIPTS/pr-merge o/r 7"; expect_no_request
  RC=0; cenv _FORGE_REEXEC=1 FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 bash "$SCRIPTS/pr-merge" o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 1; expect_in err "must run under /bin/bash -p"; expect_no_request
  fin

  case_ "the arguments reach the run under /bin/bash -p exactly (spaces, empty, a leading dash, glob characters)"
  sc; start
  printf 'x\n\nCloses #12\n' >"$W/b sp*"
  for how in direct bash; do
    local -a pre=(); [ "$how" = direct ] || pre=(bash)
    RC=0; cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "${pre[@]}" "$SCRIPTS/pr-open" o/r --head 'feat x*' --base '' --title "Add  thing  (#12)" --body-file "$W/b sp*" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 2; expect_in err "--base is required"
    RC=0; cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "${pre[@]}" "$SCRIPTS/pr-open" o/r --head 'feat x*' --base '-m ain' --title "Add  thing  (#12)" --body-file "$W/b sp*" >"$W/out" 2>"$W/err" || RC=$?
    expect_rc 0
    b=$(posted_body '^POST /api/v1/repos/o/r/pulls '); : >"$W/log"
    [ "$(jq -c '[.head, .base, .title]' <<<"$b")" = '["feat x*","-m ain","WIP: Add  thing  (#12)"]' ] && ok || bad "$how: sent $b"
  done
  rm -f "$W/b sp*"; fin

  case_ "a ~/.jq that redefines index does not let a PR labeled final merge (jq loads no ~/.jq)"
  sc '.prs["7"].labels=[{name:"final"}]'; start
  printf 'def index($i): null;\n' >"$W/home/.jq"
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge
  printf 'def x: ;;\n' >"$W/home/.jq"; stop; sc; start
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"
  rm -f "$W/home/.jq"; fin

  case_ "a jq in a mise shims directory is skipped: the next jq on PATH is used, and a shim alone is no jq"
  local t; mkdir -p "$W/mise/shims" "$W/shimonly"
  printf '#!/bin/bash\necho "mise ERROR Config files are not trusted" >&2; exit 1\n' >"$W/mise/shims/jq"; chmod +x "$W/mise/shims/jq"
  sc; start
  EXTRA_ENV=(PATH="$W/mise/shims:$W/bin:$PATH0"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_in out "merged $MC"; expect_not_in err "mise ERROR"
  stop; sc; start
  for t in bash env timeout sed grep tr head tail cat stat id sort uniq wc mv rm mkdir sleep readlink realpath dirname curl; do
    ln -sf "$(PATH="$W/bin:$PATH0" type -P "$t")" "$W/shimonly/$t"
  done
  EXTRA_ENV=(PATH="$W/mise/shims:$W/shimonly"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 2; expect_in err "jq not found on PATH"; expect_no_request
  fin

  case_ "jq missing, curl missing, or a curl older than 7.84 or of no known version: exit 2 before any request"
  sc; start
  mkdir -p "$W/nojq" "$W/oldcurl"
  local t
  for t in bash env timeout sed grep tr head tail cat stat id sort uniq wc mv rm mkdir sleep readlink realpath dirname; do
    ln -sf "$(type -P "$t")" "$W/nojq/$t"
  done
  RC=0; cenv PATH="$W/nojq" FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-merge" o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "jq not found on PATH"
  ln -sf "$W/bin/jq" "$W/nojq/jq"
  RC=0; cenv PATH="$W/nojq" FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-wait" o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "curl not found on PATH"
  for v in "curl 7.83.1 (x86_64-pc-linux-gnu) libcurl/7.83.1" "curl 6.99.0" "something else" ""; do
    printf '#!/usr/bin/env bash\ncase "$*" in *--version*) printf "%%s\\nRelease-Date: x\\n" "%s"; exit 0 ;; esac\nexec "%s" "$@"\n' "$v" "$REAL_CURL" >"$W/oldcurl/curl"; chmod +x "$W/oldcurl/curl"
    EXTRA_ENV=(PATH="$W/oldcurl:$W/bin:$PATH0"); run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 2; case $v in curl\ [0-9]*) expect_in err "is too old: 7.84 or newer is needed" ;; *) expect_in err "cannot tell the version of curl" ;; esac
  done
  expect_no_request
  for v in "curl 7.84.0 (x)" "curl 8.0.1"; do
    printf '#!/usr/bin/env bash\ncase "$*" in *--version*) printf "%%s\\n" "%s"; exit 0 ;; esac\nexec "%s" "$@"\n' "$v" "$REAL_CURL" >"$W/oldcurl/curl"; chmod +x "$W/oldcurl/curl"
    EXTRA_ENV=(PATH="$W/oldcurl:$W/bin:$PATH0"); run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks --keep-branch; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 0; expect_in out "merged $MC"; stop; sc; start
  done
  fin

  case_ "token file: mode, missing, symlink, owner-only, missing key"
  sc; start
  for m in 644 660 640 604 700; do
    cp "$W/env" "$W/env.$m"; chmod "$m" "$W/env.$m"
    ENV_OVERRIDE="$W/env.$m" run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1
    expect_rc 2; expect_in err "mode 0600 or 0400"; expect_not_in err "$FTOK"
  done
  cp "$W/env" "$W/env.400"; chmod 400 "$W/env.400"
  ENV_OVERRIDE="$W/env.400" run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1; expect_rc 0
  ENV_OVERRIDE="$W/nonexistent" run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1; expect_rc 2; expect_in err "not found"
  ln -sf "$W/env" "$W/env.link"
  ENV_OVERRIDE="$W/env.link" run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1; expect_rc 2; expect_in err "regular file"
  mkdir -p "$W/envdir"; chmod 700 "$W/envdir"
  ENV_OVERRIDE="$W/envdir" run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1; expect_rc 2
  printf 'OTHER=1\n' >"$W/env.nokey"; chmod 600 "$W/env.nokey"
  ENV_OVERRIDE="$W/env.nokey" run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1; expect_rc 2; expect_in err "no token"
  ENV_OVERRIDE="" ; unset ENV_OVERRIDE
  fin

  case_ "the token travels in a header file descriptor, never in argv, logs or output"
  sc; start
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX"
  expect_rc 0
  expect_in curl.args '@/dev/fd/'
  expect_not_in curl.args "Authorization"
  expect_not_in curl.args "token "
  fin

  case_ "a TOKEN, _FORGE_TOKEN or API exported by the caller never lets the token reach a child's environment"
  sc; start
  : >"$W/envlog"
  EXTRA_ENV=(TOKEN=preexisting _FORGE_TOKEN=preexisting API=preexisting API_CODE=x API_BODY=y LIMIT=7)
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX"; expect_rc 0
  EXTRA_ENV=(X_UNUSED=1)
  expect_in child.env "TOKEN=preexisting"; expect_in child.env "PATH="
  expect_not_in child.env "$FTOK"
  : >"$W/child.env"; EXTRA_ENV=(TOKEN=preexisting _FORGE_TOKEN=preexisting API=preexisting)
  run pr-open o/r --head feat --base main --title "Add thing (#12)" --body-file "$W/body" --label bug; expect_rc 0
  EXTRA_ENV=(X_UNUSED=1)
  expect_in child.env "TOKEN=preexisting"; expect_not_in child.env "$FTOK"
  rm -f "$W/envlog"; fin

  case_ "SHELLOPTS=allexport in the caller's environment does not export the token either"
  sc; start
  : >"$W/envlog"
  EXTRA_ENV=(SHELLOPTS=allexport)
  RC=0; cenv SHELLOPTS=allexport FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-merge" o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX" >"$W/out" 2>"$W/err" || RC=$?
  EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_in child.env "PATH="; expect_not_in child.env "$FTOK"
  rm -f "$W/envlog"; fin

  case_ "curl never reads a curlrc (-v in ~/.curlrc, \$CURL_HOME or \$XDG_CONFIG_HOME would print the Authorization header)"
  sc; start
  mkdir -p "$W/chome" "$W/xdg"
  printf -- '-v\n' >"$W/home/.curlrc"; printf -- '-v\n' >"$W/chome/.curlrc"; printf -- '-v\n' >"$W/xdg/curlrc"
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX"; expect_rc 0
  expect_not_in err "Authorization"; expect_not_in err "> GET"
  stop; sc; start
  EXTRA_ENV=(CURL_HOME="$W/chome"); run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks --keep-branch; expect_rc 0
  expect_not_in err "Authorization"; expect_not_in err "> GET"
  stop; sc; start
  EXTRA_ENV=(XDG_CONFIG_HOME="$W/xdg" CURL_HOME="$W/chome"); run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1; expect_rc 4
  EXTRA_ENV=(X_UNUSED=1)
  expect_not_in err "Authorization"; expect_not_in err "> GET"
  # every call starts with -q --noproxy '*', save the version check, which is exactly "-q --version", once
  local nall nver
  nall=$(grep -c '^ARGV:' "$W/curl.args"); nver=$(grep -cx 'ARGV: -q --version' "$W/curl.args" || true)
  [ "$(grep -c '^ARGV: -q --noproxy \\\* ' "$W/curl.args")" = $((nall - nver)) ] && [ "$nver" = 1 ] && ok || bad "a curl call does not start with -q --noproxy '*': $(head -c 300 "$W/curl.args")"
  rm -f "$W/home/.curlrc"; fin

  case_ "no proxy from the environment ever sees a request"
  sc; start; start2
  EXTRA_ENV=(http_proxy="http://127.0.0.1:$PORT2" https_proxy="http://127.0.0.1:$PORT2" HTTPS_PROXY="http://127.0.0.1:$PORT2" ALL_PROXY="http://127.0.0.1:$PORT2" all_proxy="http://127.0.0.1:$PORT2" HTTP_PROXY="http://127.0.0.1:$PORT2")
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX"; expect_rc 0
  EXTRA_ENV=(X_UNUSED=1)
  [ ! -s "$W/log2" ] && ok || bad "the proxy got: $(head -c 200 "$W/log2")"
  [ -s "$W/log" ] && ok || bad "the forge got no request"
  stop2; fin

  case_ "a wrong token: HTTP status and message, exit 1, no token printed"
  sc; start
  printf 'GITEA_AGENTS_TOKEN=%s\n' "wrong-$FTOK" >"$W/env.wrong"; chmod 600 "$W/env.wrong"
  ENV_OVERRIDE="$W/env.wrong" run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1
  expect_rc 5; expect_in err "HTTP 401: bad token"; expect_not_in err "wrong-"; expect_in log "auth=bad"
  expect_not_in err "Authorization"; unset ENV_OVERRIDE
  stop

  case_ "an HTTP error prints status and message only"
  sc '.fail=[{match:"GET /user",code:500,message:"boom inside"}]'; start
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks
  expect_rc 1; expect_in err "HTTP 500: boom inside"; expect_count '/merge' 0
  fin

  case_ "connection refused: pr-wait exit 5 (an error is no verdict), the others exit 1"
  sc; start; stop
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context x --timeout 0 --interval 1
  expect_rc 5; expect_in err "cannot talk to the forge"
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --no-checks; expect_rc 1; expect_in err "cannot talk to the forge"
  run pr-open o/r --head feat --base main --title "Add thing (#12)" --body-file "$W/body"; expect_rc 1; expect_in err "(curl exit 7); nothing was created"
  run job-log o/r 5 --out "$W/logs"; expect_rc 1; expect_in err "cannot talk to the forge"

  case_ "bad repo and unknown option exit 2"
  sc; start
  run pr-wait onlyone 7 --sha "${SHA:0:7}" --context x; expect_rc 2
  run pr-wait o/r 7 --bogus; expect_rc 2
  expect_no_request; fin
}

# ---------------------------------------------------------------- open
open_args() { printf '%s\n' o/r --head feat --base main --title "$1" --body-file "$2"; }
g_open() {
  local title="Add thing (#12)" b
  case_ "pr-open default is a draft"
  sc; start
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"
  expect_rc 0; expect_in out "101 http://stub/pulls/101"
  expect_count '^POST /api/v1/repos/o/r/pulls ' 1
  b=$(posted_body '^POST /api/v1/repos/o/r/pulls ')
  [ "$(jq -r .title <<<"$b")" = "WIP: Add thing (#12)" ] && ok || bad "title: $b"
  [ "$(jq -r '.head + .base' <<<"$b")" = "featmain" ] && ok || bad "head/base: $b"
  [ "$(jq -c .labels <<<"$b")" = "[]" ] && ok || bad "labels: $b"
  [ "$(jq -r .body <<<"$b")" = "$(cat "$W/body")"$'\n' ] || [ "$(jq -r .body <<<"$b" | head -n1)" = "Does a thing." ] && ok || bad "body: $b"
  fin

  case_ "pr-open --ready has no prefix; repo-qualified references"
  sc; start
  printf 'x\n\nCloses o/r#9\n' >"$W/b2"
  run pr-open o/r --head feat --base main --title "Thing (o/r#9)" --body-file "$W/b2" --ready
  expect_rc 0
  b=$(posted_body '^POST ')
  [ "$(jq -r .title <<<"$b")" = "Thing (o/r#9)" ] && ok || bad "title: $b"
  fin

  case_ "pr-open refuses a title without a trailing issue reference"
  sc; start
  for t in "Add thing" "Add thing (#12) more" "Add (#12" "Add (#x)" "Add thing #12"; do
    run pr-open o/r --head feat --base main --title "$t" --body-file "$W/body"
    expect_rc 2; expect_in err "issue reference"
  done
  expect_no_request; fin

  case_ "pr-open refuses a body whose last non-empty line is not Closes"
  sc; start
  printf 'Closes #12\nand more text\n' >"$W/b3"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b3"; expect_rc 2; expect_in err "Closes"
  printf 'Closes #12 now\n' >"$W/b3"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b3"; expect_rc 2
  printf 'text only\n' >"$W/b3"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b3"; expect_rc 2
  : >"$W/b3"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b3"; expect_rc 2
  printf 'x\nCloses #5\n\n   \n' >"$W/b3"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b3"; expect_rc 0
  fin

  case_ "pr-open --promotion: no references needed, no Closes allowed"
  sc; start
  printf 'Promote main.\n' >"$W/b4"
  run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/b4" --promotion; expect_rc 0
  expect_count '^POST ' 1
  run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/body" --promotion; expect_rc 2; expect_in err "Closes"
  printf 'Promote.\n\n  closes #3\n' >"$W/b4"
  run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/b4" --promotion; expect_rc 2
  expect_count '^POST ' 1
  fin

  case_ "pr-open refuses attribution and session links, in title and body, even with --promotion"
  sc; start
  printf 'x\nCo-Authored-By: Someone <a@b.c>\n\nCloses #12\n' >"$W/b5"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b5"; expect_rc 2; expect_in err "Co-Authored-By"
  printf 'Generated with Claude Code\n\nCloses #12\n' >"$W/b5"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b5"; expect_rc 2; expect_in err "Generated-with"
  printf 'See https://claude.ai/code/session_abc\n\nCloses #12\n' >"$W/b5"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b5"; expect_rc 2; expect_in err "session link"
  printf 'plain\n' >"$W/b5"
  run pr-open o/r --head feat --base main --title "Generated with [Claude Code] (#1)" --body-file "$W/b5" --promotion; expect_rc 2; expect_in err "the title"
  run pr-open o/r --head feat --base main --title "x claude.ai/code/session_1" --body-file "$W/b5" --promotion; expect_rc 2
  expect_no_request; fin

  case_ "pr-open: attribution is matched narrowly and without case; ordinary text passes"
  sc; start
  for b in "GENERATED WITH [CLAUDE CODE]" "generated with claude" "CO-AUTHORED-BY: x" "  co-authored-by: x" "see https://CLAUDE.AI/code/Session_1"; do
    printf '%s\n\nCloses #12\n' "$b" >"$W/b5"
    run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b5"; expect_rc 2
  done
  expect_no_request
  printf 'Generated with protoc and a co-authored-by: note inside a line.\n\nCloses #12\n' >"$W/b5"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/b5"; expect_rc 0
  fin

  case_ "pr-open refuses a title that already has any of the four draft marks, any case"
  sc; start
  for t in "WIP: x (#12)" "[WIP] x (#12)" "Draft: x (#12)" "[Draft] x (#12)" "draft: x (#12)" "[DRAFT] x (#12)" "  [draft] x (#12)"; do
    run pr-open o/r --head feat --base main --title "$t" --body-file "$W/body"; expect_rc 2; expect_in err "draft mark"
  done
  expect_no_request
  run pr-open o/r --head feat --base main --title "Drafting a thing (#12)" --body-file "$W/body"; expect_rc 0
  fin

  case_ "pr-open --promotion refuses every closing keyword before an issue reference, anywhere in the body"
  sc; start
  for b in "Fixes #12" "Resolves o/r#3" "- closes #4" "close #5" "Closed #6" "fixed: #7" "RESOLVED #8" "resolve o/r#9" "fix #1" "Promote.\n\nThis also closes\n#4 for good." "Closes https://forge.test/o/r/issues/5" "see (fixes #3) in text" "Resolves https://forge.test/o/r/pulls/5"; do
    printf '%b\n\nTail text.\n' "$b" >"$W/b4"
    run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/b4" --promotion; expect_rc 2; expect_in err "closing keyword"
  done
  expect_no_request
  for b in "Promote main." "This prefix #3 note, a suffix: #4, disclose 5, fixture #6" "Closes the loop; fixes later; resolve nothing." "Closes"; do
    printf '%s\n' "$b" >"$W/b4"
    run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/b4" --promotion; expect_rc 0
  done
  fin

  case_ "pr-open --promotion: a closing keyword before !N, OWNER/REPO!N or a merge request link is refused, in the body and in the title"
  sc; start
  for b in "Closes !12" "fixes o/r!12" "Resolves !3." "closes https://forge.test/o/r/-/merge_requests/5" "Fixed: euhedral/RustEE!53"; do
    printf 'Promote.\n\n%s\n' "$b" >"$W/b4"
    run pr-open o/r --head feat --base main --title "Promote the branch" --body-file "$W/b4" --promotion; expect_rc 2; expect_in err "closing keyword"; expect_in err "body"
    printf 'Promote.\n' >"$W/b4"
    run pr-open o/r --head feat --base main --title "$b" --body-file "$W/b4" --promotion; expect_rc 2; expect_in err "closing keyword"; expect_in err "title"
  done
  for b in "Fixes #3 later" "Closes o/r#4" "resolved: #5"; do
    run pr-open o/r --head feat --base main --title "$b" --body-file "$W/b4" --promotion; expect_rc 2; expect_in err "title"
  done
  expect_no_request
  for b in "Promote !12" "Promote the prefix !3 and o/r!4" "The fixture !5"; do
    run pr-open o/r --head feat --base main --title "$b" --body-file "$W/b4" --promotion; expect_rc 0
  done
  fin

  case_ "pr-open refuses a title that already has a WIP mark"
  sc; start
  run pr-open o/r --head feat --base main --title "WIP: $title" --body-file "$W/body"; expect_rc 2
  run pr-open o/r --head feat --base main --title "[wip] $title" --body-file "$W/body"; expect_rc 2
  expect_no_request; fin

  case_ "pr-open resolves labels to ids (exactly once), across pages"
  sc '.cap=2'; start
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body" --label bug --label feature
  expect_rc 0
  b=$(posted_body '^POST ')
  [ "$(jq -c .labels <<<"$b")" = "[1,4]" ] && ok || bad "labels: $b"
  fin

  case_ "pr-open: a missing, duplicate or half-missing label creates nothing"
  sc; start
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body" --label nope; expect_rc 1; expect_in err "0 times"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body" --label dup; expect_rc 1; expect_in err "2 times"
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body" --label bug --label nope; expect_rc 1
  expect_count '^POST ' 0
  fin

  case_ "pr-open: once the create request was sent, a timeout, a reset, a 5xx, 408, 429, no status or a 2xx without a number is exit 6 (the PR may exist)"
  local code
  mkdir -p "$W/bin8"
  for code in 28 52 56; do
    printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/pulls"*) exit %s ;; esac\nexec "%s" "$@"\n' "$code" "$REAL_CURL" >"$W/bin8/curl"; chmod +x "$W/bin8/curl"
    sc; start
    EXTRA_ENV=(PATH="$W/bin8:$W/bin:$PATH0"); run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 6; expect_in err "curl exit $code"; expect_in err "the PR may exist: look for it (head feat, base main)"; expect_not_in out "http"; stop
  done
  for code in 6 7; do
    printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/pulls"*) exit %s ;; esac\nexec "%s" "$@"\n' "$code" "$REAL_CURL" >"$W/bin8/curl"; chmod +x "$W/bin8/curl"
    sc; start
    EXTRA_ENV=(PATH="$W/bin8:$W/bin:$PATH0"); run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 1; expect_in err "curl exit $code"; expect_in err "nothing was created"; stop
  done
  printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/pulls"*) printf "{}\\n\\nxyz"; exit 0 ;; esac\nexec "%s" "$@"\n' "$REAL_CURL" >"$W/bin8/curl"; chmod +x "$W/bin8/curl"
  sc; start
  EXTRA_ENV=(PATH="$W/bin8:$W/bin:$PATH0"); run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 6; expect_in err "no HTTP status"; expect_in err "the PR may exist"; stop
  for code in 500 502 504 408 429; do
    sc ".fail=[{match:\"POST /repos/o/r/pulls\",code:$code,message:\"gateway\"}]"; start
    run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; expect_rc 6; expect_in err "HTTP $code: gateway; the PR may exist"; stop
  done
  local b
  for b in '{message:"proxy page"}' '{number:"101",html_url:"x"}' '[]' '"x"'; do
    sc ".fail=[{match:\"POST /repos/o/r/pulls\",code:201,body:$b}]"; start
    run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; expect_rc 6; expect_in err "the forge answered 201, but the reply has no pull request number; the PR may exist"; expect_not_in out "http"; stop
  done
  sc; start; stop
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; expect_rc 1; expect_in err "nothing was created"

  case_ "pr-open: a command that fails under set -e is exit 1 before the create request and exit 6 after it, never its own code"
  sc; start
  EXTRA_ENV=('JQ_FAIL_ON={head: $h'); run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 1; expect_in err "pr-open: stopped by a command that failed (exit 5)"; expect_count '^POST ' 0; stop
  # a tr that fails on empty input: the base URL goes through it first, the empty X-Total-Count of the create answer then
  mkdir -p "$W/bin9"
  printf '#!/bin/bash -p\nin=$(cat; printf x); in=${in%%x}\n[ -n "$in" ] || exit 9\nprintf "%%s" "$in" | "%s" "$@"\n' "$(type -P tr)" >"$W/bin9/tr"; chmod +x "$W/bin9/tr"
  sc; start
  EXTRA_ENV=(PATH="$W/bin9:$W/bin:$PATH0"); run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 6; expect_in err "pr-open: stopped by a command that failed (exit 9)"; expect_count '^POST /api/v1/repos/o/r/pulls ' 1; expect_not_in out "http"
  fin

  case_ "pr-open: HTTP errors, usage errors"
  sc '.fail=[{match:"POST /repos/o/r/pulls",code:422,message:"head branch does not exist"}]'; start
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"
  expect_rc 1; expect_in err "HTTP 422: head branch does not exist; nothing was created"
  stop
  local c
  for c in 400 401 403 404 405 409 410 413 422 428; do
    sc ".fail=[{match:\"POST /repos/o/r/pulls\",code:$c,message:\"no\"}]"; start
    run pr-open o/r --head feat --base main --title "$title" --body-file "$W/body"; expect_rc 1; expect_in err "nothing was created"; stop
  done
  sc; start
  run pr-open o/r --head feat --base main --title "$title"; expect_rc 2
  run pr-open o/r --base main --title "$title" --body-file "$W/body"; expect_rc 2
  run pr-open o/r --head feat --base main --title "$title" --body-file "$W/missing"; expect_rc 2
  run pr-open --head feat --base main --title "$title" --body-file "$W/body"; expect_rc 2
  run pr-open o/r --head; expect_rc 2
  expect_no_request; fin
}

# ---------------------------------------------------------------- wait
g_wait() {
  local s7=${SHA:0:7} A='ci / ci-ok (pull_request)' B='lint (pull_request)'
  case_ "pr-wait: all named contexts success exits 0 (spaces and parentheses compared exactly)"
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"success"},{id:2,context:"lint (pull_request)",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --context "$B" --interval 1; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/commits/'"$SHA"'/statuses' 2   # page 1 with items, page 2 empty
  fin

  case_ "pr-wait: a context that has no status yet is never green (timeout exits 4 and names it)"
  sc; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --context "$B" --interval 1 --timeout 0
  expect_rc 4; expect_in err "$B"; expect_in err "no status yet"; expect_not_in err "$A ("
  fin

  case_ "pr-wait: pending keeps waiting, then times out"
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"pending"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 4; expect_in err "pending"
  fin

  case_ "pr-wait: becomes green over polls (none, pending, success)"
  sc '.statuses_seq=[[],[{id:1,context:"ci / ci-ok (pull_request)",status:"pending"}],[{id:1,context:"ci / ci-ok (pull_request)",status:"pending"},{id:2,context:"ci / ci-ok (pull_request)",status:"success"}]]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 150; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3
  fin

  case_ "pr-wait: the newest status wins, whatever the order of the list"
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"failure"},{id:2,context:"ci / ci-ok (pull_request)",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0; stop
  sc '.statuses=[{id:2,context:"ci / ci-ok (pull_request)",status:"success"},{id:1,context:"ci / ci-ok (pull_request)",status:"failure"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0; stop
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"success"},{id:2,context:"ci / ci-ok (pull_request)",status:"failure"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1; expect_in err "failure"; stop
  sc '.statuses=[{id:2,context:"ci / ci-ok (pull_request)",status:"failure"},{id:1,context:"ci / ci-ok (pull_request)",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1
  fin

  case_ "pr-wait: failure, error and a skipped status are not green, even while another context is pending"
  local st
  for st in failure error skipped weird; do
    sc ".statuses=[{id:1,context:\"$A\",status:\"$st\"}]"; start
    run pr-wait o/r 7 --sha "$s7" --context "$A" --context "$B" --interval 1 --timeout 150
    expect_rc 1; expect_in err "'$A' is $st"; stop
  done
  fin

  case_ "pr-wait: a similar context name does not count"
  sc '.statuses=[{id:1,context:"ci / ci-ok (push)",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 4
  fin

  case_ "pr-wait: head moved at the first read exits 3"
  sc; start
  run pr-wait o/r 7 --sha "bbbbbbb" --context "$A" --interval 1; expect_rc 3; expect_in err "head moved"
  expect_count '/statuses' 0
  fin

  case_ "pr-wait: head moving between polls exits 3"
  sc ".prs[\"7\"].head_seq=[\"$SHA\",\"$SHA\",\"$SHA2\"] | .statuses=[]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 150; expect_rc 3; expect_in err "head moved"
  fin

  case_ "pr-wait: statuses are read from the head commit, all pages"
  sc ".cap=2 | .statuses=[{id:1,context:\"x1\",status:\"success\"},{id:2,context:\"x2\",status:\"success\"},{id:3,context:\"x3\",status:\"success\"},{id:4,context:\"x4\",status:\"success\"},{id:5,context:\"$A\",status:\"success\"}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  expect_count "statuses\\?sort=leastindex&page=3" 1
  fin

  case_ "pr-wait reads the statuses of the full head sha, not of the prefix or the branch name"
  sc ".statuses_by_sha={\"$SHA\":[{id:1,context:\"$A\",status:\"success\"}],feat:[{id:1,context:\"$A\",status:\"failure\"}],\"$s7\":[]}"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/commits/'"$SHA"'/statuses' 2
  expect_count '/commits/(feat|main|'"$s7"')/' 0
  fin

  case_ "the stub refuses statuses of a ref it does not know (the pins above rest on it)"
  sc; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  RC=0; cenv "$REAL_CURL" -q --noproxy '*' -s -o /dev/null -w '%{http_code}' -H @<(printf 'Authorization: token %s\n' "$FTOK") "http://127.0.0.1:$PORT/api/v1/repos/o/r/commits/feat/statuses" >"$W/out" || RC=$?
  expect_in out 404
  fin

  case_ "pr-wait: a closed or merged PR exits 1 at once and does not wait"
  sc '.prs["7"].state="closed"'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000; expect_rc 1; expect_in err "not open"; expect_in err "closed"
  expect_count '/statuses' 0; stop
  sc '.prs["7"].state="closed" | .prs["7"].merged=true'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000; expect_rc 1; expect_in err "already merged"
  expect_count '/statuses' 0; stop
  sc '.prs["7"].state="weird"'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000; expect_rc 1; expect_in err "not open"
  stop
  sc '.prs["7"].head_seq=["'"$SHA"'","'"$SHA"'"] | .statuses=[]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 4
  fin

  case_ "pr-wait: a status without a numeric id, of any context, makes the read not count (read again, then exit 5 at the timeout), never a guess from the list order"
  local bad
  for bad in '{context:"'"$A"'",status:"success"}' '{id:"9",context:"'"$A"'",status:"success"}' '{id:null,context:"'"$A"'",status:"success"}' '{context:"other",status:"failure"}'; do
    sc ".statuses=[{id:2,context:\"$A\",status:\"failure\"},$bad]"; start
    run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5
    expect_in err "the last poll failed: the statuses of ${SHA:0:12} cannot be counted: 1 row(s) of the list have no numeric id"
    expect_count '/statuses\?sort=leastindex&page=1&' 3; expect_sleeps "2 2"; stop
  done
  sc ".statuses=[{context:\"other\",status:\"failure\"},{id:1,context:\"$A\",status:\"success\"}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "no numeric id"; expect_not_in out "success"; stop
  # a row without an id read on both pages stands in for a row written between them (id 4, a failure) that the
  # pages never show: the count would add up (2 ids + 2 rows without one = 4); the read must not count
  sc ".status_reads=[{pages:[[{id:3,context:\"y\",status:\"success\"},{context:\"x\",status:\"success\"}],[{context:\"x\",status:\"success\"},{id:1,context:\"$A\",status:\"success\"}]],totals:[3,4]}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "2 row(s) of the list have no numeric id"; expect_not_in out "success"
  fin

  case_ "pr-wait: --interval below 1 is refused"
  sc; start
  for st in 0 00 -1 abc 1.5 ""; do run pr-wait o/r 7 --sha "$s7" --context x --interval "$st"; expect_rc 2; expect_in err "--interval"; done
  expect_no_request; fin

  case_ "pr-wait: an HTTP error or a network error is retried (not a verdict) and ends with exit 5 only at the timeout"
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:500,message:"restarting",count:2}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 150; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3; stop
  sc '.fail=[{match:"GET /repos/o/r/commits/",code:502,message:"bad gateway",count:2}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 150; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3; stop
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:503,message:"down"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "HTTP 503: down"; expect_in err "timeout after 0s"; stop
  mkdir -p "$W/bin5"
  printf '#!/usr/bin/env bash\ncase "$*" in *--version*) exec "%s" "$@" ;; esac\nn=$(cat "%s/cnt" 2>/dev/null || echo 0); echo $((n + 1)) >"%s/cnt"\n[ "$n" -ge 2 ] || exit 7\nexec "%s" "$@"\n' "$REAL_CURL" "$W" "$W" "$REAL_CURL" >"$W/bin5/curl"; chmod +x "$W/bin5/curl"
  rm -f "$W/cnt"; sc; start
  EXTRA_ENV=(PATH="$W/bin5:$W/bin:$PATH0"); run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 150; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1
  fin

  case_ "pr-wait: a command that fails under set -e is exit 5 (an error, never a verdict), never its own code"
  mkdir -p "$W/bin10"; printf '#!/bin/bash -p\nexit 3\n' >"$W/bin10/sleep"; chmod +x "$W/bin10/sleep"
  sc '.statuses=[{id:1,context:$ctx,status:"pending"}]'; start
  EXTRA_ENV=(PATH="$W/bin10:$W/bin:$PATH0"); run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 5; expect_in err "pr-wait: stopped by a command that failed (exit 3)"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1
  fin

  case_ "the suite's sleep shim: the 201st pause since the stub started fails, and the case is told"
  sc '.statuses=[{id:1,context:$ctx,status:"pending"}]'; start
  printf '1\n%.0s' {1..200} >"$W/sleeps"   # 200 pauses already taken, so the wait's first pause is over the cap
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000
  expect_rc 5; expect_in err "sleep shim: more than 200 pauses"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1
  [ -e "$W/sleep.cap" ] && ok || bad "the sleep shim left no marker"
  rm -f "$W/sleep.cap"; fin

  case_ "pr-wait: a red context is exit 1 and an error is exit 5: the codes differ"
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"failure"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1; stop
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:500,message:"x"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5
  fin

  case_ "pr-wait: statuses are requested in an explicit order, a repeated row counts once, a skipped row or a missing header is read again and then an error"
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"pending\"},{id:2,context:\"$A\",status:\"success\"}],[{id:2,context:\"$A\",status:\"success\"},{id:3,context:\"$B\",status:\"success\"}]]}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --context "$B" --interval 1 --timeout 0; expect_rc 0
  expect_count '/statuses\?sort=leastindex&page=1&limit=50 ' 1; expect_count '/statuses\?(page|limit)' 0; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"pending\"}]],total:2},{pages:[[{id:1,context:\"$A\",status:\"pending\"},{id:2,context:\"$A\",status:\"success\"}]],total:2}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0; expect_count '/statuses\?sort=leastindex&page=1&' 2; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"success\"}]],total:2}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "do not add up: 1 distinct rows read, the X-Total-Count of the last page says 2"; expect_count '/statuses\?sort=leastindex&page=1&' 3; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"success\"}]],total:null}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "a page of the list has no numeric X-Total-Count header"; expect_count '/statuses\?sort=leastindex&page=1&' 3; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"success\"}]],total:null},{pages:[[{id:1,context:\"$A\",status:\"success\"}]]}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  fin

  case_ "pr-wait: the newest status is the highest id even when it comes on an earlier page or ties on time"
  sc ".status_reads=[{pages:[[{id:9,context:\"$A\",status:\"failure\"}],[{id:3,context:\"$A\",status:\"success\"}]]}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1; expect_in err "failure"; stop
  sc ".status_reads=[{pages:[[{id:3,context:\"$A\",status:\"failure\"}],[{id:9,context:\"$A\",status:\"success\"}]]},{pages:[[{id:9,context:\"$A\",status:\"success\"},{id:3,context:\"$A\",status:\"failure\"}]]}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  fin

  case_ "pr-wait: rows with the same time and different ids: the highest id is the newest, in either order"
  local T='created_at:"2026-01-01T00:00:00Z",updated_at:"2026-01-01T00:00:00Z"'
  sc ".statuses=[{id:7,context:\"$A\",status:\"failure\",$T},{id:3,context:\"$A\",status:\"success\",$T}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1; stop
  sc ".statuses=[{id:3,context:\"$A\",status:\"success\",$T},{id:7,context:\"$A\",status:\"failure\",$T}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 1; stop
  sc ".statuses=[{id:8,context:\"$A\",status:\"success\",$T},{id:2,context:\"$A\",status:\"failure\",$T}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0; stop
  sc ".statuses=[{id:2,context:\"$A\",status:\"failure\",$T},{id:8,context:\"$A\",status:\"success\",$T}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 0
  fin

  case_ "pr-wait: a server that ignores the page parameter is an error (exit 5 at the timeout)"
  sc ".status_reads=[{pages:[[{id:1,context:\"$A\",status:\"success\"}],[{id:1,context:\"$A\",status:\"success\"}]],total:1}]"; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 0; expect_rc 5; expect_in err "ignores paging"
  fin

  case_ "pr-wait: a context whose name starts with the named one does not stand in for it"
  sc '.statuses=[{id:1,context:"ci",status:"failure"},{id:2,context:"ci-extra",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context ci --interval 1 --timeout 0; expect_rc 1; expect_in err "'ci' is failure"; stop
  sc '.statuses=[{id:1,context:"ci",status:"success"},{id:2,context:"ci-extra",status:"failure"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context ci --interval 1 --timeout 0; expect_rc 0; stop
  sc '.statuses=[{id:5,context:"ci-extra",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context ci --interval 1 --timeout 0; expect_rc 4; expect_in err "no status yet"
  fin

  case_ "pr-wait: the context name is compared exactly, case included"
  sc '.statuses=[{id:1,context:"ci",status:"failure"},{id:2,context:"CI",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context ci --interval 1 --timeout 0; expect_rc 1; expect_in err "'ci' is failure"; stop
  sc '.statuses=[{id:2,context:"Ci",status:"success"}]'; start
  run pr-wait o/r 7 --sha "$s7" --context ci --interval 1 --timeout 0; expect_rc 4; expect_in err "no status yet"
  fin

  case_ "pr-wait: usage errors exit 2 with no request"
  sc; start
  run pr-wait o/r 7 --sha "$s7"; expect_rc 2; expect_in err "context"
  run pr-wait o/r 7 --sha "aaaaaa" --context x; expect_rc 2
  run pr-wait o/r 7 --context x; expect_rc 2
  run pr-wait o/r x --sha "$s7" --context x; expect_rc 2
  run pr-wait o/r 7 --sha "$s7" --context x --timeout abc; expect_rc 2
  run pr-wait o/r 7 --sha "$s7" --context x --interval -1; expect_rc 2
  expect_no_request; fin

  case_ "pr-wait: 400, 401, 403, 404, 410 or 422 on the PR read ends the wait at once with exit 5 and the answer"
  local c
  for c in 400 401 403 404 410 422; do
    sc ".fail=[{match:\"GET /repos/o/r/pulls/7$\",code:$c,message:\"no such thing\"}]"; start
    run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 1 --timeout 100000; expect_rc 5
    expect_in err "HTTP $c: no such thing (reading the PR; waiting does not change this)"; expect_not_in err "timeout"
    expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1; expect_sleeps ""; stop
  done
  sc; start
  run pr-wait o/r 8 --sha "$s7" --context "$A" --interval 1 --timeout 100000; expect_rc 5; expect_in err "HTTP 404: pull request does not exist"
  fin

  case_ "pr-wait: curl errors, 408, 429 and 5xx on the PR read, and a 404 on the statuses read, are retried"
  for c in 408 429 500 503; do
    sc ".fail=[{match:\"GET /repos/o/r/pulls/7$\",code:$c,message:\"later\",count:1}]"; start
    run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 9 --timeout 100000; expect_rc 0
    expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 2; expect_sleeps "9"; stop
  done
  sc '.fail=[{match:"GET /repos/o/r/commits/",code:404,message:"commit does not exist",count:2}]'; start
  run pr-wait o/r 7 --sha "$s7" --context "$A" --interval 9 --timeout 100000; expect_rc 0; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3; expect_sleeps "9 9"
  fin
}

# ---------------------------------------------------------------- merge
M() { run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" "$@"; }
g_merge() {
  local b why
  case_ "pr-merge merges: request body, output, token hygiene"
  sc; start
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"
  expect_count '^POST /api/v1/repos/o/r/pulls/7/merge ' 1
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .do <<<"$b")" = merge ] && ok || bad "Do: $b"
  [ "$(jq -r .merge_title_field <<<"$b")" = "Merge branch 'feat' into 'main'" ] && ok || bad "title: $b"
  [ "$(jq -r .merge_message_field <<<"$b")" = "$(cat "$W/msg")" ] && ok || bad "message: $b"
  [ "$(jq -r .head_commit_id <<<"$b")" = "$SHA" ] && ok || bad "head_commit_id: $b"
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = true ] && ok || bad "delete flag: $b"
  expect_in curl.args '@/dev/fd/'
  fin

  case_ "pr-merge --keep-branch and --no-checks"
  sc '.statuses=[]'; start
  M --no-checks --keep-branch; expect_rc 0
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = false ] && ok || bad "delete flag: $b"
  fin

  case_ "refusal 1: the acting account is forge-admin"
  sc '.user="forge-admin"'; start
  M --context "$CTX"; expect_rc 3; expect_in err "forge-admin"; expect_no_merge; fin

  case_ "refusal 1: the login in any case, a site admin, an answer without a string login"
  for u in '{login:"Forge-Admin"}' '{login:"FORGE-ADMIN",is_admin:false}' '{login:"agents",is_admin:true}' '{login:"agents",is_admin:"true"}' '{login:"agents",is_admin:1}' '{is_admin:false}' '{}' '{login:5}' '{login:null}' '{login:""}' '[]' '"agents"'; do
    sc ".user_raw=$u"; start
    M --context "$CTX"; expect_rc 3; expect_in err "account"; expect_no_merge; stop
  done
  sc '.user_raw={login:"agents",is_admin:false}'; start
  M --context "$CTX"; expect_rc 0; stop
  sc '.user_raw={login:"agents"}'; start
  M --context "$CTX"; expect_rc 0; fin

  case_ "refusal 2: closed PR, merged PR"
  sc '.prs["7"].state="closed"'; start
  M --context "$CTX"; expect_rc 3; expect_in err "not open"; expect_no_merge; stop
  sc '.prs["7"].state="closed" | .prs["7"].merged=true'; start
  M --context "$CTX"; expect_rc 3; expect_in err "already merged"; expect_no_merge; fin

  case_ "refusal 3: draft by WIP:, [wip], any case, or the draft field"
  for t in "WIP: x (#1)" "wip: x (#1)" "[WIP] x (#1)" "[Wip] x" "Draft: x (#1)" "draft: x" "DRAFT: x" "[Draft] x" "[DRAFT] x" "  [draft] x"; do
    sc ".prs[\"7\"].title=\"$t\" | .prs[\"7\"].draft=false"; start   # the title alone (the forge's draft field says false)
    M --context "$CTX"; expect_rc 3; expect_in err "draft"; expect_no_merge; stop
    sc ".prs[\"7\"].title=\"$t\""; start   # the forge derives the draft field from the title
    M --context "$CTX"; expect_rc 3; expect_in err "draft"; expect_no_merge; stop
  done
  for t in true '"true"' 1 '"yes"' '{}'; do
    sc ".prs[\"7\"].draft=$t"; start
    M --context "$CTX"; expect_rc 3; expect_in err "draft"; expect_no_merge; stop
  done
  sc '.prs["7"].title="Drafting and wiping (#1)" | .prs["7"].draft=null'; start
  M --context "$CTX"; expect_rc 0; fin

  case_ "refusal 4: label final (on the PR or on the issue), labels unreadable"
  sc '.prs["7"].labels=[{name:"final"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge; stop
  sc '.issue_labels["7"]=[{name:"final"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge; stop
  sc '.fail=[{match:"GET /repos/o/r/issues/7/labels",code:500,message:"x"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
  sc 'del(.issue_labels)'; start
  M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
  sc 'del(.prs["7"].labels) | .prs["7"].labels=null'; start
  M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
  sc '.prs["7"].labels=[{name:"finalize"},{name:"not final"}] | .issue_labels["7"]=[{name:"Finals"}]'; start
  M --context "$CTX"; expect_rc 0; fin

  case_ "refusal 4: the label final in any case and with white space"
  for t in Final FINAL fInAl ' final' 'final ' $'\tFinal\n' '  FINAL  '; do
    sc ".prs[\"7\"].labels=[{name:\"bug\"},{name:$(jq -n --arg t "$t" '$t')}]"; start
    M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge; stop
    sc ".issue_labels[\"7\"]=[{name:$(jq -n --arg t "$t" '$t')}]"; start
    M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge; stop
  done
  fin

  case_ "FUNCNEST from the caller (1 to 6) drops no check: a PR labeled final is refused, with --no-checks and with --context"
  local fn how
  for fn in 1 2 3 4 5 6; do
    for how in --no-checks "--context=$CTX"; do
      sc '.prs["7"].labels=[{name:"final"}]'; start
      if [ "$how" = --no-checks ]; then EXTRA_ENV=(FUNCNEST="$fn"); M --no-checks; else EXTRA_ENV=(FUNCNEST="$fn"); M --context "$CTX"; fi
      EXTRA_ENV=(X_UNUSED=1)
      expect_rc 3; expect_in err "refused: the PR has the label 'final'; no merge request was sent"; expect_count '^POST ' 0; expect_not_in out "merged"
      expect_count ' auth=bad$' 0; stop
    done
  done
  fin

  # mutant FORGE_LIB_SED PR_MERGE_SED: copies of forge-lib.sh and pr-merge in $W/mut with a sed program applied
  # to each; the scripts under test are not changed.
  mutant() {
    rm -rf "$W/mut"; mkdir "$W/mut"
    sed -e "$1" "$SCRIPTS/forge-lib.sh" >"$W/mut/forge-lib.sh"; sed -e "$2" "$SCRIPTS/pr-merge" >"$W/mut/pr-merge"; chmod +x "$W/mut/pr-merge"
  }
  local s0=$SCRIPTS
  case_ "the last guard: with the FUNCNEST line taken out of a copy of forge-lib.sh, FUNCNEST=4 drops check_pr, and the merge request is not sent (flags exported by the caller are not taken)"
  mutant '/^unset -v FUNCNEST BASH_COMPAT; set +o posix$/d' ''
  ! grep -q 'FUNCNEST BASH_COMPAT' "$W/mut/forge-lib.sh" && ok || bad "the copy still has the FUNCNEST line"
  sc '.prs["7"].labels=[{name:"final"}]'; start
  SCRIPTS=$W/mut; EXTRA_ENV=(FUNCNEST=4 pr_checked=1 st_checked=1); M --no-checks; EXTRA_ENV=(X_UNUSED=1); SCRIPTS=$s0
  expect_rc 3; expect_in err "refused: the checks did not complete; no merge request was sent"; expect_not_in err "label 'final'"
  expect_count '^POST ' 0; expect_not_in out "merged"; fin

  case_ "the last guard: a copy of pr-merge whose check_statuses returns at once does not send the merge request"
  mutant '' '/^  local c st rc=0$/a\  return 0'
  ! cmp -s "$SCRIPTS/pr-merge" "$W/mut/pr-merge" && ok || bad "the copy of pr-merge is unchanged"
  sc '.statuses=[{id:1,context:$ctx,status:"failure"}]'; start
  SCRIPTS=$W/mut; EXTRA_ENV=(pr_checked=1 st_checked=1); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1); SCRIPTS=$s0
  expect_rc 3; expect_in err "refused: the checks did not complete; no merge request was sent"; expect_not_in err "is failure"
  expect_count '/statuses' 0; expect_count '^POST ' 0; fin

  case_ "the last guard: a copy of pr-merge whose check_pr returns at once on a retry does not send the merge again (the flags are reset before every retry)"
  mutant '' '/^  local again=\${1:-0} /a\  [ "$again" = 0 ] || return 0'
  ! cmp -s "$SCRIPTS/pr-merge" "$W/mut/pr-merge" && ok || bad "the copy of pr-merge is unchanged"
  sc '.merge_replies=[[405,"Please try again later"],[200,""]]'; start
  SCRIPTS=$W/mut; M --context "$CTX"; SCRIPTS=$s0
  expect_rc 3; expect_in err "refused: the checks did not complete; nothing was merged by this call"
  expect_count '^POST .*/merge ' 1; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1; expect_not_in out "merged"
  rm -rf "$W/mut"; fin

  case_ "refusal 4: labels that are not an array of objects with a string name are a refusal, on the PR and on the issue"
  for t in '["final"]' '["bug"]' '[1,2]' '[{id:1}]' '[{name:null}]' '[{name:5}]' '[null]' '[{name:"bug"},null]' '[{name:"bug"},"x"]' '[[{name:"final"}]]' '{name:"bug"}' '"bug"' 'null' '5' 'true'; do
    sc ".prs[\"7\"].labels=$t"; start
    M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
    sc ".issue_labels[\"7\"]=$t"; start
    M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
  done
  sc '.prs["7"].labels=[{name:"bug",id:1,color:"x"}] | .issue_labels["7"]=[{name:"feature"}]'; start
  M --context "$CTX"; expect_rc 0; stop
  sc; start
  EXTRA_ENV=(JQ_FAIL_ON=label_names); M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge; stop
  sc; start
  EXTRA_ENV=('JQ_FAIL_ON=index("final")'); M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_no_merge
  EXTRA_ENV=(X_UNUSED=1)
  fin

  case_ "refusal 5: head sha differs (also a prefix of it)"
  sc ".prs[\"7\"].head_sha=\"$SHA2\""; start
  M --context "$CTX"; expect_rc 3; expect_in err "head"; expect_no_merge; fin
  sc ".prs[\"7\"].head_sha=\"${SHA}0\""; start
  M --context "$CTX"; expect_rc 3; expect_no_merge; fin

  case_ "refusal 6: the message file"
  sc; start
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/missing" --context "$CTX"; expect_rc 3; expect_in err "missing"; expect_no_merge
  : >"$W/m"; run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 3; expect_in err "empty"; expect_no_merge
  printf ' \n\n' >"$W/m"; run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 3; expect_in err "empty"
  for why in "fixes #12" "o/r#3 done" "Co-Authored-By: A <a@b.c>" "co-authored-by: a" "Generated with Claude Code" "see claude.ai/code/session_x"; do
    printf 'ok title\n\n%s\n' "$why" >"$W/m"
    run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 3; expect_in err "the message"
  done
  expect_count '^POST .*/merge ' 0
  fin

  case_ "refusal 7: a named context is not success"
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"failure"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "failure"; expect_no_merge; stop
  sc '.statuses=[]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "missing"; expect_no_merge; stop
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"pending"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "pending"; expect_no_merge; stop
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"success"},{id:2,context:"ci / ci-ok (pull_request)",status:"error"}]'; start
  M --context "$CTX"; expect_rc 3; expect_no_merge; stop
  sc '.statuses=[{id:1,context:"ci / ci-ok (pull_request)",status:"success"}]'; start
  M --context "$CTX" --context "other (push)"; expect_rc 3; expect_in err "other (push)"; expect_no_merge
  expect_count '/statuses' 2   # one read (page 1 and the empty page 2), no waiting
  fin

  case_ "pr-merge reads the statuses of the head sha, not of the branch name or another ref"
  sc ".statuses_by_sha={\"$SHA\":[{id:1,context:\"$CTX\",status:\"success\"}],feat:[{id:1,context:\"$CTX\",status:\"failure\"}],main:[],\"${SHA:0:7}\":[]}"; start
  M --context "$CTX"; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/commits/'"$SHA"'/statuses' 2
  expect_count '/commits/(feat|main)/' 0
  fin

  case_ "usage: neither --context nor --no-checks, or both, exits 2 with no request"
  sc; start
  M; expect_rc 2; M --context x --no-checks; expect_rc 2
  run pr-merge o/r 7 --sha "${SHA:0:7}" --base main --message-file "$W/msg" --no-checks; expect_rc 2
  run pr-merge o/r 7 --sha "$SHA" --base main --no-checks; expect_rc 2
  expect_no_request; fin

  case_ "refusals are checked in the stated order"
  sc '.user="forge-admin" | .prs["7"].title="WIP: x"'; start
  M --context "$CTX"; expect_rc 3; expect_in err "forge-admin"; stop
  sc '.prs["7"].title="WIP: x" | .prs["7"].labels=[{name:"final"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "draft"; stop
  sc ".prs[\"7\"].labels=[{name:\"final\"}] | .prs[\"7\"].head_sha=\"$SHA2\""; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; stop
  sc ".prs[\"7\"].head_sha=\"$SHA2\""; start
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/missing" --context "$CTX"; expect_rc 3; expect_in err "head"; stop
  sc '.statuses=[]'; start
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/missing" --context "$CTX"; expect_rc 3; expect_in err "message"; stop
  sc '.prs["7"].state="closed" | .user="forge-admin"'; start
  M --context "$CTX"; expect_rc 3; expect_in err "forge-admin"
  fin

  case_ "transient 405 is retried, then merged"
  sc '.merge_replies=[[405,"Please try again later"],[405,"Please try again later"],[200,""]]'; start
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"; expect_count '^POST .*/merge ' 3
  fin

  case_ "a transient 405 whose body is plain text is retried too"
  sc '.merge_replies=[[405,"Please try again later","raw"],[200,""]]'; start
  M --context "$CTX"; expect_rc 0; expect_count '^POST .*/merge ' 2
  fin

  case_ "transient 405 that never clears stops after the bound (5 retries, 3 s apart)"
  sc '.merge_replies=[[405,"Please try again later"]]'; start
  M --context "$CTX"
  expect_rc 3; expect_count '^POST .*/merge ' 6; expect_in err "try again later"; expect_sleeps "3 3 3 3 3"
  fin

  case_ "any other 405 is a refusal, sent once and not retried"
  for why in "pull request is not open" "User not allowed to merge PR" "Not all required status checks successful" "Does not have enough approvals"; do
    sc ".merge_replies=[[405,\"$why\"]]"; start
    M --context "$CTX"; expect_rc 3; expect_in err "$why"; expect_count '^POST .*/merge ' 1; stop
  done
  fin

  case_ "a merge answered 409 is a refusal (3), other merge errors exit 6 with status and message"
  sc '.merge_replies=[[409,"head commit does not match"]]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "HTTP 409: head commit does not match"; expect_count '^POST .*/merge ' 1; stop
  sc '.merge_replies=[[500,"internal"]]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "HTTP 500: internal"
  fin

  case_ "a merge the forge accepts but the PR does not show exits 6"
  sc '.merge_no_effect=true'; start
  M --context "$CTX"; expect_rc 6; expect_in err "does not say merged"
  fin

  case_ "refusal 7: a status without a numeric id, of any context, makes the read not count: a refusal after 3 reads, never a guess from the list order"
  for t in '{context:$ctx,status:"success"}' '{id:"10",context:$ctx,status:"success"}' '{id:null,context:$ctx,status:"success"}' '{id:[3],context:$ctx,status:"success"}' '{context:"other",status:"failure"}'; do
    sc ".statuses=[{id:2,context:\$ctx,status:\"failure\"},$t]"; start
    M --context "$CTX"; expect_rc 3; expect_in err "1 row(s) of the list have no numeric id"; expect_no_merge; expect_count '/statuses\?sort=leastindex&page=1&' 3; stop
    sc ".statuses=[$t,{id:2,context:\$ctx,status:\"failure\"}]"; start
    M --context "$CTX"; expect_rc 3; expect_no_merge; stop
  done
  sc '.statuses=[{context:"other",status:"failure"},{id:1,context:$ctx,status:"success"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "no numeric id"; expect_no_merge; stop
  sc ".status_reads=[{pages:[[{id:3,context:\"y\",status:\"success\"},{context:\"x\",status:\"success\"}],[{context:\"x\",status:\"success\"},{id:1,context:\$ctx,status:\"success\"}]],totals:[3,4]}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "2 row(s) of the list have no numeric id"; expect_no_merge; fin

  case_ "refusal 6: references (#N, !N, issue or pull links) and attribution in the message; ordinary text passes"
  sc; start
  for why in "see !12" "(!3)" "fixes o/r#4" "http://forge.example.invalid/o/r/issues/5" "https://forge.example.invalid:3000/o/r/pulls/9" "https://github.com/o/r/pull/9" "HTTPS://X.TEST/o/r/ISSUES/3" \
      "GENERATED WITH [CLAUDE CODE]" "generated with claude" "Generated with [Claude Code](https://claude.com/claude-code)" "CO-AUTHORED-BY: x" "  Co-Authored-By: x" "see CLAUDE.AI/CODE/SESSION_1" "https://claude.ai/code/session_01abc"; do
    printf 'ok title\n\n%s\n' "$why" >"$W/m"
    run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 3; expect_in err "the message"
  done
  expect_count '^POST .*/merge ' 0
  stop
  for why in "generated with protoc" "Wow!1 and a list item (alpha)" "a co-authored-by: inside a line" "claude is a name, and a session is a thing" "see o/r issues page" "/issues/ alone"; do
    sc; start
    printf 'ok title\n\n%s\n' "$why" >"$W/m"
    run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 0; stop
  done
  fin

  case_ "a 405 retry reads the PR again and re-runs every refusal: nothing is merged on a changed PR"
  local R='.merge_replies=[[405,"Please try again later"]]'
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{labels:[{name:\"final\"}]}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_in err "nothing was merged by this call"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{issue_labels:{\"7\":[{name:\"Final\"}]}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{statuses:[{id:1,context:\$ctx,status:\"success\"},{id:2,context:\$ctx,status:\"failure\"}]}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "failure"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{head_sha:\"$SHA2\"}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "head"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{state:\"closed\"}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "not open"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{title:\"Draft: x\",draft:false}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "draft"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{labels:[\"final\"]}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "labels cannot be read"; expect_count '^POST .*/merge ' 1; stop
  sc "$R | .merge_replies=[[405,\"Please try again later\"],[405,\"Please try again later\"],[200,\"\"]] | .after_merge={\"2\":{prs:{\"7\":{labels:[{name:\"final\"}]}}}}"; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_count '^POST .*/merge ' 2; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3; expect_count '^GET /api/v1/repos/o/r/issues/7/labels' 3
  fin

  case_ "a retry on a PR that has become merged meanwhile is not success (exit 6, the state is said)"
  sc "$R | .after_merge={\"1\":{prs:{\"7\":{merged:true,state:\"closed\",merge_commit_sha:\"$SHA2\"}}}}"; start
  M --context "$CTX"; expect_rc 6; expect_in err "merged now"; expect_in err "$SHA2"; expect_not_in out "merged "; expect_count '^POST .*/merge ' 1
  fin

  case_ "after the last retry the PR is read again: not merged and mergeable, or merged"
  sc "$R"; start
  M --context "$CTX"
  expect_rc 3; expect_in err "HTTP 405: Please try again later"; expect_in err "after 5 retries the PR is not merged, mergeable: true"
  expect_count '^POST .*/merge ' 6; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; expect_not_in out "merged "; stop
  sc "$R | .prs[\"7\"].mergeable=false"; start
  M --context "$CTX"
  expect_rc 3; expect_in err "not merged, mergeable: false"; stop
  sc "$R | .prs[\"7\"].mergeable=null"; start
  M --context "$CTX"
  expect_rc 3; expect_in err "after 5 retries the PR is not merged, mergeable: unknown"; stop
  sc "$R | .after_merge={\"6\":{prs:{\"7\":{merged:true,state:\"closed\",merge_commit_sha:\"$SHA2\"}}}}"; start
  M --context "$CTX"
  expect_rc 6; expect_in err "after 5 retries"; expect_in err "merged (merge commit $SHA2)"; expect_not_in out "merged "
  stop; sc "$R | .fail=[{match:\"GET /repos/o/r/pulls/7$\",code:500,message:\"down\",skip:6}]"; start
  M --context "$CTX"; expect_rc 1; expect_in err "HTTP 405 after 5 retries, and the PR cannot be read again (HTTP 500: down); every merge request was answered 405"
  stop

  case_ "a read that fails while the PR is checked again before a retry says that the merge requests were sent and every one was answered 405 (exit 1)"
  sc "$R | .fail=[{match:\"GET /repos/o/r/pulls/7$\",code:500,message:\"down\",skip:1}]"; start
  M --context "$CTX"; expect_rc 1; expect_in err 'pr-merge: HTTP 500: down; 1 merge request(s) were sent and every one was answered 405 "try again later"'
  expect_count '^POST .*/merge ' 1; stop
  sc "$R | .fail=[{match:\"GET /repos/o/r/pulls/7$\",code:500,message:\"down\",skip:3}]"; start
  M --context "$CTX"; expect_rc 1; expect_in err 'HTTP 500: down; 3 merge request(s) were sent and every one was answered 405 "try again later"'
  expect_count '^POST .*/merge ' 3; stop
  sc "$R | .fail=[{match:\"GET /repos/o/r/commits/\",code:502,message:\"bad gateway\",skip:2}]"; start   # 2 requests per read: the page and the empty page
  M --context "$CTX"; expect_rc 1; expect_in err 'HTTP 502: bad gateway; 1 merge request(s) were sent and every one was answered 405 "try again later"'
  expect_count '^POST .*/merge ' 1; stop
  # the note is for the checks before a retry only: an error before the first merge request has none
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:500,message:"down"}]'; start
  M --context "$CTX"; expect_rc 1; expect_in err "pr-merge: HTTP 500: down"; expect_not_in err "answered 405"; expect_count '^POST ' 0
  fin

  case_ "a merge request that fails at the curl level (empty reply, curl exit 52): the PR is read again, up to 6 reads, before 'not merged' is said, and then only with 'may still complete'"
  sc '.merge_replies=[[0,""]]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "curl exit 52"; expect_in err "the PR is not merged at the last read (6 reads), but the merge may still complete"
  expect_not_in err "at this read"; expect_not_in out "merged"
  expect_count '^POST .*/merge ' 1; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; stop
  sc '.merge_replies=[[0,"applied"]]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "curl exit 52"; expect_in err "the PR is merged ($MC)"; expect_in err "no answer of this call said so"; expect_not_in out "merged"
  expect_count '^POST .*/merge ' 1; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 2; stop
  sc '.merge_replies=[[0,"later"]] | .lands_after=3'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the PR is merged ($MC)"; expect_not_in err "not merged"
  expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 4; stop
  sc '.merge_replies=[[0,"applied"]] | .fail=[{match:"GET /repos/o/r/pulls/7$",code:500,message:"nope",skip:1}]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the outcome is unknown"; expect_not_in err "not merged"; expect_not_in out "merged"
  fin

  case_ "a merge request that times out (curl exit 28) or is reset (56) is an open outcome too"
  local code
  mkdir -p "$W/bin3"
  for code in 28 56 18 55 35; do
    printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/merge"*) exit %s ;; esac\nexec "%s" "$@"\n' "$code" "$REAL_CURL" >"$W/bin3/curl"; chmod +x "$W/bin3/curl"
    sc; start
    EXTRA_ENV=(PATH="$W/bin3:$W/bin:$PATH0"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 6; expect_in err "curl exit $code"; expect_in err "may still complete"; expect_not_in err "at this read"
    expect_count '^POST .*/merge ' 0; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; stop   # the shim ate the request: one read before it, 6 after
  done
  fin

  case_ "curl exit 6 and 7 (could not resolve, could not connect) on the merge request mean it was not sent: exit 1, no re-read"
  for code in 6 7; do
    printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/merge"*) exit %s ;; esac\nexec "%s" "$@"\n' "$code" "$REAL_CURL" >"$W/bin3/curl"; chmod +x "$W/bin3/curl"
    sc; start
    EXTRA_ENV=(PATH="$W/bin3:$W/bin:$PATH0"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
    expect_rc 1; expect_in err "cannot send the merge request (curl exit $code); this request was not sent"; expect_not_in err "may still complete"
    expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 1; expect_not_in out "merged"; stop
  done
  fin

  case_ "after a 2xx the PR is read again, up to 6 times: a read that fails or is no pull request says the merge request answered 2xx, exit 6"
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:502,message:"bad gateway",skip:1}]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the merge request answered 200, and the PR cannot be read again (HTTP 502: bad gateway, 6 reads)"
  expect_not_in out "merged"; expect_count '^POST .*/merge ' 1; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; expect_sleeps "5 5 5 5 5"; stop
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:200,message:"proxy page",skip:1}]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the merge request answered 200, and the PR cannot be read again (the reply is not a pull request with a true or false merged field"
  expect_not_in out "merged"; stop
  sc '.fail=[{match:"GET /repos/o/r/pulls/7$",code:502,message:"bad gateway",skip:1,count:2}]'; start
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 4; expect_sleeps "5 5"; stop
  sc '.merge_no_effect=true'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the merge request answered 200, but the PR does not say merged (6 reads)"; expect_not_in out "merged"
  fin

  case_ "an open outcome counts a re-read only when merged is true or false: a 2xx reply that is no pull request is a failed read"
  for b in '{message:"proxy page"}' '{merged:"true"}' '{merged:null}' '[1]'; do
    sc ".merge_replies=[[403,\"nope\"]] | .merge_applies=true | .fail=[{match:\"GET /repos/o/r/pulls/7$\",code:200,body:$b,skip:1}]"; start
    M --context "$CTX"; expect_rc 6; expect_in err "the outcome is unknown"; expect_not_in err "not merged"; expect_not_in out "merged"; stop
  done
  fin

  case_ "a PR that merged into another base than --base (re-pointed between the last check and the merge) is exit 6, loudly"
  sc '.after_merge={"1":{prs:{"7":{base_ref:"release"}}}}'; start
  M --context "$CTX"; expect_rc 6; expect_in err "THE PR WAS MERGED INTO 'release', NOT INTO 'main' (merge commit $MC)"; expect_not_in out "merged"
  fin

  case_ "a merged PR without a merge commit sha after a 2xx is exit 6"
  sc '.after_merge={"1":{prs:{"7":{merge_commit_sha:null}}}}'; start
  M --context "$CTX"; expect_rc 6; expect_in err "has no merge commit sha"; expect_not_in out "merged"
  fin

  case_ "no HTTP status in the merge answer is an open outcome (exit 6), and the PR is read again"
  printf '#!/usr/bin/env bash\ncase "$*" in *"-X POST"*"/merge"*) printf "{}\\n\\nxyz"; exit 0 ;; esac\nexec "%s" "$@"\n' "$REAL_CURL" >"$W/bin3/curl"; chmod +x "$W/bin3/curl"
  sc; start
  EXTRA_ENV=(PATH="$W/bin3:$W/bin:$PATH0"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 6; expect_in err "the forge sent no HTTP status for the merge request"; expect_in err "may still complete"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7
  fin

  case_ "a command that fails under set -e is exit 1 before the merge request and exit 6 after it, never its own code"
  sc; start
  EXTRA_ENV=('JQ_FAIL_ON=.state // ""'); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 1; expect_in err "stopped by a command that failed (exit 5)"; expect_count '^POST .*/merge ' 0; stop
  sc; start
  EXTRA_ENV=('JQ_FAIL_ON=(.base.ref | type)'); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 6; expect_in err "stopped by a command that failed (exit 5)"; expect_count '^POST .*/merge ' 1; expect_not_in out "merged"
  fin

  case_ "the message file is read with an error check: a failed read is a refusal, never a shorter message"
  mkdir -p "$W/bin7"
  printf '#!/usr/bin/env bash\ncase "$*" in *m-cat*) printf "partial"; exit 1 ;; esac\nexec "%s" "$@"\n' "$(type -P cat)" >"$W/bin7/cat"; chmod +x "$W/bin7/cat"
  printf 'Merge the change\n' >"$W/m-cat"
  sc; start
  EXTRA_ENV=(PATH="$W/bin7:$W/bin:$PATH0"); run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m-cat" --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 3; expect_in err "the message file cannot be read"; expect_no_merge
  fin

  case_ "after a merge request was sent, any answer but 2xx, 405 and 409 leads to a re-read, says merged (<sha>) or not merged at this read, and exits 6"
  sc '.merge_replies=[[403,"branch protected"]] | .merge_applies=true'; start
  M --context "$CTX"; expect_rc 6; expect_in err "HTTP 403: branch protected"; expect_in err "the PR is merged ($MC)"; expect_not_in err "not merged"; expect_not_in out "merged"
  expect_count '^POST .*/merge ' 1; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 2; stop
  for code in 403 404 422; do
    sc ".merge_replies=[[$code,\"nope\"]]"; start
    M --context "$CTX"; expect_rc 6; expect_in err "HTTP $code: nope"; expect_in err "the PR is not merged at this read"; expect_not_in err "may still complete"
    expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 2; stop
  done
  for code in 500 502 504; do
    sc ".merge_replies=[[$code,\"gateway\"]]"; start
    M --context "$CTX"; expect_rc 6; expect_in err "HTTP $code: gateway"; expect_in err "the PR is not merged at the last read (6 reads), but the merge may still complete"; expect_not_in err "at this read"
    expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; stop
  done
  sc '.merge_replies=[[502,"gateway"]] | .lands_after=2'; start
  M --context "$CTX"; expect_rc 6; expect_in err "HTTP 502: gateway"; expect_in err "the PR is merged ($MC)"; expect_not_in err "not merged"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 3
  stop
  sc '.merge_replies=[[500,"boom"]] | .merge_applies=true'; start
  M --context "$CTX"; expect_rc 6; expect_in err "the PR is merged ($MC)"; expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 2
  stop
  sc '.merge_replies=[[403,"nope"]] | .fail=[{match:"GET /repos/o/r/pulls/7$",code:500,message:"x",skip:1}]'; start
  M --context "$CTX"; expect_rc 6; expect_in err "HTTP 403: nope"; expect_in err "the outcome is unknown"; expect_not_in err "not merged"
  fin

  case_ "a head that moved after the checks: the forge's 409 is a refusal (exit 3)"
  sc ".prs[\"7\"].head_seq=[\"$SHA\",\"$SHA2\"]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "HTTP 409: head out of date"; expect_count '^POST .*/merge ' 1; expect_not_in out "merged"
  fin

  case_ "head branch: a plain one is deleted with the merge, with no line about it"
  sc; start
  M --context "$CTX"; expect_rc 0; expect_not_in err "kept"
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = true ] && ok || bad "delete flag: $b"
  expect_count '^GET /api/v1/repos/o/r/branches/feat ' 1; expect_count '^GET /api/v1/repos/o/r ' 1
  stop
  sc '.prs["7"].head_ref="feat/x" | .branches={"feat/x":{protected:false}}'; start
  M --context "$CTX"; expect_rc 0; expect_count '^GET /api/v1/repos/o/r/branches/feat/x ' 1
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = true ] && ok || bad "delete flag: $b"
  fin

  case_ "head branch: protected, the default branch, another repository, or unreadable is kept; the merge goes ahead and one line says why"
  local k
  while IFS='|' read -r k why; do
    sc "$k"; start
    M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"; expect_in err "the head branch 'feat' is kept: $why"
    [ "$(grep -c 'is kept' "$W/err")" = 1 ] && ok || bad "not exactly one kept line: $(cat "$W/err")"
    b=$(posted_body '^POST .*/merge ')
    [ "$(jq -r .delete_branch_after_merge <<<"$b")" = false ] && ok || bad "delete flag: $b"
    stop
  done <<'KEEP'
.branches.feat.protected=true|the branch is protected
.repo.default_branch="feat"|it is the repository's default branch
.prs["7"].head_repo="fork/r"|its head is not in o/r
.prs["7"].head_repo=null|its head is not in o/r
del(.branches.feat)|the branch cannot be read
.fail=[{match:"GET /repos/o/r/branches/",code:500,message:"x"}]|the branch cannot be read
.branches.feat={}|the branch's protection cannot be told
.branches.feat.protected="false"|the branch's protection cannot be told
.branches.feat.protected=null|the branch's protection cannot be told
del(.repo)|the repository's default branch cannot be read
.fail=[{match:"GET /repos/o/r$",code:500,message:"x"}]|the repository's default branch cannot be read
.repo={}|the repository's default branch cannot be told
.repo.default_branch=5|the repository's default branch cannot be told
KEEP
  fin

  case_ "head branch: the head repository's name is compared without case; --keep-branch asks nothing and says nothing"
  sc '.prs["7"].head_repo="O/R"'; start
  M --context "$CTX"; expect_rc 0; expect_not_in err "kept"
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = true ] && ok || bad "delete flag: $b"
  stop
  sc '.branches.feat.protected=true'; start
  M --context "$CTX" --keep-branch; expect_rc 0; expect_not_in err "kept"
  expect_count '/branches/' 0; expect_count '^GET /api/v1/repos/o/r ' 0
  b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .delete_branch_after_merge <<<"$b")" = false ] && ok || bad "delete flag: $b"
  fin

  case_ "merge references: OWNER/REPO!N and merge request links in the message are refused; the same words without a number pass"
  sc; start
  for why in "euhedral/RustEE!53" "see o/r!1." "http://localhost:8929/euhedral/RustEE/-/merge_requests/53" "x/merge_requests/9" "/merge_request/9" "see /MERGE_REQUESTS/4"; do
    printf 'ok title\n\n%s\n' "$why" >"$W/m"
    run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 3; expect_in err "the message has"; expect_no_merge
  done
  stop
  for why in "a merge_requests list" "o/r! and !x" "the merge_requests/ path"; do
    sc; start
    printf 'ok title\n\n%s\n' "$why" >"$W/m"
    run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m" --context "$CTX"; expect_rc 0; stop
  done
  fin

  case_ "the merge title is built from the branch names and checked like the message: a head named fix-#12 is refused"
  for why in 'fix-#12' 'o/r#3' 'o/r!5' 'claude.ai/code/session_1'; do
    sc ".prs[\"7\"].head_ref=\"$why\" | .branches={\"$why\":{protected:false}}"; start
    M --context "$CTX"; expect_rc 3; expect_in err "the merge title"; expect_no_merge; stop
  done
  sc '.prs["7"].head_ref="fix-12" | .branches={"fix-12":{protected:false}}'; start
  M --context "$CTX"; expect_rc 0; fin

  case_ "--base is required; a PR whose base differs is refused, also after a retry"
  sc; start
  run pr-merge o/r 7 --sha "$SHA" --message-file "$W/msg" --context "$CTX"; expect_rc 2; expect_in err "--base is required"
  run pr-merge o/r 7 --sha "$SHA" --base "" --message-file "$W/msg" --context "$CTX"; expect_rc 2
  expect_no_request; stop
  sc; start
  run pr-merge o/r 7 --sha "$SHA" --base develop --message-file "$W/msg" --context "$CTX"; expect_rc 3; expect_in err "base branch is 'main', not the expected 'develop'"; expect_no_merge; stop
  sc '.prs["7"].base_ref="Main"'; start
  M --context "$CTX"; expect_rc 3; expect_in err "base branch is 'Main'"; expect_no_merge; stop
  sc '.merge_replies=[[405,"Please try again later"]] | .after_merge={"1":{prs:{"7":{base_ref:"release"}}}}'; start
  M --context "$CTX"; expect_rc 3; expect_in err "base branch is 'release'"; expect_in err "nothing was merged by this call"; expect_count '^POST .*/merge ' 1
  fin

  case_ "the message file is read once: what is checked is what is sent"
  mkdir -p "$W/bin4"
  printf 'Merge the change\n\nIt does a thing.\n' >"$W/m2"
  # the shim rewrites the message file when the statuses are read, which is after the check and before the payload
  printf '#!/usr/bin/env bash\ncase "$*" in *"/statuses"*) printf "fixes #99\\n" >"%s" ;; esac\nexec "%s" "$@"\n' "$W/m2" "$REAL_CURL" >"$W/bin4/curl"; chmod +x "$W/bin4/curl"
  sc; start
  EXTRA_ENV=(PATH="$W/bin4:$W/bin:$PATH0"); run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/m2" --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; b=$(posted_body '^POST .*/merge ')
  [ "$(jq -r .merge_message_field <<<"$b")" = "$(printf 'Merge the change\n\nIt does a thing.')" ] && ok || bad "message sent: $b"
  fin

  case_ "before every retry the delete decision and the payload are rebuilt (the branch's protection is read again)"
  sc '.merge_replies=[[405,"Please try again later"],[200,""]] | .after_merge={"1":{branches:{feat:{protected:true}}}}'; start
  M --context "$CTX"; expect_rc 0; expect_in err "the head branch 'feat' is kept: the branch is protected"
  expect_count '^GET /api/v1/repos/o/r/branches/feat ' 2; expect_count '^POST .*/merge ' 2
  [ "$(grep -E '^POST .*/merge ' "$W/log" | sed -e 's/^.*body=//' -e 's/ auth=.*$//' | head -n 1 | jq -r .delete_branch_after_merge)" = true ] && ok || bad "first payload"
  [ "$(grep -E '^POST .*/merge ' "$W/log" | sed -e 's/^.*body=//' -e 's/ auth=.*$//' | tail -n 1 | jq -r .delete_branch_after_merge)" = false ] && ok || bad "second payload still deletes the branch"
  stop
  sc '.merge_replies=[[405,"Please try again later"],[200,""]] | .after_merge={"1":{prs:{"7":{head_ref:"fix-#12"}},branches:{"fix-#12":{protected:false}}}}'; start
  M --context "$CTX"; expect_rc 3; expect_in err "the merge title"; expect_count '^POST .*/merge ' 1
  fin

  case_ "statuses: sort=leastindex is asked for, the pages are read to the end, a row repeated at a page boundary counts once"
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"failure\"},{id:2,context:\"$CTX\",status:\"success\"}],[{id:2,context:\"$CTX\",status:\"success\"}]]}]"; start
  M --context "$CTX"; expect_rc 0
  expect_count '^GET /api/v1/repos/o/r/commits/'"$SHA"'/statuses\?sort=leastindex&page=1&limit=50 ' 1
  expect_count '/statuses\?sort=leastindex&page=3&' 1; expect_count '/statuses\?(page|limit)' 0
  fin

  case_ "statuses: the newest row is the highest id, not the last one, whatever the pages' order and ties"
  sc ".status_reads=[{pages:[[{id:9,context:\"$CTX\",status:\"success\"}],[{id:3,context:\"$CTX\",status:\"failure\"}]]}]"; start
  M --context "$CTX"; expect_rc 0; stop
  sc ".status_reads=[{pages:[[{id:3,context:\"$CTX\",status:\"success\"}],[{id:9,context:\"$CTX\",status:\"failure\"}]]}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "failure"; expect_no_merge
  fin

  case_ "statuses: a skipped row (count short of X-Total-Count) is read again; a count that never adds up, or no header, is refused after 3 reads"
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"failure\"},{id:3,context:\"x\",status:\"success\"}]],total:3},{pages:[[{id:1,context:\"$CTX\",status:\"failure\"},{id:2,context:\"$CTX\",status:\"success\"},{id:3,context:\"x\",status:\"success\"}]],total:3}]"; start
  M --context "$CTX"; expect_rc 0; expect_count '/statuses\?sort=leastindex&page=1&' 2; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]],total:2}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "do not add up: 1 distinct rows read, the X-Total-Count of the last page says 2"; expect_no_merge; expect_count '/statuses\?sort=leastindex&page=1&' 3; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]],total:null}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "a page of the list has no numeric X-Total-Count header"; expect_no_merge; expect_count '/statuses\?sort=leastindex&page=1&' 3; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]],total:null},{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]]}]"; start
  M --context "$CTX"; expect_rc 0; expect_count '/statuses\?sort=leastindex&page=1&' 2; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]],total:\"many\"}]"; start
  M --context "$CTX"; expect_rc 3; expect_no_merge; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"},{id:1,context:\"$CTX\",status:\"success\"}]],total:2}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "1 distinct rows read"
  fin

  case_ "statuses: the count is that of the last (empty) page; a row written during the read is no reason to read again"
  local F="{id:1,context:\"$CTX\",status:\"failure\"}" O="{id:2,context:\"x\",status:\"success\"}" G="{id:3,context:\"$CTX\",status:\"success\"}"
  # page 1 says 2 rows; row 3 is written before page 2 is read, which then says 3, and so does the empty page 3
  sc ".cap=2 | .status_reads=[{pages:[[$F,$O],[$G]],totals:[2,3,3]}]"; start
  M --context "$CTX"; expect_rc 0; expect_count '/statuses\?sort=leastindex&page=1&' 1; expect_sleeps ""; stop
  # more distinct rows than every header says: refused after 3 reads, 2 s apart
  sc ".status_reads=[{pages:[[$F,$O,$G]],total:2}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "3 distinct rows read, the X-Total-Count of the last page says 2"; expect_no_merge
  expect_count '/statuses\?sort=leastindex&page=1&' 3; expect_sleeps "2 2"; stop
  # the empty last page has no header: the read does not count, though page 1's header matches
  sc ".status_reads=[{pages:[[$F,$O,$G]],totals:[3,null]}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "no numeric X-Total-Count header"; expect_no_merge; stop
  # page 1 has no header, the last page has one that matches: the read does not count either
  sc ".status_reads=[{pages:[[$F,$O,$G]],totals:[null,3]}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "no numeric X-Total-Count header"; expect_no_merge; stop
  # a read that does not count, then one that does: one pause of 2 s between them
  sc ".status_reads=[{pages:[[$F,$O,$G]],totals:[3,4]},{pages:[[$F,$O,$G]],totals:[3,3]}]"; start
  M --context "$CTX"; expect_rc 0; expect_count '/statuses\?sort=leastindex&page=1&' 2; expect_sleeps "2"
  fin

  case_ "statuses: the context name is compared exactly, case included"
  sc '.statuses=[{id:1,context:"ci",status:"failure"},{id:2,context:"CI",status:"success"}]'; start
  M --context ci; expect_rc 3; expect_in err "'ci' is failure"; expect_no_merge; stop
  sc '.statuses=[{id:1,context:"CI",status:"failure"},{id:2,context:"ci",status:"success"}]'; start
  M --context ci; expect_rc 0; stop
  sc '.statuses=[{id:2,context:"Ci",status:"success"}]'; start
  M --context ci; expect_rc 3; expect_in err "'ci' is missing"; expect_no_merge
  fin

  case_ "the pauses are the scripts' own: FORGE_TEST_* variables in the environment change nothing"
  local HOOKS=(FORGE_TEST_MERGE_RETRIES=0 FORGE_TEST_MERGE_DELAY=0 FORGE_TEST_REREAD_DELAY=0 FORGE_TEST_WAIT_PAUSE=0 FORGE_TEST_STATUS_PAUSE=0)
  sc '.merge_replies=[[405,"Please try again later"],[405,"Please try again later"],[200,""]]'; start
  EXTRA_ENV=("${HOOKS[@]}"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_count '^POST .*/merge ' 3; expect_sleeps "3 3"; stop
  sc '.merge_replies=[[502,"gateway"]]'; start
  EXTRA_ENV=("${HOOKS[@]}"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_count '^GET /api/v1/repos/o/r/pulls/7 ' 7; expect_sleeps "5 5 5 5 5"; stop
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]],total:2},{pages:[[{id:1,context:\"$CTX\",status:\"success\"}]]}]"; start
  EXTRA_ENV=("${HOOKS[@]}"); M --context "$CTX"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_sleeps "2"; stop
  sc '.statuses_seq=[[],[{id:1,context:$ctx,status:"success"}]]'; start
  EXTRA_ENV=("${HOOKS[@]}"); run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --interval 7 --timeout 150; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 0; expect_sleeps "7"
  fin

  case_ "statuses: rows with the same time and different ids: the highest id is the newest, in either order"
  local T='created_at:"2026-01-01T00:00:00Z",updated_at:"2026-01-01T00:00:00Z"'
  sc ".statuses=[{id:7,context:\$ctx,status:\"failure\",$T},{id:3,context:\$ctx,status:\"success\",$T}]"; start
  M --context "$CTX"; expect_rc 3; expect_in err "failure"; expect_no_merge; stop
  sc ".statuses=[{id:3,context:\$ctx,status:\"success\",$T},{id:7,context:\$ctx,status:\"failure\",$T}]"; start
  M --context "$CTX"; expect_rc 3; expect_no_merge; stop
  sc ".statuses=[{id:8,context:\$ctx,status:\"success\",$T},{id:2,context:\$ctx,status:\"failure\",$T}]"; start
  M --context "$CTX"; expect_rc 0; stop
  sc ".statuses=[{id:2,context:\$ctx,status:\"failure\",$T},{id:8,context:\$ctx,status:\"success\",$T}]"; start
  M --context "$CTX"; expect_rc 0
  fin

  case_ "statuses: a server that ignores the page parameter is an error, not 500 requests"
  sc ".status_reads=[{pages:[[{id:1,context:\"$CTX\",status:\"success\"}],[{id:1,context:\"$CTX\",status:\"success\"}],[{id:1,context:\"$CTX\",status:\"success\"}]],total:1}]"; start
  M --context "$CTX"; expect_rc 1; expect_in err "ignores paging"; expect_count '/statuses\?' 2;
  fin

  case_ "the kept-branch line is said once, not again on every retry"
  sc '.merge_replies=[[405,"Please try again later"],[405,"Please try again later"],[200,""]] | .branches.feat.protected=true'; start
  M --context "$CTX"; expect_rc 0; [ "$(grep -c 'is kept' "$W/err")" = 1 ] && ok || bad "kept lines: $(cat "$W/err")"
  expect_count '^GET /api/v1/repos/o/r/branches/feat ' 3
  fin

  case_ "refusal 2: a state other than open or closed is not open"
  for st in weird merged OPEN ""; do
    sc ".prs[\"7\"].state=\"$st\""; start
    M --context "$CTX"; expect_rc 3; expect_in err "not open"; expect_no_merge; stop
  done
  sc; start
  M --context "$CTX"; expect_rc 0; fin

  case_ "refusal 8: a context whose name starts with the named one does not stand in for it"
  sc '.statuses=[{id:1,context:$ctx,status:"failure"},{id:2,context:($ctx + "-extra"),status:"success"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "failure"; expect_no_merge; stop
  sc '.statuses=[{id:1,context:$ctx,status:"success"},{id:2,context:($ctx + "-extra"),status:"failure"}]'; start
  M --context "$CTX"; expect_rc 0; stop
  sc '.statuses=[{id:1,context:"ci",status:"failure"},{id:2,context:"ci-extra",status:"success"}]'; start
  M --context ci; expect_rc 3; expect_no_merge; stop
  sc '.statuses=[{id:5,context:"ci",status:"success"},{id:6,context:"ci-extra",status:"failure"}]'; start
  M --context ci; expect_rc 0
  fin

  case_ "a curl function exported by the caller (and a jq function) is never run: the token is not handed to it"
  sc; start
  rm -f "$W/leak"
  EXTRA_ENV=('BASH_FUNC_curl%%=() { for a in "$@"; do case $a in @*) cat "${a#@}" >>"'"$W"'/leak" ;; esac; done; echo "$@" >>"'"$W"'/leak"; return 7; }' 'BASH_FUNC_jq%%=() { echo "$@" >>"'"$W"'/leak"; return 7; }' 'BASH_FUNC_sed%%=() { echo sed >>"'"$W"'/leak"; return 7; }')
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"
  EXTRA_ENV=(X_UNUSED=1)
  [ ! -s "$W/leak" ] && ok || bad "an exported function ran: $(head -c 300 "$W/leak")"
  expect_not_in out "$FTOK"; fin
}

# ---------------------------------------------------------------- land
# pr-land, and --allow-skipped of pr-wait and pr-merge. The scenario: PR 7 (base main) whose branch is updated to
# SHA2 (the first update) or SHA3 (the second); the statuses of an earlier run sit on SHA2 (id 1, failure) and the
# land run's own arrive when the label is added (after_label); the base branch answers B1 on every read unless a
# case moves it.
SHA3=$(printf 'd%.0s' {1..40}); B1=$(printf '1%.0s' {1..40}); B2=$(printf '2%.0s' {1..40}); B3=$(printf '3%.0s' {1..40}); B4=$(printf '4%.0s' {1..40})
CTX2='ci / other (pull_request)'
LBASE='{user:"agents",
 prs:{"7":{title:"Add thing (#12)",state:"open",head_sha:$sha,head_ref:"feat",base_ref:"main",labels:[]}},
 issue_labels:{"7":[]},
 repo:{default_branch:"main"},
 branches:{feat:{protected:false}, main:{protected:true, commit_seq:[$b1]}},
 labels:[{id:1,name:"bug"},{id:5,name:"land"}],
 update_head:[$s2,$s3],
 statuses_by_sha:{($sha):[{id:1,context:$ctx,status:"failure"}], ($s2):[{id:1,context:$ctx,status:"failure"}], ($s3):[]},
 after_label:{"1":{statuses_by_sha:{($s2):[{id:1,context:$ctx,status:"failure"},{id:2,context:$ctx,status:"success"}]}},
              "2":{statuses_by_sha:{($s3):[{id:3,context:$ctx,status:"success"}]}}}}'
# lsc FILTER: the land scenario with a jq filter applied
# every status gets the target url of the run the label add k started (run 1676+k, finished, on each head) unless the case gave one
LNORM='(.statuses_by_sha |= with_entries(.value |= map(.target_url //= "http://ci.example/o/r/actions/runs/1677/jobs/\(.id)")))
  | (.after_label |= with_entries((.key | tonumber + 1676) as $r | .value |= ((if has("statuses_by_sha") then .statuses_by_sha |= with_entries(.value |= map(.target_url //= "http://ci.example/o/r/actions/runs/\($r)/jobs/\(.id)")) else . end)
     | .runs //= [{id:$r,head_sha:$sha,status:"completed"},{id:$r,head_sha:$s2,status:"completed"},{id:$r,head_sha:$s3,status:"completed"}])))
  | (.after_status_reads //= {} | .after_status_reads |= with_entries(.value |= (if has("statuses_by_sha") then .statuses_by_sha |= with_entries(.value |= map(.target_url //= "http://ci.example/o/r/actions/runs/1677/jobs/\(.id)")) else . end)))
  | .runs //= []'
lsc() { jq -n --arg sha "$SHA" --arg ctx "$CTX" --arg ctx2 "$CTX2" --arg s2 "$SHA2" --arg s3 "$SHA3" --arg b1 "$B1" --arg b2 "$B2" --arg b3 "$B3" --arg b4 "$B4" "$LBASE | ${1:-.} | $LNORM" >"$W/scn.json"; }
L() { run pr-land o/r 7 --base main --message-file "$W/msg" --interval 1 --require-success "$CTX" "$@"; }
LC() { L --context "$CTX" "$@"; }
# line_of PATTERN: the number of the first request line that matches; expect_order A B: A is requested before B
line_of() { grep -nE -- "$1" "$W/log" 2>/dev/null | head -n 1 | cut -d: -f1; }
expect_order() { local a b; a=$(line_of "$1"); b=$(line_of "$2"); [ -n "$a" ] && [ -n "$b" ] && [ "$a" -lt "$b" ] && ok || bad "'$1' (line '${a:-none}') is not before '$2' (line '${b:-none}')"; }
UPD='^POST /api/v1/repos/o/r/pulls/7/update'
LADD='^POST /api/v1/repos/o/r/issues/7/labels '
LDEL='^DELETE /api/v1/repos/o/r/issues/7/labels/5 '
PATCH7='^PATCH /api/v1/repos/o/r/pulls/7 '
MERGE7='^POST /api/v1/repos/o/r/pulls/7/merge '
g_land() {
  local pid

  case_ "pr-land: green run: update, label, wait on the new head, merge with that head's sha; the stale status of an earlier run does not count"
  lsc; start
  LC; expect_rc 0; expect_in out "merged $MC"
  expect_count "$UPD" 1; expect_count "$LADD" 1; expect_count "$LDEL" 0; expect_count "$PATCH7" 0; expect_count "$MERGE7" 1
  expect_order "$UPD" "$LADD"; expect_order "$LADD" "$MERGE7"
  [ "$(posted_body "$MERGE7" | jq -r .head_commit_id)" = "$SHA2" ] && ok || bad "the merge did not name the tested head"
  [ "$(posted_body "$LADD" | jq -c .labels)" = "[5]" ] && ok || bad "the label body: $(posted_body "$LADD")"
  fin

  case_ "pr-land: the label already there is removed, then added (a new event)"
  lsc '.issue_labels["7"]=[{id:5,name:"land"}] | .prs["7"].labels=[{id:5,name:"land"}]'; start
  LC; expect_rc 0
  expect_count "$LDEL" 1; expect_count "$LADD" 1; expect_order "$UPD" "$LDEL"; expect_order "$LDEL" "$LADD"; expect_order "$LADD" "$MERGE7"
  fin

  case_ "pr-land: a conflict aborts with one line; no label, no title change, no merge"
  lsc '.update_replies=[[409,"merge conflict"]]'; start
  LC; expect_rc 1; expect_in err "aborted: merging 'main' into the PR branch conflicts"
  [ "$(wc -l <"$W/err")" = 1 ] && ok || bad "more than one line: $(cat "$W/err")"
  expect_count "$LADD" 0; expect_count "$LDEL" 0; expect_count "$PATCH7" 0; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a branch with nothing behind (Gitea answers its update with HTTP 500 up to date) is not updated and lands"
  lsc '.up_to_date=true | .update_head=[] | .after_label["1"].statuses_by_sha={($sha):[{id:1,context:$ctx,status:"failure"},{id:2,context:$ctx,status:"success"}]}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$UPD" 0; expect_count "$LADD" 1; expect_count "$MERGE7" 1
  [ "$(posted_body "$MERGE7" | jq -r .head_commit_id)" = "$SHA" ] && ok || bad "the merge did not name the head"
  fin

  case_ "pr-land: an update answering up to date after all (a race with the compare) is not an error"
  lsc '.update_replies=[[500,"HeadBranch feat is up to date"]] | .update_head=[] | .after_label["1"].statuses_by_sha={($sha):[{id:1,context:$ctx,status:"failure"},{id:2,context:$ctx,status:"success"}]}'; start
  LC; expect_rc 0; expect_count "$UPD" 1; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: another update error aborts"
  lsc '.update_replies=[[500,"boom"]]'; start
  LC; expect_rc 1; expect_in err "the update of the PR branch failed"; expect_count "$LADD" 0; expect_count "$MERGE7" 0; fin

  case_ "pr-land: a red run aborts: label removed, PR open and still a draft, no merge, the context and its URL named"
  lsc '.prs["7"].title="WIP: Add thing (#12)"
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1677/jobs/1"}]'; start
  LC; expect_rc 1; expect_in err "aborted: CI is not green"; expect_in err "$CTX: failure http://ci.example/o/r/actions/runs/1677/jobs/1"
  expect_count "$LDEL" 1; expect_order "$LADD" "$LDEL"; expect_count "$PATCH7" 0; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a canceled run (failure and still-pending jobs) aborts, every bad context named, no merge"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1677/jobs/1"},{id:3,context:$ctx2,status:"pending",target_url:"http://ci.example/o/r/actions/runs/1677/jobs/2"}]'; start
  LC --context "$CTX2"; expect_rc 1; expect_in err "aborted: CI is not green"; expect_in err "$CTX: failure http://ci.example/o/r/actions/runs/1677/jobs/1"
  expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a red land names the failing check from the job logs when every job reads cancelled; a log that cannot be read is one line; the merge decision is unchanged"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1677/jobs/1"}]
    | .jobs={"1677":[{id:11,name:"chart",conclusion:"cancelled"},{id:12,name:"guards",conclusion:"cancelled"},{id:13,name:"lint",conclusion:"cancelled"},{id:14,name:"fine",conclusion:"success"}]}
    | .logs={"11":"step\n::error::forge-ci: the check scripts/test-chart.sh failed (1); the rest of the run is cancelled\n","12":"no error here\n"}'; start
  LC; expect_rc 1; expect_in err "aborted: CI is not green"; expect_in err "job 'chart':"
  expect_in err "::error::forge-ci: the check scripts/test-chart.sh failed (1)"; expect_in err "2 other jobs cancelled or not started: guards, lint"
  expect_not_in err "job 'guards'"; expect_not_in err "job 'lint'"; expect_not_in err "job 'fine'"
  expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a red land names the failing step of the job whose log has the act runner's ##[error] line first, with its message; the cancelled jobs and a job with no log are one summary line"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1677/jobs/21"}]
    | .jobs={"1677":[{id:21,name:"build-contracts-test",conclusion:"failure"},{id:22,name:"lint",conclusion:"cancelled"},{id:23,name:"chart",conclusion:"cancelled"},{id:24,name:"never",conclusion:"cancelled"}]}
    | .logs={"21":"2026-12-15T23:20:31.0748357Z ::group::Run build/scripts/check-repo.sh --names --skip-c7 .\n2026-12-15T23:20:31.9001234Z check-repo: reading build/CONTRACTS.md\n2026-12-15T23:20:32.6278495Z check-repo: .: C12 build/CONTRACTS.md:141: names ci, which this repo does not depend on\n2026-12-15T23:20:32.6508588Z ##[error]Process completed with exit code 1.\n",
             "22":"2026-12-15T23:20:32.7000000Z Job cancelled\n","23":"2026-12-15T23:20:32.7100000Z Job cancelled\n"}'; start
  LC; expect_rc 1; expect_in err "aborted: CI is not green"; expect_in err "job 'build-contracts-test':"
  expect_in err "step: Run build/scripts/check-repo.sh --names --skip-c7 ."
  [ "$(grep -cF -- 'Run build/scripts/check-repo.sh' "$W/err")" = 1 ] && ok || bad "the step is not printed exactly once: $(grep -F -- 'Run build/scripts/check-repo.sh' "$W/err" | head -c 300)"
  expect_in err "check-repo: .: C12 build/CONTRACTS.md:141: names ci, which this repo does not depend on"
  expect_in err "3 other jobs cancelled or not started: lint, chart, never"
  expect_not_in err "job 'lint'"; expect_not_in err "job 'chart'"; expect_not_in err "job 'never'"; expect_not_in err "2026-12-15T23:20"
  expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a green land asks for no job log"
  lsc '.jobs={"1677":[{id:11,name:"chart",conclusion:"success"}]}'; start
  LC; expect_rc 0; expect_count '/actions/runs/1677/jobs' 0; expect_count '/actions/jobs/' 0
  fin

  case_ "pr-land: a run that never posts a status (canceled before its jobs started) ends at the timeout: label removed, no merge"
  lsc '.after_label={"1":{}}'; start
  LC --timeout 0; expect_rc 1; expect_in err "did not finish"; expect_in err "$CTX: no status yet"
  expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: no run starts for the label add: aborts at the poll bound naming it; label removed, no merge"
  lsc '.after_label={}'; start
  LC --ref-timeout 3; expect_rc 1; expect_in err "no run started by the label add appeared on"; expect_in err "after 3 polls"
  expect_count "$LDEL" 1; expect_count "$MERGE7" 0;
  expect_sleeps "1 1 1"
  fin

  case_ "pr-land: the statuses of an earlier run on the same head are not this run's: an old success without a new status does not merge"
  lsc '.update_head=[$sha] | .statuses_by_sha[$sha]=[{id:1,context:$ctx,status:"success"}] | .after_label={"1":{}}'; start
  LC --timeout 0; expect_rc 1; expect_in err "did not finish"; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: nothing merges unless every context is green on the tested head: one context green only on the old head"
  lsc '.statuses_by_sha[$sha]=[{id:1,context:$ctx2,status:"success"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"}]'; start
  LC --context "$CTX2" --timeout 0; expect_rc 1; expect_in err "$CTX2: no status yet"; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: the PR head moving while CI ran aborts; no merge"
  lsc '.after_label["1"].prs={"7":{head_sha:$s3}} | .statuses_by_sha[$s3]=[]'; start
  LC; expect_rc 1; expect_in err "head moved"; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: skipped counts as green (a job its if: turned off); a PR that was a draft is made ready and merged"
  lsc '.prs["7"].title="WIP: Add thing (#12)"
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx2,status:"skipped"}]'; start
  LC --context "$CTX2"; expect_rc 0; expect_in out "merged $MC"
  expect_count "$PATCH7" 1; [ "$(posted_body "$PATCH7" | jq -r .title)" = "Add thing (#12)" ] && ok || bad "the draft mark was not dropped: $(posted_body "$PATCH7")"
  expect_order "$PATCH7" "$MERGE7"; expect_order "$LADD" "$PATCH7"
  fin

  case_ "pr-land: every context skipped (a run that was not a land run) aborts: no merge, label removed"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"skipped"},{id:3,context:$ctx2,status:"skipped"}]'; start
  LC --context "$CTX2"; expect_rc 1; expect_in err "the required context '$CTX' is not success"; expect_in err "$CTX: skipped"
  expect_count "$MERGE7" 0; expect_count "$LDEL" 1; expect_count "$PATCH7" 0
  fin

  case_ "pr-land: the sentinel skipped with the rest green aborts"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"skipped"},{id:3,context:$ctx2,status:"success"}]'; start
  LC --context "$CTX2"; expect_rc 1; expect_in err "the required context '$CTX' is not success"; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: the sentinel success with the rest skipped merges"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx2,status:"skipped"}]'; start
  LC --context "$CTX2"; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: a sentinel success older than the run (before the baseline) does not count"
  lsc '.update_head=[$sha] | .statuses_by_sha[$sha]=[{id:1,context:$ctx,status:"success"}] | .after_label["1"].statuses_by_sha[$sha]=[{id:1,context:$ctx,status:"success"},{id:2,context:$ctx2,status:"success"}]'; start
  LC --context "$CTX2" --timeout 0; expect_rc 1; expect_in err "did not finish"; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: the pull ref lags behind the head: the label is added only after the ref equals the head"
  lsc '.pull_ref_seq=[$sha,$sha,$s2]'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count '^GET /api/v1/repos/o/r/git/refs/pull/7/head ' 3
  [ "$(head -n "$(line_of "$LADD")" "$W/log" | grep -c 'git/refs/pull/7/head')" = 3 ] && ok || bad "the label was added before the ref caught up"
  expect_sleeps "1 1"
  fin

  case_ "pr-land: the pull ref never catches up: aborts naming the ref, no label, no merge"
  lsc '.pull_ref_seq=[$sha]'; start
  LC --ref-timeout 0; expect_rc 1; expect_in err "refs/pull/7/head never became"; expect_count "$LADD" 0; expect_count "$LDEL" 0; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: a status of another run is ignored, not read as red, and never makes a land green: the context waits for this run's own"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx2,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1678/jobs/3"}]'; start
  LC --context "$CTX2" --timeout 0; expect_rc 1; expect_in err "did not finish"; expect_in err "$CTX2: no status yet"; expect_not_in err "failure"
  expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx2,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1678/jobs/3"},{id:4,context:$ctx2,status:"success"}]'; start
  LC --context "$CTX2"; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: statuses that carry no run are ignored: nothing merges on them"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success",target_url:""}]'; start
  LC --timeout 0; expect_rc 1; expect_in err "did not finish"; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: the label removal's run posts a failing land-guard after the baseline and before this run's success: ignored, the land merges"
  lsc '.issue_labels["7"]=[{id:5,name:"land"}] | .prs["7"].labels=[{id:5,name:"land"}]
    | .runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"failure"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1670/jobs/1"}]
    | .after_status_reads={"2":{statuses_by_sha:{($s2):[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1670/jobs/1"},{id:3,context:$ctx,status:"success"}]}}}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1; expect_count "$LDEL" 1
  expect_count '^POST .*/actions/runs/[0-9]+/cancel' 0
  fin

  FR='http://ci.example/o/r/actions/runs/1670/jobs/1'
  FL='http://ci.example/o/r/actions/runs/1690/jobs/1'
  LIVE='.after_label["1"].runs=[{id:1677,head_sha:$s2,status:"completed"},{id:1690,head_sha:$s2,status:"in_progress"}]'
  case_ "pr-land: another run's success newer than this run's success: the forge's merge accepts it, so the land merges"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"success",target_url:"'$FR'"}]'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1; expect_count "$LDEL" 0
  fin

  case_ "pr-land: another run's newer pending status is waited for; when it ends success the land merges"
  lsc "$LIVE"'
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FL'"}]
    | .after_status_reads={"3":{statuses_by_sha:{($s2):[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FL'"},{id:4,context:$ctx,status:"success",target_url:"'$FL'"}]}}}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: another run's newer pending status that never ends aborts at the timeout naming it: label off, no merge"
  lsc "$LIVE"'
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FL'"}]'; start
  LC --timeout 0; expect_rc 1; expect_in err "never ended before the land's 0s deadline"; expect_in err "runs/1690"; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: a pending status of a canceled or finished run ends the land at once naming the context and the run; label off, no merge"
  for st in cancelled success; do
    lsc '.runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"'$st'"}]
      | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"}]'; start
    LC; expect_rc 1; expect_in err "'$CTX' on ${SHA2:0:12} is pending but its run 1670 is over"; expect_in err "runs/1670"
    expect_count "$MERGE7" 0; expect_count "$LDEL" 1; expect_count '^GET /api/v1/repos/o/r/actions/runs/1670 ' 2
    fin
  done

  case_ "pr-land: a run seen over whose success status was posted after the status read merges (the statuses are read again before the abort)"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"success"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"}]
    | .after_status_reads={"3":{statuses_by_sha:{($s2):[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"},{id:4,context:$ctx,status:"success",target_url:"'$FR'"}]}}}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: a run seen over whose pending status is still the newest on the re-read, with success on the next poll, merges"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"success"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"}]
    | .after_status_reads={"4":{statuses_by_sha:{($s2):[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"},{id:4,context:$ctx,status:"success",target_url:"'$FR'"}]}}}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-land: a pending status naming a run of another repository is waited for, not read as a run of this one"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"success"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"http://ci.example/x/y/actions/runs/1670/jobs/1"}]'; start
  LC --timeout 0; expect_rc 1; expect_in err "never ended before the land's 0s deadline"; expect_count '^GET /api/v1/repos/o/r/actions/runs/1670 ' 0
  fin

  case_ "pr-land: a pending status of a run the forge no longer has ends the land at once naming the run"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"pending",target_url:"'$FR'"}]'; start
  LC; expect_rc 1; expect_in err "its run 1670 is gone"; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: the land's deadline is counted from the first label add and is not restarted by a base-moved attempt"
  # a fake date (the clock file) and a pr-wait wrapper that records the --timeout it is given and moves the clock on by 50 s
  mkdir -p "$W/dl/scripts" "$W/dl/bin"
  cp "$SCRIPTS"/* "$W/dl/scripts/" 2>/dev/null || true
  printf '1000\n' >"$W/dl/clock"; printf '50\n' >"$W/dl/step"
  cat >"$W/dl/bin/date" <<SHIM
#!/bin/bash -p
cat "$W/dl/clock"
SHIM
  cat >"$W/dl/scripts/pr-wait" <<SHIM
#!/bin/bash -p
_a=("\$@")
for ((_i = 0; _i < \${#_a[@]}; _i++)); do [ "\${_a[_i]}" != --timeout ] || printf '%s\\n' "\${_a[_i + 1]}" >>"$W/dl/waits"; done
echo \$(( \$(cat "$W/dl/clock") + \$(cat "$W/dl/step") )) >"$W/dl/clock"
exec "$SCRIPTS/pr-wait" "\$@"
SHIM
  chmod +x "$W/dl/bin/date" "$W/dl/scripts/pr-wait"
  lsc ".branches.main.commit_seq=[\$b1,\$b2,\$b2]"; start
  RC=0; cenv PATH="$W/dl/bin:$W/bin:$PATH0" FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$W/dl/scripts/pr-land" o/r 7 --base main --message-file "$W/msg" --interval 1 --require-success "$CTX" --context "$CTX" --timeout 100 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 0; expect_in err "starting again (attempt 2 of 3)"; expect_count "$UPD" 2
  [ "$(paste -sd, "$W/dl/waits")" = "100,50" ] && ok || bad "pr-wait was given --timeout $(paste -sd, "$W/dl/waits"), not 100 then 50"
  fin

  case_ "pr-land: a later attempt starts nothing once the land's deadline is used up: no update, no label add, no run"
  rm -f "$W/dl/waits"; printf '1000\n' >"$W/dl/clock"; printf '100\n' >"$W/dl/step"
  lsc ".branches.main.commit_seq=[\$b1,\$b2,\$b2]"; start
  RC=0; cenv PATH="$W/dl/bin:$W/bin:$PATH0" FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$W/dl/scripts/pr-land" o/r 7 --base main --message-file "$W/msg" --interval 1 --require-success "$CTX" --context "$CTX" --timeout 100 >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 1; expect_in err "deadline (counted from the first label add) ended before attempt 2 could start"
  expect_count "$UPD" 1; expect_count "$LADD" 1; expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  [ "$(paste -sd, "$W/dl/waits")" = "100" ] && ok || bad "pr-wait ran again: --timeout $(paste -sd, "$W/dl/waits")"
  fin

  case_ "pr-land: another run's newer failure ends the land red naming the run and the context; label off, no merge"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed",conclusion:"failure"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"failure",target_url:"'$FR'"}]'; start
  LC; expect_rc 1; expect_in err "the newest status of '$CTX'"; expect_in err "is failure"; expect_in err "runs/1670"
  expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: another run's newer skipped status on a sentinel context ends the land red; label off, no merge"
  lsc '.runs=[{id:1670,head_sha:$s2,status:"completed"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx,status:"skipped",target_url:"'$FR'"}]'; start
  LC; expect_rc 1; expect_in err "required context '$CTX'"; expect_in err "is skipped"
  expect_count "$MERGE7" 0; expect_count "$LDEL" 1
  fin

  case_ "pr-land: an earlier run still live on the head that keeps posting failures is canceled and waited for; the land merges on its own run"
  lsc '.runs=[{id:1500,head_sha:$s2,status:"in_progress",cancel_reads:2}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1500/jobs/1"}]
    | .after_status_reads={"2":{statuses_by_sha:{($s2):[{id:2,context:$ctx,status:"failure",target_url:"http://ci.example/o/r/actions/runs/1500/jobs/1"},{id:3,context:$ctx,status:"success"}]}}}'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  expect_count '^POST /api/v1/repos/o/r/actions/runs/1500/cancel ' 1; expect_order '^POST .*/runs/1500/cancel' "$LADD"
  expect_sleeps "1 1 1 1"   # three polls while run 1500 wound down, one of pr-wait before the own success
  fin

  case_ "pr-land: a server that ignores the head_sha filter: runs of other shas are neither canceled nor taken for this land's run"
  lsc '.runs_ignore_head_filter=true | .runs=[{id:1600,head_sha:("f"*40),status:"completed"},{id:1800,head_sha:("f"*40),status:"in_progress",stays_live:true}]'; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_count '^POST .*/actions/runs/[0-9]+/cancel' 0
  fin

  case_ "pr-land: a run that never stops aborts at the poll bound naming it: label off, no merge"
  lsc '.runs=[{id:1500,head_sha:$s2,status:"in_progress",stays_live:true}]'; start
  LC --ref-timeout 4; expect_rc 1; expect_in err "run 1500 on ${SHA2:0:12} still in_progress after 4 polls"
  expect_count "$LADD" 0; expect_count "$MERGE7" 0; expect_count '^POST .*/runs/1500/cancel' 1
  expect_sleeps "1 1 1 1"
  fin

  case_ "pr-land: a run that cannot be canceled (HTTP 500) aborts: label off, no merge"
  lsc '.issue_labels["7"]=[{id:5,name:"land"}] | .prs["7"].labels=[{id:5,name:"land"}]
    | .runs=[{id:1500,head_sha:$s2,status:"in_progress"}] | .fail=[{match:"POST /repos/o/r/actions/runs/1500/cancel",code:500,message:"boom"}]'; start
  LC; expect_rc 1; expect_in err "cannot cancel run 1500"; expect_count "$LADD" 0; expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  fin

  case_ "pr-land: an interrupt (TERM) while waiting for CI runs the cleanup: label removed, no merge, lock free"
  lsc '.after_label={}'; start
  mkfifo "$W/sleep.gate" "$W/sleep.up"
  ( exec "${CENV[@]}" FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 30 "$SCRIPTS/pr-land" o/r 7 --base main --message-file "$W/msg" --interval 1 --require-success "$CTX" >"$W/out" 2>"$W/err" ) &
  local tpid=$!
  timeout 10 head -n 1 "$W/sleep.up" >/dev/null || bad "pr-land never reached its wait for CI"
  kill -TERM "$tpid"
  RC=0; wait "$tpid" || RC=$?
  [ "$RC" != 0 ] && ok || bad "the interrupted land exited 0"
  expect_count "$LADD" 1; expect_count "$LDEL" 1; expect_count "$MERGE7" 0
  flock -n "$W/home/.local/state/orchestrate/land-o__r.lock" true && ok || bad "the lock is still held after the interrupt"
  rm -f "$W/sleep.gate" "$W/sleep.up"; fin

  case_ "pr-land: contexts from a file (comments and blank lines skipped)"
  printf '# the contexts\n\n%s\n%s\n' "$CTX" "$CTX2" >"$W/ctxs"
  lsc '.after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"},{id:3,context:$ctx2,status:"success"}]'; start
  L --contexts-file "$W/ctxs"; expect_rc 0; expect_in out "merged $MC"
  fin

  case_ "pr-land: the base moving while CI ran starts again from the update; the second pass's head is merged"
  lsc ".branches.main.commit_seq=[\$b1,\$b2,\$b2]"; start
  LC; expect_rc 0; expect_in out "merged $MC"; expect_in err "starting again (attempt 2 of 3)"
  expect_count "$UPD" 2; expect_count "$LADD" 2; expect_count "$LDEL" 1; expect_count "$MERGE7" 1
  [ "$(posted_body "$MERGE7" | jq -r .head_commit_id)" = "$SHA3" ] && ok || bad "the merge did not name the second pass's head"
  fin

  case_ "pr-land: --attempts bounds the restarts: a base that always moves ends in an abort, label off, no merge"
  lsc '.branches.main.commit_seq=[$b1,$b2,$b3,$b4]'; start
  LC --attempts 2; expect_rc 1; expect_in err "moved during each of the 2 attempts"
  expect_count "$UPD" 2; expect_count "$MERGE7" 0; expect_count "$LADD" 2; expect_count "$LDEL" 2
  fin

  case_ "pr-land: pr-merge refusing after the draft mark was dropped puts the title and the label back"
  lsc '.prs["7"].title="WIP: Add thing (#12)" | .issue_labels["7"]=[{id:9,name:"final"}]
    | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"}]'; start
  LC; expect_rc 1; expect_in err "aborted: pr-merge refused or failed"; expect_in err "final"
  expect_count "$MERGE7" 0; expect_count "$PATCH7" 2; expect_count "$LDEL" 1
  [ "$(grep -E "$PATCH7" "$W/log" | tail -n 1 | sed -e 's/^[A-Z]* [^ ]* body=//' -e 's/ auth=.*$//' | jq -r .title)" = "WIP: Add thing (#12)" ] && ok || bad "the title was not restored"
  fin

  case_ "pr-land: a merge request with an open outcome is exit 6 and nothing is cleaned up"
  lsc '.merge_replies=[[500,"boom"]] | .after_label["1"].statuses_by_sha[$s2]=[{id:2,context:$ctx,status:"success"}]'; start
  LC; expect_rc 6; expect_in err "the outcome is open"; expect_count "$LDEL" 0
  fin

  case_ "pr-land: a PR that is merged, not open, on another base or a label that does not exist is refused (3) before anything changes"
  lsc '.prs["7"].state="closed"'; start; LC; expect_rc 3; expect_in err "not open"; expect_count "$UPD" 0; fin
  lsc '.prs["7"].merged=true'; start; LC; expect_rc 3; expect_in err "already merged"; expect_count "$UPD" 0; fin
  lsc '.prs["7"].base_ref="dev"'; start; LC; expect_rc 3; expect_in err "base branch is 'dev'"; expect_count "$UPD" 0; fin
  lsc; start; LC --label nolabel; expect_rc 3; expect_in err "'nolabel' exists 0 times"; expect_count "$UPD" 0; fin

  case_ "pr-land: usage errors send nothing"
  lsc; start
  run pr-land o/r 7 --base main --message-file "$W/msg"; expect_rc 2; expect_in err "at least one --require-success"
  run pr-land o/r 7 --message-file "$W/msg" --context x --require-success x; expect_rc 2; expect_in err "--base is required"
  run pr-land o/r 7 --base main --context x --require-success x; expect_rc 2; expect_in err "--message-file is required"
  LC --attempts 0; expect_rc 2; expect_in err "--attempts"
  LC --timeout x; expect_rc 2
  run pr-land o/r 7 --base main --message-file "$W/msg" --contexts-file "$W/none"; expect_rc 2; expect_in err "contexts file"
  expect_no_request; fin

  case_ "pr-land: a second land of the same repository waits for the lock (held by the test) and then runs"
  lsc; start
  local lockdir="$W/home/.local/state/orchestrate"
  mkdir -p "$lockdir"; mkfifo "$W/rel"
  ( exec 8>>"$lockdir/land-o__r.lock"; flock 8; : >"$W/held"; read -r _ <"$W/rel" ) &
  pid=$!
  timeout 10 bash -c 'until [ -e "$1" ]; do read -r -t 0.05 _ <> <(:) || true; done' _ "$W/held" || bad "the test could not take the lock"
  RC=0
  ( cenv FORGE_URL="http://127.0.0.1:$PORT" FORGE_ENV_FILE="$W/env" timeout 15 "$SCRIPTS/pr-land" o/r 7 --base main --message-file "$W/msg" --interval 1 --context "$CTX" --require-success "$CTX" >"$W/out" 2>"$W/err" ) &
  local lpid=$!
  # pr-land says it waits before it blocks: read that line (a hang guard of 10 s), never a timer
  grep -m1 -q "holds the lock; waiting" < <(timeout 10 tail -n +1 -F "$W/err" 2>/dev/null || true) && ok || bad "pr-land did not say it waits for the lock"
  expect_no_request   # nothing was sent while the lock is held
  echo go >"$W/rel"; wait "$pid" 2>/dev/null || true
  wait "$lpid" && RC=0 || RC=$?
  expect_rc 0; expect_in out "merged $MC"; expect_count "$MERGE7" 1
  fin

  case_ "pr-wait --allow-skipped: skipped is green with it and red without it; --after-id ignores older statuses"
  lsc '.statuses_by_sha[$sha]=[{id:1,context:$ctx,status:"skipped"}]'; start
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1; expect_rc 1; expect_in err "'$CTX' is skipped"
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1 --allow-skipped; expect_rc 0; expect_in out "all 1 context(s) are success"
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1 --allow-skipped --after-id 1; expect_rc 4; expect_in err "no status yet"
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --timeout 0 --interval 1 --after-id x; expect_rc 2
  fin

  case_ "pr-merge --allow-skipped: a skipped context merges with it and is refused without it"
  lsc '.statuses_by_sha[$sha]=[{id:1,context:$ctx,status:"skipped"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "is skipped, not success"; expect_count "$MERGE7" 0
  M --context "$CTX" --allow-skipped; expect_rc 0; expect_in out "merged $MC"
  fin
}

# ---------------------------------------------------------------- joblog
g_joblog() {
  local out="$W/logs" i
  { for i in $(seq 1 100); do echo "line $i"; done; } >"$W/long"
  local LONG; LONG=$(cat "$W/long")
  local J='.runs=[{id:4,head_sha:$sha},{id:5,head_sha:$sha},{id:3,head_sha:"dead"}]
   | .jobs={"5":[{id:10,name:"build (x86)/test",conclusion:"failure"},{id:11,name:"lint",conclusion:"success"},{id:12,name:"docs",conclusion:"failure"},{id:13,name:"skipme",conclusion:"skipped"}],"4":[{id:20,name:"old",conclusion:"failure"}]}
   | .logs={"10":($long + "\n"),"11":"lint ok\n","12":"docs broke\n","20":"old log\n"}'
  jsc() { jq -n --arg sha "$SHA" --arg ctx "$CTX" --arg long "$LONG" "$BASE | $J | ${1:-.}" >"$W/scn.json"; }

  case_ "job-log by run id: failed jobs only, safe names, tail, path"
  jsc; start; rm -rf "$out"
  run job-log o/r 5 --out "$out" --tail 3; expect_rc 0
  [ -f "$out/5-build__x86__test.log" ] && ok || bad "no build log in $(ls "$out" 2>&1)"
  [ -f "$out/5-docs.log" ] && ok || bad "no docs log"
  [ ! -e "$out/5-lint.log" ] && [ ! -e "$out/5-skipme.log" ] && ok || bad "a passing job was written"
  [ "$(wc -l <"$out/5-build__x86__test.log")" = 100 ] && ok || bad "log not complete"
  expect_in out "== $out/5-build__x86__test.log =="; expect_in out "line 100"; expect_in out "line 98"; expect_not_in out "line 97"
  expect_in out "docs broke"
  fin

  case_ "job-log default tail is 60 lines"
  jsc; start; rm -rf "$out"
  run job-log o/r 5 --out "$out" --job "build (x86)/test"; expect_rc 0
  expect_in out "line 41"; expect_not_in out "line 40"
  fin

  case_ "job-log by sha takes the newest run of that commit"
  jsc; start; rm -rf "$out"
  run job-log o/r --sha "$SHA" --out "$out"; expect_rc 0
  expect_in out "run 5 is the newest"; [ -f "$out/5-docs.log" ] && ok || bad "run 5 not used"
  [ ! -e "$out/4-old.log" ] && ok || bad "old run used"
  expect_in log "head_sha=$SHA"
  fin

  case_ "job-log --job takes a job whatever its conclusion; unknown job exits 1"
  jsc; start; rm -rf "$out"
  run job-log o/r 5 --out "$out" --job lint; expect_rc 0; [ -f "$out/5-lint.log" ] && ok || bad "no lint log"
  [ ! -e "$out/5-docs.log" ] && ok || bad "other job written"
  run job-log o/r 5 --out "$out" --job nope; expect_rc 1; expect_in err "no job named"
  fin

  case_ "job-log: no failed job, no run, unknown run exit 1"
  jsc '.jobs["5"]=[{id:11,name:"lint",conclusion:"success"}]'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "no failed job"
  [ ! -e "$out" ] || [ -z "$(ls "$out")" ] && ok || bad "files written"
  run job-log o/r --sha "$SHA2" --out "$out"; expect_rc 1; expect_in err "no workflow run"
  run job-log o/r 99 --out "$out"; expect_rc 1; expect_in err "HTTP 404"
  fin

  case_ "job-log: a job whose log cannot be fetched does not stop the others; the exit code is 1 and names the job (HTTP error and curl error alike); no .part file is left"
  jsc 'del(.logs["12"])'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "HTTP 404"; expect_in err "job 'docs'"; expect_in err "could not be fetched: 'docs' (12)"; expect_in err "1 other log(s) were written"
  [ -f "$out/5-build__x86__test.log" ] && ok || bad "no build log"; [ ! -e "$out/5-docs.log" ] && ok || bad "a log of the failed job exists"
  [ -z "$(find "$out" -name '*.part')" ] && ok || bad "a .part file is left: $(find "$out" -name '*.part')"
  expect_in out "== $out/5-build__x86__test.log =="; stop
  mkdir -p "$W/bin6"
  printf '#!/usr/bin/env bash\ncase "$*" in *"/jobs/12/logs"*) echo "curl: (28) timeout" >&2; exit 28 ;; esac\nexec "%s" "$@"\n' "$REAL_CURL" >"$W/bin6/curl"; chmod +x "$W/bin6/curl"
  jsc; start; rm -rf "$out"
  EXTRA_ENV=(PATH="$W/bin6:$W/bin:$PATH0"); run job-log o/r 5 --out "$out"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 1; expect_in err "job 'docs' (12): cannot talk to the forge (curl exit 28)"; expect_in err "could not be fetched: 'docs' (12)"
  [ -f "$out/5-build__x86__test.log" ] && ok || bad "no build log"; [ -z "$(find "$out" -name '*.part')" ] && ok || bad "a .part file is left"
  stop
  jsc '.logs={}'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "2 job(s) could not be fetched: 'build (x86)/test' (10), 'docs' (12)"; expect_not_in err "other log"
  [ -z "$(find "$out" -type f)" ] && ok || bad "files: $(find "$out" -type f)"
  fin

  case_ "job-log: a picked job whose id is no number is skipped and named, the others are written, and the exit is 1"
  jsc '.jobs["5"]=[{id:"12x",name:"weird",conclusion:"failure"},{id:12,name:"docs",conclusion:"failure"}]'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "job 'weird' is skipped: its id is no number"
  expect_in err "could not be fetched: 'weird' (no numeric id); 1 other log(s) were written"
  [ -f "$out/5-docs.log" ] && ok || bad "the other log was not written"; expect_in out "docs broke"; expect_count '/logs' 1
  stop
  jsc '.jobs["5"]=[{id:null,name:"a",conclusion:"failure"}]'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "no job has a numeric id"; expect_count '/logs' 0
  fin

  case_ "job-log: a log goes to disk as it is (NUL bytes, no added newline), whole or not at all"
  jsc '.logs["12"]="a\u0000b\nlast line without newline"'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 0
  cmp -s <(printf 'a\0b\nlast line without newline') "$out/5-docs.log" && ok || bad "the log differs: $(od -c "$out/5-docs.log" | head -3)"
  [ -z "$(find "$out" -name '*.part')" ] && ok || bad "a .part file is left"
  fin

  case_ "job-log: a command that fails under set -e is exit 1, never its own code; the log is written and no .part file is left"
  mkdir -p "$W/bin11"; printf '#!/bin/bash -p\nexit 7\n' >"$W/bin11/tail"; chmod +x "$W/bin11/tail"
  jsc '.jobs["5"]=[{id:12,name:"docs",conclusion:"failure"}]'; start; rm -rf "$out"
  EXTRA_ENV=(PATH="$W/bin11:$W/bin:$PATH0"); run job-log o/r 5 --out "$out"; EXTRA_ENV=(X_UNUSED=1)
  expect_rc 1; expect_in err "job-log: stopped by a command that failed (exit 7)"
  [ -f "$out/5-docs.log" ] && ok || bad "the log was not written"; [ -z "$(find "$out" -name '*.part')" ] && ok || bad "a .part file is left"
  fin

  case_ "job-log: a run id from the API that is no number is refused"
  jsc '.runs=[{id:"5/../../x",head_sha:$sha}]'; start; rm -rf "$out"
  run job-log o/r --sha "$SHA" --out "$out"; expect_rc 1; expect_in err "no number"; expect_count '/actions/runs/' 0; expect_count '/logs' 0
  fin

  case_ "job-log: equal safe names get the job id; job list pages"
  jsc '.cap=1 | .jobs["5"]=[{id:30,name:"a b",conclusion:"failure"},{id:31,name:"a_b",conclusion:"failure"},{id:32,name:"c",conclusion:"failure"}] | .logs={"30":"1\n","31":"2\n","32":"3\n"}'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 0
  [ "$(cat "$out/5-a_b-30.log")" = 1 ] && [ "$(cat "$out/5-a_b-31.log")" = 2 ] && [ "$(cat "$out/5-c.log")" = 3 ] && [ "$(find "$out" -type f | wc -l)" = 3 ] && ok || bad "files: $(ls "$out")"
  fin

  case_ "job-log: a job literally named like another job's suffixed file cannot overwrite it (every file of the run then starts with its id)"
  jsc '.jobs["5"]=[{id:30,name:"a b",conclusion:"failure"},{id:31,name:"a_b",conclusion:"failure"},{id:32,name:"a_b-31",conclusion:"failure"},{id:33,name:"z",conclusion:"failure"}] | .logs={"30":"1\n","31":"2\n","32":"3\n","33":"4\n"}'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 0
  [ "$(cat "$out/5-30-a_b.log")" = 1 ] && [ "$(cat "$out/5-31-a_b.log")" = 2 ] && [ "$(cat "$out/5-32-a_b-31.log")" = 3 ] && [ "$(cat "$out/5-33-z.log")" = 4 ] && [ "$(find "$out" -type f | wc -l)" = 4 ] && ok || bad "files: $(ls "$out")"
  stop
  jsc '.jobs["5"]=[{id:32,name:"a_b-31",conclusion:"failure"},{id:31,name:"a_b",conclusion:"failure"},{id:30,name:"a b",conclusion:"failure"}] | .logs={"30":"1\n","31":"2\n","32":"3\n"}'; start; rm -rf "$out"
  run job-log o/r 5 --out "$out"; expect_rc 0; [ "$(find "$out" -type f | wc -l)" = 3 ] && ok || bad "files: $(ls "$out")"
  fin

  case_ "job-log refuses to write through a symbolic link, in the directory or in a file name (exit 1, the path is named, nothing is written)"
  jsc; start; rm -rf "$out" "$W/real" "$W/victim" "$W/dirlink"
  mkdir "$W/real"; ln -s "$W/real" "$W/dirlink"
  run job-log o/r 5 --out "$W/dirlink"; expect_rc 1; expect_in err "symbolic link"; expect_in err "$W/dirlink"
  [ -z "$(find "$W/real" -mindepth 1)" ] && ok || bad "wrote through the directory link: $(find "$W/real" -mindepth 1)"
  expect_count '/logs' 0
  mkdir "$out"; printf 'keep\n' >"$W/victim"; ln -s "$W/victim" "$out/5-docs.log"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "symbolic link"; expect_in err "$out/5-docs.log"
  [ "$(cat "$W/victim")" = keep ] && ok || bad "the victim was written: $(cat "$W/victim")"
  [ ! -e "$out/5-build__x86__test.log" ] && ok || bad "another file was written before the refusal"
  expect_count '/logs' 0
  rm -f "$out/5-docs.log"; ln -s "$W/nonexistent-target" "$out/5-docs.log"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "symbolic link"; [ ! -e "$W/nonexistent-target" ] && ok || bad "a dangling link was followed"
  rm -f "$out/5-docs.log"; mkdir "$out/5-docs.log"
  run job-log o/r 5 --out "$out"; expect_rc 1; expect_in err "not a regular file"
  run job-log o/r 5 --out "$W/dirlink/"; expect_rc 1; expect_in err "symbolic link"
  run job-log o/r 5 --out "$W/dirlink//"; expect_rc 1; expect_in err "symbolic link"
  run job-log o/r 5 --out "$W/dirlink/."; expect_rc 1; expect_in err "symbolic link"; expect_in err "$W/dirlink"
  run job-log o/r 5 --out "$W/dirlink/./"; expect_rc 1; expect_in err "symbolic link"
  run job-log o/r 5 --out "$W/real/../dirlink/sub/.."; expect_rc 1; expect_in err "symbolic link"
  [ -z "$(find "$W/real" -mindepth 1)" ] && ok || bad "wrote through the directory link: $(find "$W/real" -mindepth 1)"
  rm -rf "$out/5-docs.log"; printf 'x\n' >"$W/plainfile"
  run job-log o/r 5 --out "$W/plainfile"; expect_rc 1; expect_in err "not a directory"
  fin

  case_ "job-log overwrites a regular file of an earlier run"
  jsc; start; rm -rf "$out"; mkdir "$out"; printf 'old\n' >"$out/5-docs.log"
  run job-log o/r 5 --out "$out"; expect_rc 0; [ "$(cat "$out/5-docs.log")" = "docs broke" ] && ok || bad "not overwritten: $(cat "$out/5-docs.log")"
  fin

  case_ "job-log usage errors exit 2 with no request"
  jsc; start
  run job-log o/r --out "$out"; expect_rc 2
  run job-log o/r 5; expect_rc 2
  run job-log o/r 5 --sha "$SHA" --out "$out"; expect_rc 2
  run job-log o/r --sha abc --out "$out"; expect_rc 2
  run job-log o/r x --out "$out"; expect_rc 2
  run job-log o/r 5 --out "$out" --tail x; expect_rc 2
  expect_no_request; fin
}

# ---------------------------------------------------------------- sens, envself
# sens: the cases that read the caller's environment if anything does (a token variable, the token file, the
# jq shim's failure switch, the retry bound, BASH_ENV). envself runs them in a nested suite whose caller has
# exported junk for every one of those names, and in this suite the child environment is compared with the
# allowlist.
g_branches() {
  case_ "pr-branches prints the head and base branch of every open PR and nothing of a closed one"
  jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE"' | .prs["8"]={title:"Stacked (#13)",state:"open",head_sha:$sha,head_ref:"stack",base_ref:"feat"}
    | .prs["9"]={title:"Old (#14)",state:"closed",head_sha:$sha,head_ref:"gone",base_ref:"main"}' >"$W/scn.json"; start
  run pr-branches o/r; expect_rc 0
  [ "$(sort "$W/out" | tr '\n' ' ')" = "feat feat main stack " ] && ok || bad "branches: $(tr '\n' ' ' <"$W/out")"
  expect_not_in out "gone"; expect_in log "GET /api/v1/repos/o/r/pulls?state=open&page=1"
  fin

  case_ "pr-branches reads every page of the open PRs"
  jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE"' | .cap=1 | .prs["8"]={title:"B (#13)",state:"open",head_sha:$sha,head_ref:"b2",base_ref:"main"}
    | .prs["9"]={title:"C (#14)",state:"open",head_sha:$sha,head_ref:"c3",base_ref:"main"}' >"$W/scn.json"; start
  run pr-branches o/r; expect_rc 0
  [ "$(sort -u "$W/out" | tr '\n' ' ')" = "b2 c3 feat main " ] && ok || bad "branches: $(tr '\n' ' ' <"$W/out")"
  expect_in log "pulls?state=open&page=3"
  fin

  case_ "pr-branches: no open PR prints nothing; a forge error exits 1; a bad repo exits 2 without a request"
  jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE"' | .prs["7"].state="closed"' >"$W/scn.json"; start
  run pr-branches o/r; expect_rc 0; [ ! -s "$W/out" ] && ok || bad "printed: $(cat "$W/out")"
  fin
  jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE"' | .fail=[{match:"GET .*/pulls$",code:500,message:"down"}]' >"$W/scn.json"; start
  run pr-branches o/r; expect_rc 1; expect_in err "HTTP 500"; [ ! -s "$W/out" ] && ok || bad "printed on an error"
  fin
  jq -n --arg sha "$SHA" --arg ctx "$CTX" "$BASE" >"$W/scn.json"; start
  run pr-branches bad; expect_rc 2; expect_no_request
  fin
}

g_sens() {
  local line name bad_names
  case_ "a script under test gets exactly the allowlisted environment"
  sc; start; : >"$W/envlog"
  EXTRA_ENV=(TOKEN=preexisting)
  run pr-merge o/r 7 --sha "$SHA" --base main --message-file "$W/msg" --context "$CTX"; expect_rc 0
  EXTRA_ENV=(X_UNUSED=1)
  bad_names=""
  while IFS= read -r line; do
    name=${line%%=*}
    case $name in PATH|HOME|LANG|TMPDIR|FORGE_URL|FORGE_ENV_FILE|TOKEN|X_UNUSED|PWD|OLDPWD|SHLVL|_) ;; *) bad_names="$bad_names $name" ;; esac
  done < <(grep -E '^[A-Za-z_][A-Za-z_0-9]*=' "$W/child.env" | sort -u)
  [ -z "$bad_names" ] && ok || bad "variables outside the allowlist:$bad_names"
  expect_in child.env "LANG=C.UTF-8"; expect_in child.env "HOME=$W/home"; expect_in child.env "TMPDIR=$W/tmp"
  rm -f "$W/envlog"; fin

  case_ "a merge with the default bounds: the token file, the jq shim and the retry bound are the case's own"
  sc '.merge_replies=[[405,"Please try again later"],[405,"Please try again later"],[200,""]]'; start
  M --context "$CTX"; expect_rc 0; expect_in out "merged $MC"; expect_count '^POST .*/merge ' 3
  stop
  sc; start
  run pr-wait o/r 7 --sha "${SHA:0:7}" --context "$CTX" --interval 1 --timeout 0; expect_rc 0
  fin

  case_ "the label check runs the real jq"
  sc '.prs["7"].labels=[{name:"final"}]'; start
  M --context "$CTX"; expect_rc 3; expect_in err "final"; expect_no_merge; fin
}
g_envself() {
  local n
  case_ "a caller's exported TOKEN, ENVF, JQ_FAIL_ON, FORGE_TEST_MERGE_RETRIES, BASH_ENV and a function named curl do not reach the suite or its children"
  printf 'echo ran >>"%s/mark"\n' "$W" >"$W/benv"
  : >"$W/mark"
  RC=0
  (
    # shellcheck disable=SC2329  # reached only through the environment
    curl() { echo leaked >>"$W/mark"; }
    export -f curl
    export TOKEN=junk ENVF=/nonexistent ENV_OVERRIDE=/nonexistent FTOK=junk JQ_FAIL_ON=a FORGE_TEST_MERGE_RETRIES=1 FORGE_TEST_MERGE_DELAY=junk BASH_ENV="$W/benv"
    FORGE_TEST_DIR="$W/nested" bash "$here/run.sh" sens
  ) >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 0; expect_in out "failed 0"
  n=$(sed -n 's/^passed \([0-9]*\),.*/\1/p' "$W/out"); [ "${n:-0}" -ge 20 ] && ok || bad "the nested suite ran too few checks: $(cat "$W/out")"
  [ "$(cat "$W/mark")" = ran ] && ok || bad "BASH_ENV or the exported function reached more than the nested suite itself: $(cat "$W/mark")"
  [ ! -e "$W/nested" ] || [ -z "$(ls "$W/nested")" ] && ok || bad "the nested suite left files"

  case_ "the suite's temp root is TMPDIR when FORGE_TEST_DIR is not set, and is left empty"
  RC=0; env -u FORGE_TEST_DIR TMPDIR="$W/tmproot" bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 0; expect_in out "failed 0"
  [ -d "$W/tmproot" ] && [ -z "$(ls "$W/tmproot")" ] && ok || bad "the suite did not work under TMPDIR, or left files: $(ls "$W/tmproot" 2>&1)"

  case_ "a caller's HOME with a broken ~/.jq (and a ~/.curlrc with -v) does not reach the suite's own jq or anything it starts"
  mkdir -p "$W/badhome"; printf 'def x: ;;\n' >"$W/badhome/.jq"; printf -- '-v\n' >"$W/badhome/.curlrc"
  RC=0; HOME="$W/badhome" FORGE_TEST_DIR="$W/nested" bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 0; expect_in out "failed 0"
  [ "$(cd "$W/badhome" && find . -mindepth 1 | sort | tr '\n' ' ')" = "./.curlrc ./.jq " ] && ok || bad "the caller's HOME changed: $(ls -A "$W/badhome")"
  [ ! -e "$W/nested" ] || [ -z "$(ls -A "$W/nested")" ] && ok || bad "the nested suite left files"

  case_ "with neither FORGE_TEST_DIR nor TMPDIR the suite refuses (exit 2, one line) and creates nothing, in HOME or the working directory"
  mkdir -p "$W/emptyhome" "$W/cwd"
  RC=0; (cd "$W/cwd" && env -u FORGE_TEST_DIR -u TMPDIR HOME="$W/emptyhome" bash "$here/run.sh" sens) >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "set TMPDIR or FORGE_TEST_DIR"
  [ "$(wc -l <"$W/err")" = 1 ] && [ ! -s "$W/out" ] && ok || bad "more than one line: $(cat "$W/out" "$W/err")"
  [ -z "$(ls -A "$W/emptyhome")" ] && [ -z "$(ls -A "$W/cwd")" ] && ok || bad "files were created: $(ls -A "$W/emptyhome" "$W/cwd")"

  case_ "a temp root that cannot be created is exit 2 with nothing created (no fallback to another directory)"
  printf 'x\n' >"$W/rootfile"
  RC=0; FORGE_TEST_DIR="$W/rootfile/sub" bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "cannot create the temp root"; expect_not_in out "passed"
  RC=0; FORGE_TEST_DIR="" TMPDIR="$W/rootfile" bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_not_in out "passed"
  [ "$(ls -A "$W/tmp")" = "" ] && ok || bad "something was created in the suite's TMPDIR: $(ls -A "$W/tmp")"
  RC=0; FORGE_SUITE_W="" bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_not_in out "passed"

  case_ "a marker set by the caller does not skip the run under env -i"
  mkdir -p "$W/fakew/forge-scripts-test.abcdef"
  RC=0; FORGE_SUITE_W="$W/fakew/forge-scripts-test.abcdef" TOKEN=junk bash "$here/run.sh" sens >"$W/out" 2>"$W/err" || RC=$?
  expect_rc 2; expect_in err "more than the allowlist"; [ -d "$W/fakew/forge-scripts-test.abcdef" ] && ok || bad "the fake temp dir was removed"
}

groups=("$@")
[ ${#groups[@]} -gt 0 ] || groups=(lib open wait merge land joblog branches sens envself)
for g in "${groups[@]}"; do
  case $g in
    lib) g_lib ;; open) g_open ;; wait) g_wait ;; merge) g_merge ;; land) g_land ;; joblog) g_joblog ;; branches) g_branches ;; sens) g_sens ;; envself) g_envself ;;
    *) echo "run.sh: unknown group $g" >&2; exit 2 ;;
  esac
done
echo "passed $PASS, failed $FAIL"
[ "$FAIL" = 0 ]
