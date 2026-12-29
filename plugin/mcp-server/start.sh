#!/bin/bash
# Launch the stdio MCP server with whichever Node.js this Mac has.
set -euo pipefail
DIR="$(cd "$(dirname "$0")" && pwd)"
NODE=""
for candidate in \
  "${NODE_BINARY:-}" \
  "$(command -v node 2>/dev/null || true)" \
  /opt/homebrew/bin/node \
  /usr/local/bin/node \
  "$HOME/.local/bin/node" \
  "$HOME/.hermes/node/bin/node"
do
  if [ -n "$candidate" ] && [ -x "$candidate" ]; then
    NODE="$candidate"
    break
  fi
done
if [ -z "$NODE" ]; then
  echo "Node.js 18+ was not found. Install Node, or set NODE_BINARY." >&2
  exit 1
fi
exec "$NODE" "$DIR/index.mjs" "$@"
