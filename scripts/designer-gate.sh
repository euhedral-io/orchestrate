#!/usr/bin/env bash
# designer-gate.sh: the hard half of "the designer type is user-invoked only". Two Claude Code hooks
# (in ~/.claude/settings.json) run it:
#   designer-gate.sh prompt   UserPromptSubmit: when the user's own message names the designer or Fable,
#                             record one approval for this session; "don't use the designer" takes it back.
#   designer-gate.sh tool     PreToolUse on Agent|Task|Workflow: a launch of an agent type that ends in
#                             "-designer" (the shared orch-designer; the old <project>-designer types match
#                             too) is refused unless this session holds an approval.
# An approval covers one designer launch: the first launch stamps it, relaunches pass for RETRY_S after
# that (a failed start can be repeated), then the user has to name the designer again. An unused approval
# lapses after TTL_S. Every other agent type passes untouched; so does a message to a designer that is
# already running (same task). Both hooks read the hook's JSON on stdin and never fail the tool call on
# their own errors: a broken gate must not block ordinary agents.
set -u
mode=${1:-tool}
dir=${ORCH_DESIGNER_GATE_DIR:-${XDG_STATE_HOME:-$HOME/.local/state}/orchestrate/designer-gate}
TTL_S=${ORCH_DESIGNER_TTL_S:-43200}      # an unused approval lapses after 12 h
RETRY_S=${ORCH_DESIGNER_RETRY_S:-900}    # relaunches pass for 15 min after the first launch

command -v jq >/dev/null || exit 0
input=$(cat)
sid=$(printf '%s' "$input" | jq -r '.session_id // "none"' 2>/dev/null | tr -cd 'A-Za-z0-9_-')
[ -n "$sid" ] || sid=none
tok=$dir/$sid
now=$(date +%s)

case $mode in
prompt)
    text=$(printf '%s' "$input" | jq -r '.prompt // ""' 2>/dev/null | tr '[:upper:]' '[:lower:]' | tr '\n' ' ')
    printf '%s' "$text" | grep -Eq '(^|[^a-z])(designer|fable)([^a-z]|$)' || exit 0
    if printf '%s' "$text" | grep -Eq "(^|[^a-z])(don'?t|do not|not|never|no|without|skip|stop)([^a-z]+[a-z]+){0,3}[^a-z]+(the +)?(designer|fable)([^a-z]|\$)"; then
        rm -f "$tok"
    else
        mkdir -p "$dir" && printf 'granted %s\n' "$now" > "$tok"
    fi
    exit 0   # nothing on stdout: a UserPromptSubmit hook's output would be added to the model's context
    ;;
tool)
    tool=$(printf '%s' "$input" | jq -r '.tool_name // ""' 2>/dev/null)
    case $tool in
    Agent | Task)
        type=$(printf '%s' "$input" | jq -r '.tool_input.subagent_type // ""' 2>/dev/null)
        ;;
    Workflow)
        # a workflow script can launch agent types too: look for a designer type in the script it runs
        body=$(printf '%s' "$input" | jq -r '.tool_input | (.script // ""), (.args // "" | tostring)' 2>/dev/null)
        path=$(printf '%s' "$input" | jq -r '.tool_input.scriptPath // ""' 2>/dev/null)
        [ -n "$path" ] && [ -r "$path" ] && body="$body $(cat "$path")"
        type=$(printf '%s' "$body" | grep -Eio '[a-z0-9_]+(-[a-z0-9_]+)*-designer' | head -1)
        ;;
    *) exit 0 ;;
    esac
    case $(printf '%s' "$type" | tr '[:upper:]' '[:lower:]') in
    *-designer) ;;
    *) exit 0 ;;
    esac

    if [ -r "$tok" ]; then
        read -r state at < "$tok"
        case $at in '' | *[!0-9]*) at=0 ;; esac
        if [ "$state" = granted ] && [ $((now - at)) -le "$TTL_S" ]; then
            printf 'used %s\n' "$now" > "$tok"
            exit 0
        fi
        if [ "$state" = used ] && [ $((now - at)) -le "$RETRY_S" ]; then
            exit 0
        fi
        rm -f "$tok"
    fi
    jq -n --arg t "$type" '{hookSpecificOutput: {hookEventName: "PreToolUse", permissionDecision: "deny",
        permissionDecisionReason: ("Refused by the designer gate: the agent type \($t) is user-invoked only, and the user has not named the designer or Fable in a message of their own in this session (or that approval has been used: one approval covers one launch). Do not retry and do not work around the gate. Planning and research go to the review model; if this problem deserves the designer, say so to the user in one line and carry on.")}}'
    exit 0
    ;;
esac
exit 0
