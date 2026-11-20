# shellcheck shell=bash
# Shared code of the forge scripts (pr-open, pr-wait, pr-merge, job-log). Sourced, never run.
#
# The caller sets PROG (its own name) before sourcing and calls forge_init once. What this file does:
#   - refuses to run under xtrace (set -x, SHELLOPTS=xtrace): a trace would print the token;
#   - finds the base URL: FORGE_URL, else the first line of ~/.config/forge/url; no URL: exit 2;
#   - reads the token: key GITEA_AGENTS_TOKEN of ~/gitea/.env. FORGE_ENV_FILE replaces that path and
#     exists for the tests only. The file must be a regular file owned by you with mode 0600 or 0400;
#   - sends the token only in a header curl reads from a process substitution, so it is never in an
#     argument list, and never prints it; no variable of this file is exported;
#   - runs curl with -q as its first argument (no ~/.curlrc, $CURL_HOME or XDG curlrc: a "-v" or "--trace"
#     there would print the Authorization header) and with --noproxy '*' (the forge is local; a proxy from
#     the environment must never see the token). This wrapper is the only place that calls curl;
#   - api / api_ok / get_all: one call, one paged list. A failed call prints the HTTP status and the
#     reply's message field (never headers) and exits 1.
case $- in *x*) echo "${PROG:-forge}: refusing to run with xtrace (set -x): it would print the token" >&2; exit 2 ;; esac
case ${SHELLOPTS:-} in *xtrace*) echo "${PROG:-forge}: refusing to run with xtrace (SHELLOPTS): it would print the token" >&2; exit 2 ;; esac
umask 077

# A variable that arrives in the caller's environment keeps its export attribute when the script assigns
# it, and would then reach every child process. Drop the attribute from everything this file sets, before
# the first assignment. The token has a script-private name, so a caller's TOKEN is never involved.
set +a   # SHELLOPTS=allexport in the caller's environment would export every assignment below
export -n PROG API_RC API_CODE API_BODY API _FORGE_TOKEN LIMIT MAX_PAGES
LIMIT=50        # Gitea caps a page at 50 by default; a lower server cap is safe because paging runs to an empty page
MAX_PAGES=500
API_RC=0 API_CODE="" API_BODY="" API="" _FORGE_TOKEN=""

# die CODE MESSAGE...
die() { local code=$1; shift; echo "$PROG: $*" >&2; exit "$code"; }
# usage_exit FILE: print the header comment of FILE (from its second line up to "set -euo") and exit 0.
usage_print() { sed -n '2,/^set -euo/p' "$1" | sed -e '$d' -e 's/^# \{0,1\}//'; }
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
  local base="" f mode key=GITEA_AGENTS_TOKEN tf scheme auth
  command -v jq >/dev/null || die 2 "jq not found"
  command -v curl >/dev/null || die 2 "curl not found"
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
}

hdr() { printf 'Authorization: token %s\n' "$_FORGE_TOKEN"; }

# api_raw METHOD PATH [JSON]: one call. Sets API_RC (curl's exit code), API_CODE and API_BODY; a network
# failure does not exit (API_RC is not 0 and the other two are empty).
api_raw() {
  local out=""
  API_RC=0 API_CODE="" API_BODY=""
  if [ $# -ge 3 ]; then
    out=$(curl -q --noproxy '*' -sS --max-time 60 -X "$1" -H @<(hdr) -H 'Accept: application/json' -H 'Content-Type: application/json' \
      --data-binary @- -w '\n%{http_code}' "$API$2" <<<"$3") || API_RC=$?
  else
    out=$(curl -q --noproxy '*' -sS --max-time 60 -X "$1" -H @<(hdr) -H 'Accept: application/json' \
      -w '\n%{http_code}' "$API$2" </dev/null) || API_RC=$?
  fi
  [ "$API_RC" = 0 ] || return 0
  API_CODE=${out##*$'\n'}
  API_BODY=${out%$'\n'*}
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
# (#N, OWNER/REPO#N, !N, or an issue or pull URL), "" when there is none.
issue_ref_text() {
  local t
  t=$(cat)
  if grep -qE '#[0-9]+' <<<"$t"; then echo "an issue reference (#N)"
  elif grep -qE '(^|[^[:alnum:]])![0-9]+' <<<"$t"; then echo "a merge request reference (!N)"
  elif grep -qiE 'https?://[^[:space:]]*/(issues?|pulls?)/[0-9]+' <<<"$t"; then echo "an issue or pull request link"
  fi
}
