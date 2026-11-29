#!/usr/bin/env bash
# Compatibility wrapper: delegates to adapters/claude-code/designer-gate.sh.
d=${0%/*}; [ "$d" = "$0" ] && d=.
exec "$BASH" "$d/../adapters/claude-code/designer-gate.sh" "$@"
