# shellcheck shell=bash
# Shared code of the forge scripts (pr-open, pr-wait, pr-merge, job-log). Sourced, never run.
#
# The caller sets PROG (its own name) before sourcing and calls forge_init once. What this file does:
#   - refuses to run outside bash's privileged mode (bash -p: no function is imported from the environment,
#     and BASH_ENV, ENV and SHELLOPTS are ignored; each script runs itself again under /bin/bash -p first);
#   - refuses to run under xtrace (bash -p -x): a trace would print the token;
#   - finds the base URL: FORGE_URL, else the first line of ~/.config/forge/url; no URL: exit 2;
#   - reads the token: key GITEA_AGENTS_TOKEN of ~/gitea/.env. FORGE_ENV_FILE replaces that path and
#     exists for the tests only. The file must be a regular file owned by you with mode 0600 or 0400;
#   - checks that jq and curl are on PATH and that curl is 7.84 or newer (exit 2 otherwise). A jq in a mise
#     shims directory does not count: the shim starts mise, which cannot run without the real HOME;
#   - sends the token only in a header curl reads from a process substitution, so it is never in an
#     argument list, and never prints it; no variable of this file is exported;
#   - runs curl with -q as its first argument (no ~/.curlrc, $CURL_HOME or XDG curlrc: a "-v" or "--trace"
#     there would print the Authorization header) and with --noproxy '*' (the forge is local; a proxy from
#     the environment must never see the token). This wrapper is the only place that calls curl;
#   - calls curl as "command curl" and defines jq as a function that runs the jq binary found at start, by
#     its path, with HOME set to a directory that does not exist, so jq loads no ~/.jq;
#   - api / api_ok / get_all: one call, one paged list. A failed call prints the HTTP status and the
#     reply's message field (never headers) and exits 1. API_TOTAL is the reply's X-Total-Count header ("" when
#     there is none);
#   - get_statuses: every status of a commit, see there.
# bash -p still takes FUNCNEST, BASH_COMPAT and POSIXLY_CORRECT from the environment. A low FUNCNEST makes
# bash drop a whole command that calls too deep (no exit, no trap: a check would be skipped), BASH_COMPAT
# changes what [[ =~ ]] patterns mean, and posix mode changes more. No function has been called yet; set +o
# posix also unsets POSIXLY_CORRECT.
unset -v FUNCNEST BASH_COMPAT; set +o posix
case $- in *p*) ;; *) echo "${PROG:-forge}: must run under /bin/bash -p" >&2; exit 2 ;; esac
case $- in *x*) echo "${PROG:-forge}: refusing to run with xtrace (set -x): it would print the token" >&2; exit 2 ;; esac
umask 077
# jq is called by the path forge_init found (through command, like curl); HOME=/nonexistent keeps a ~/.jq
# (definitions jq adds to every program) out of every check
jq() { HOME=/nonexistent command "${_FORGE_JQ:-jq}" "$@"; }

# A variable that arrives in the caller's environment keeps its export attribute when the script assigns
# it, and would then reach every child process. Drop the attribute from everything this file sets, before
# the first assignment. The token has a script-private name, so a caller's TOKEN is never involved.
set +a   # "bash -p -a pr-merge" would export every assignment below
export -n _FORGE_DONE FORGE_FAIL_CODE FORGE_DIE_NOTE PROG API_RC API_CODE API_BODY API_TOTAL API _FORGE_TOKEN _FORGE_JQ LIMIT MAX_PAGES STATUS_READS STATUS_PAUSE STATUSES STATUS_ERR
LIMIT=50        # Gitea caps a page at 50 by default; a lower server cap is safe because paging runs to an empty page
MAX_PAGES=500
STATUS_READS=3 STATUS_PAUSE=2   # reads of a commit's statuses before a count that does not add up is refused, seconds between them
API_RC=0 API_CODE="" API_BODY="" API_TOTAL="" API="" _FORGE_TOKEN="" _FORGE_JQ=""

