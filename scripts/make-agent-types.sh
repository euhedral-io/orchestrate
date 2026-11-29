#!/usr/bin/env bash
# Compatibility wrapper: delegates to adapters/claude-code/make-agent-types.sh.
d=${0%/*}; [ "$d" = "$0" ] && d=.
exec "$BASH" "$d/../adapters/claude-code/make-agent-types.sh" "$@"
