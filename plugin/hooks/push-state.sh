#!/bin/sh
# Zero-token, non-blocking status notification for local agent hooks.
# Usage: push-state.sh <working|thinking|celebrate|idle|error|stretch> [agent]
case "$1" in
  working|thinking|celebrate|idle|error|stretch) ;;
  *) exit 0 ;;
esac

state=$1
case "$2" in
  claude-code|codex-astra|codex|yunfun)
    payload='{"state":"'"$state"'","agent":"'"$2"'"}'
    ;;
  *)
    payload='{"state":"'"$state"'"}'
    ;;
esac

/usr/bin/curl -q -sS --max-time 0.5 --noproxy '*' -X POST http://127.0.0.1:4789/event \
  -H 'Content-Type: application/json' -d "$payload" </dev/null >/dev/null 2>&1 &
exit 0