# die CODE MESSAGE...: print the message and exit with CODE. forge_exit CODE: exit with CODE. Every exit the
# scripts mean to take goes through one of the two. FORGE_DIE_NOTE, when not empty, is added to the message of
# every exit 1 (pr-merge sets it while it checks the PR again before a retry).
FORGE_DIE_NOTE=""
die() {
  local code=$1; shift
  if [ "$code" = 1 ] && [ -n "$FORGE_DIE_NOTE" ]; then echo "$PROG: $*; $FORGE_DIE_NOTE" >&2; else echo "$PROG: $*" >&2; fi
  forge_exit "$code"
}
forge_exit() { _FORGE_DONE=1; exit "$1"; }
# Any other exit with a code that is not 0 (a command that failed under set -e, a jq that could not run) would
# leave the command's own code, which the table may give another meaning. It becomes FORGE_FAIL_CODE (1;
# pr-merge sets 6 once a merge request was sent, pr-open once the create request was sent, pr-wait 5) with a
# line that says so. forge_on_exit [CODE] is the EXIT trap of every script (CODE: the exit code, default $?);
# job-log calls it from its own with the code.
_FORGE_DONE=0 FORGE_FAIL_CODE=1
forge_on_exit() {
  local rc=${1:-$?}
  if [ "$rc" != 0 ] && [ "$_FORGE_DONE" = 0 ]; then
    _FORGE_DONE=1
    echo "$PROG: stopped by a command that failed (exit $rc)" >&2
    exit "$FORGE_FAIL_CODE"
  fi
}
trap forge_on_exit EXIT
# usage_print FILE: print the header comment of FILE (from its second line up to the first line that is no
# comment), then the table of exit codes, which is the same for the four scripts; exit 0 is the caller's business.
usage_print() {
  sed -n '2,${/^#/!q;s/^# \{0,1\}//;p}' "$1"
  cat <<'TABLE'

Exit codes of pr-open, pr-wait, pr-merge and job-log:
  code  script    meaning
  0     pr-open   the PR was opened ("<number> <html_url>" is printed)
        pr-wait   every named context is success on a head that starts with PREFIX
        pr-merge  this call merged the PR into BRANCH ("merged <merge commit sha>" is printed)
        job-log   the log of every job it was to fetch was written
  1     all       the script is not running under /bin/bash -p and could not run itself again under it; a
                  command failed where none should ("stopped by a command that failed"; that is exit 5 in
                  pr-wait, and exit 6 once pr-merge sent a merge request or pr-open the create request)
        pr-open   nothing was created: an HTTP or network error before the create request (the labels), a
                  --label that is missing or ambiguous, the create request could not be sent (curl exit 6 or 7)
                  or was answered 4xx (but 408 and 429, which are 6)
        pr-wait   a named context is not green; the PR is closed or merged
        pr-merge  nothing this call sent can have merged: an HTTP or network error, or a reply that cannot be
                  used, before the merge request; curl could not send it (exit 6 or 7); or an error after merge
                  requests that were all answered 405 "try again later"
        job-log   an HTTP or network error; no run, no failed job or no job of that name; a picked job whose id
                  is no number (skipped) or whose log could not be fetched or written (the other logs are still
                  written; each such job is named); a symbolic link, or something that is no directory or
                  regular file, where DIR or a log would go
  2     all       usage error; a refused argument, title, body, token file or forge URL; jq or curl not on
                  PATH, or curl older than 7.84; xtrace (set -x); not under /bin/bash -p (nothing was sent)
  3     pr-merge  refused: nothing was merged by this call (one line says why)
        pr-wait   the PR's head no longer starts with PREFIX
  4     pr-wait   timeout (the contexts still missing or pending are printed)
  5     pr-wait   an HTTP or network error, or a reply that cannot be used, lasted until the timeout; or the
                  read of the PR was answered 400, 401, 403, 404, 410 or 422 (at once, without waiting)
  6     pr-merge  a merge request was sent and the outcome is open or not confirmed: an answer that is no
                  2xx, 405 or 409, or no answer; merged without a 2xx of this call; after a 2xx the PR cannot
                  be read, does not say merged, has no merge commit, or was merged into another base. Read the
                  PR before doing anything else
        pr-open   the create request was sent and failed without a clear answer (timeout, reset, 5xx, 408,
                  429, no status, a 2xx reply without a PR number): the PR may exist; look for it before trying
                  again
  128+, pr-merge  the script was killed by a signal (128 + its number; no message), or a wrapper such as
  124   pr-open   timeout ended it with its own code (124): the outcome is open. Treat it as 6: read the PR
                  (or look for it) before doing anything else. After such a run of pr-merge, a re-run's exit
                  3 "the PR is already merged" can be the killed run's own merge
TABLE
}
# need_val OPTION ARGC: usage error when an option has no value.
need_val() { [ "$2" -ge 2 ] || die 2 "$1 needs a value"; }
is_repo() { [[ $1 =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ ]]; }
is_uint() { [[ $1 =~ ^[0-9]+$ ]]; }

# is_loopback_host AUTHORITY: host[:port] names this machine: localhost, 127.0.0.0/8 or [::1].
is_loopback_host() {
  local h=$1 o rest
  if [[ $h == \[* ]]; then h=${h%%]*}]; else h=${h%%:*}; fi
  rest=${1#"$h"}
  [[ $rest =~ ^(:[0-9]*)?$ ]] || return 1
  h=${h,,}
  case $h in localhost|'[::1]') return 0 ;; esac
  [[ $h =~ ^127\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
  for o in "${BASH_REMATCH[@]:1}"; do [ $((10#$o)) -le 255 ] || return 1; done
}

forge_init() {
  local base="" f mode key=GITEA_AGENTS_TOKEN tf scheme auth v c
  # type -aP looks at PATH only (jq is also the name of the function above). The first jq that is not a mise
  # shim is taken: a shim starts mise, which refuses its config when HOME is not the real one
  _FORGE_JQ=""
  while IFS= read -r c; do case $c in */mise/shims/*) ;; *) _FORGE_JQ=$c; break ;; esac; done < <(type -aP jq)
  [ -n "$_FORGE_JQ" ] || die 2 "jq not found on PATH (a mise shim does not count)"
  type -P curl >/dev/null || die 2 "curl not found on PATH"
  base=${FORGE_URL-}
  if [ -z "$base" ]; then
    f=$HOME/.config/forge/url
    if [ -r "$f" ]; then IFS= read -r base <"$f" || true; fi
  fi
  base=$(printf '%s' "$base" | tr -d '[:space:]')
  base=${base%/}
  [ -n "$base" ] || die 2 "no forge URL: set FORGE_URL or put it on the first line of ~/.config/forge/url"
  [[ $base =~ ^(https?)://([^/]+)(/.*)?$ ]] || die 2 "the forge URL must start with http:// or https://"
  scheme=${BASH_REMATCH[1]} auth=${BASH_REMATCH[2]}
  case $base in *[?#]*) die 2 "the forge URL must not have a query or a fragment" ;; esac
  case $auth in *@*) die 2 "the forge URL must not have a user name or password" ;; esac
  if [ "$scheme" = http ]; then
    is_loopback_host "$auth" || die 2 "an http:// forge URL must point to this machine (localhost, 127.0.0.0/8, [::1]); use https:// for any other host"
  fi
  API=$base/api/v1
  tf=${FORGE_ENV_FILE:-$HOME/gitea/.env}
  [ -e "$tf" ] || die 2 "token file not found"
  [ -f "$tf" ] && [ ! -L "$tf" ] || die 2 "token file must be a regular file"
  mode=$(stat -c %a "$tf")
  [ "$mode" = 600 ] || [ "$mode" = 400 ] || die 2 "token file must be mode 0600 or 0400 (is $mode)"
  [ "$(stat -c %u "$tf")" = "$(id -u)" ] || die 2 "token file must be owned by you"
  [ "$(grep -c -- "^${key}=" "$tf" || true)" -le 1 ] || die 2 "the key $key appears more than once in the token file"
  _FORGE_TOKEN=$(sed -n "s/^${key}=//p" "$tf" | head -n 1 | sed -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")
  [ -n "$_FORGE_TOKEN" ] || die 2 "no token found in the token file"
  case $_FORGE_TOKEN in *[[:space:]]*) die 2 "the token contains white space" ;; esac
  # %header{} in -w (the X-Total-Count reads) needs curl 7.84
  v=$(command curl -q --version </dev/null 2>/dev/null) || v=""
  v=${v%%$'\n'*}
  [[ $v =~ ^curl\ ([0-9]+)\.([0-9]+)\. ]] || die 2 "cannot tell the version of curl"
  (( BASH_REMATCH[1] > 7 || (BASH_REMATCH[1] == 7 && BASH_REMATCH[2] >= 84) )) || die 2 "curl ${BASH_REMATCH[1]}.${BASH_REMATCH[2]} is too old: 7.84 or newer is needed"
}

hdr() { printf 'Authorization: token %s\n' "$_FORGE_TOKEN"; }

# api_raw METHOD PATH [JSON]: one call. Sets API_RC (curl's exit code), API_CODE, API_TOTAL and API_BODY; a
# network failure does not exit (API_RC is not 0 and the others are empty). API_TOTAL is read from the reply's
# X-Total-Count header by curl itself (%header{} needs curl 7.84, which forge_init checks for).
api_raw() {
  local out="" rest
  API_RC=0 API_CODE="" API_BODY="" API_TOTAL=""
  if [ $# -ge 3 ]; then
    out=$(command curl -q --noproxy '*' -sS --max-time 60 -X "$1" -H @<(hdr) -H 'Accept: application/json' -H 'Content-Type: application/json' \
      --data-binary @- -w '\n%header{x-total-count}\n%{http_code}' "$API$2" <<<"$3") || API_RC=$?
  else
    out=$(command curl -q --noproxy '*' -sS --max-time 60 -X "$1" -H @<(hdr) -H 'Accept: application/json' \
      -w '\n%header{x-total-count}\n%{http_code}' "$API$2" </dev/null) || API_RC=$?
  fi
  [ "$API_RC" = 0 ] || return 0
  API_CODE=${out##*$'\n'}
  rest=${out%$'\n'*}
  API_TOTAL=$(printf '%s' "${rest##*$'\n'}" | tr -d '[:space:]')
  API_BODY=${rest%$'\n'*}
}
# api_download PATH FILE: GET PATH and write the reply body to FILE (curl -o; no shell variable holds it, so size
# and NUL bytes do not matter). Sets API_RC and API_CODE like api_raw. On anything but 2xx the body is not kept
# in FILE's place: API_BODY holds its first 4 kB (for api_message) and FILE is removed.
api_download() {
  API_RC=0 API_CODE="" API_BODY="" API_TOTAL=""
  API_CODE=$(command curl -q --noproxy '*' -sS --max-time 600 -H @<(hdr) -H 'Accept: */*' -o "$2" -w '%{http_code}' "$API$1" </dev/null) || API_RC=$?
  if [ "$API_RC" != 0 ]; then API_CODE=""; rm -f -- "$2"; return 0; fi
  if [[ $API_CODE != 2* ]]; then API_BODY=$(head -c 4096 -- "$2" 2>/dev/null || true); rm -f -- "$2"
  elif [ ! -e "$2" ]; then : >"$2"   # curl writes no file for an empty body
  fi
}
# api METHOD PATH [JSON]: like api_raw; a network failure or a reply without a status exits 1.
api() {
  api_raw "$@"
  [ "$API_RC" = 0 ] || die 1 "cannot talk to the forge (curl exit $API_RC)"
  [[ $API_CODE =~ ^[0-9]{3}$ ]] || die 1 "the forge sent no HTTP status"
}
api_message() { jq -r 'if type == "object" then (.message // empty) else empty end' <<<"$API_BODY" 2>/dev/null | tr -d '\r' | head -c 300 || true; }
fail_http() { local m; m=$(api_message); die 1 "HTTP $API_CODE: ${m:-no message in the reply}"; }
# api_ok METHOD PATH [JSON]: like api; anything but 2xx prints the status and message and exits 1.
api_ok() { api "$@"; [[ $API_CODE == 2* ]] || fail_http; }

# get_all PATH [JQ_SELECTOR]: every item of a paged list as one JSON array. The selector picks the array
# out of the reply (default: the reply itself). Paging runs until an empty page.
get_all() {
  local path=$1 sel=${2:-.} p=1 all='[]' items prev="" n sep='?'
  case $path in *\?*) sep='&' ;; esac
  while :; do
    [ "$p" -le "$MAX_PAGES" ] || die 1 "more than $MAX_PAGES pages of $path"
    api_ok GET "$path${sep}page=$p&limit=$LIMIT"
    items=$(jq -c "$sel" <<<"$API_BODY" 2>/dev/null) || die 1 "the reply for $path is not JSON"
    jq -e 'type == "array"' <<<"$items" >/dev/null || die 1 "the reply for $path is not a list"
    n=$(jq 'length' <<<"$items")
    [ "$n" != 0 ] || break
    [ "$items" != "$prev" ] || die 1 "the server ignores paging for $path (page $p repeats page $((p - 1)))"
    all=$(jq -c -s 'add' <<<"$all $items")
    prev=$items
    p=$((p + 1))
  done
  printf '%s\n' "$all"
}

# api_error_text: after api_raw, "" when the call succeeded (2xx), else what went wrong, in one line.
api_error_text() {
  local m
  if [ "$API_RC" != 0 ]; then echo "cannot talk to the forge (curl exit $API_RC)"; return 0; fi
  [[ $API_CODE =~ ^[0-9]{3}$ ]] || { echo "the forge sent no HTTP status"; return 0; }
  [[ $API_CODE == 2* ]] && return 0
  m=$(api_message)
  echo "HTTP $API_CODE: ${m:-no message in the reply}"
}

# get_statuses OWNER/REPO SHA: every status of the commit as one JSON array in the variable STATUSES. The list
# is requested with an explicit order (sort=leastindex) and its pages are read until an empty one; rows with the
# same numeric id are kept once. The read counts only when every row has a numeric id (a row without one cannot
# be told from a row read twice), every page has a numeric X-Total-Count header and the number of distinct rows
# equals the header of the last page (the empty one, sent after every row was read: a status is never
# deleted, so the rows read are a subset of that count, and an equal count means none was missed). Otherwise the whole list is read again after STATUS_PAUSE seconds, up to STATUS_READS reads in
# all. Returns 0; or 1 with STATUS_ERR set when no read counts; or 2 with STATUS_ERR set on an HTTP or network
# error or a reply that is no list. It never exits.
# shellcheck disable=SC2034  # STATUSES and STATUS_ERR are read by the scripts that source this file
STATUSES="" STATUS_ERR=""
# shellcheck disable=SC2034
get_statuses() {
  local path="/repos/$1/commits/$2/statuses" nread=0 p all items n total distinct e prev nohdr noid
  STATUSES="" STATUS_ERR=""
  while [ "$nread" -lt "$STATUS_READS" ]; do
    [ "$nread" = 0 ] || sleep "$STATUS_PAUSE"
    nread=$((nread + 1))
    p=1 all='[]' total="" prev="" nohdr=0
    while :; do
      [ "$p" -le "$MAX_PAGES" ] || { STATUS_ERR="more than $MAX_PAGES pages of statuses"; return 2; }
      api_raw GET "$path?sort=leastindex&page=$p&limit=$LIMIT"
      e=$(api_error_text)
      [ -z "$e" ] || { STATUS_ERR=$e; return 2; }
      total=$API_TOTAL   # after the loop: the header of the last page read
      [[ $total =~ ^[0-9]+$ ]] || nohdr=1
      items=$(jq -c '.' <<<"$API_BODY" 2>/dev/null) || { STATUS_ERR="the statuses reply is not JSON"; return 2; }
      jq -e 'type == "array"' <<<"$items" >/dev/null || { STATUS_ERR="the statuses reply is not a list"; return 2; }
      n=$(jq 'length' <<<"$items")
      [ "$n" != 0 ] || break
      [ "$items" != "$prev" ] || { STATUS_ERR="the server ignores paging for the statuses (page $p repeats page $((p - 1)))"; return 2; }
      all=$(jq -c -s 'add' <<<"$all $items")
      prev=$items
      p=$((p + 1))
    done
    noid=$(jq '[.[] | select((.id | type) != "number")] | length' <<<"$all") || noid=""
    all=$(jq -c '[.[] | select((.id | type) == "number")] | unique_by(.id)' <<<"$all") || all=""
    distinct=$(jq 'length' <<<"$all") || distinct=""
    if [ "$noid" = 0 ] && [ "$nohdr" = 0 ] && [ -n "$distinct" ] && [ "$total" = "$distinct" ]; then STATUSES=$all; return 0; fi
    if [ "$noid" != 0 ]; then
      STATUS_ERR="the statuses of ${2:0:12} cannot be counted: ${noid:-some} row(s) of the list have no numeric id"
    elif [ "$nohdr" = 1 ]; then
      STATUS_ERR="the statuses of ${2:0:12} cannot be counted: a page of the list has no numeric X-Total-Count header"
    else
      STATUS_ERR="the statuses of ${2:0:12} do not add up: $distinct distinct rows read, the X-Total-Count of the last page says $total"
    fi
  done
  return 1
}

# ctx_state STATUSES CONTEXT: the state of the newest (highest numeric id) status of CONTEXT, "" when there
# is none. Fails (and prints nothing) when a status of CONTEXT has no numeric id: the order of the list is
# never a guess.
ctx_state() {
  jq -r --arg c "$2" '[.[] | select(.context == $c)] | if all(.[]; (.id | type) == "number") then (sort_by(.id) | last | (.status // "")) else error("a status without a numeric id") end' <<<"$1" 2>/dev/null
}

# has_wip_prefix TITLE: true when Gitea would mark the title as a draft (WIP:, [WIP], Draft:, [Draft], any case).
has_wip_prefix() {
  local t=$1
  t=${t#"${t%%[![:space:]]*}"}
  t=${t^^}
  case $t in "WIP:"*|"[WIP]"*|"DRAFT:"*|"[DRAFT]"*) return 0 ;; esac
  return 1
}

# forbidden_text: reads a text on stdin; prints why it may not be sent ("" when it is fine). Attribution is
# matched narrowly: a Co-Authored-By line, "Generated with [Claude" / "Generated with Claude", a claude.ai
# session link (any case); "generated with protoc" is fine.
forbidden_text() {
  local t
  t=$(cat)
  if grep -qiE '^[[:space:]]*co-authored-by:' <<<"$t"; then echo "it has a Co-Authored-By line"
  elif grep -qiE 'generated with \[?claude' <<<"$t"; then echo "it has a Generated-with line"
  elif grep -qiE 'claude\.ai/code/session' <<<"$t"; then echo "it has a session link"
  fi
}

# issue_ref_text: reads a text on stdin; prints what kind of issue or pull request reference it holds
# (#N, OWNER/REPO#N, !N, OWNER/REPO!N, an issue or pull URL, a path ending in /merge_request(s)/N), "" when
# there is none.
issue_ref_text() {
  local t
  t=$(cat)
  if grep -qE '#[0-9]+' <<<"$t"; then echo "an issue reference (#N)"
  elif grep -qE '(^|[^[:alnum:]])![0-9]+' <<<"$t"; then echo "a merge request reference (!N)"
  elif grep -qE '[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+![0-9]+' <<<"$t"; then echo "a merge request reference (OWNER/REPO!N)"
  elif grep -qiE 'https?://[^[:space:]]*/(issues?|pulls?)/[0-9]+' <<<"$t"; then echo "an issue or pull request link"
  elif grep -qiE '/merge_requests?/[0-9]+' <<<"$t"; then echo "a merge request link"
  fi
}
