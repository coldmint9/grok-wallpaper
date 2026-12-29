#!/bin/bash
# Install the Grok Wallpaper Cursor / Grok Bot plugin on this Mac.
# Usage:
#   bash plugin/install-plugin.sh
#   bash plugin/install-plugin.sh --register-mcp
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
if [ ! -f "$ROOT/plugin/commands/customize-character.md" ]; then
  echo "Missing required command: $ROOT/plugin/commands/customize-character.md" >&2
  exit 1
fi
REGISTER=0
for arg in "$@"; do
  case "$arg" in
    --register-mcp) REGISTER=1 ;;
    -h|--help)
      echo "Usage: bash plugin/install-plugin.sh [--register-mcp]"
      exit 0
      ;;
    *)
      echo "Unknown argument: $arg" >&2
      exit 2
      ;;
  esac
done

copy_dir() {
  local src="$1" dest="$2"
  mkdir -p "$dest"
  rm -rf "$dest/$(basename "$src")"
  cp -R "$src" "$dest/"
}

copy_commands() {
  local dest="$1"
  mkdir -p "$dest"
  cp "$ROOT/plugin/commands/"*.md "$dest/"
  cp "$ROOT/plugin/commands/customize-character.md" "$dest/customize-character.md"
}

echo "Plugin root: $ROOT"

mkdir -p "$HOME/.cursor/skills" "$HOME/.cursor/commands"
copy_dir "$ROOT/plugin/skills/create-wallpaper-pack" "$HOME/.cursor/skills"
copy_dir "$ROOT/plugin/skills/create-pet-pack" "$HOME/.cursor/skills"
copy_commands "$HOME/.cursor/commands"
mkdir -p "$ROOT/.cursor/commands"
cp "$ROOT/plugin/commands/"*.md "$ROOT/.cursor/commands/"

mkdir -p "$HOME/.cursor/plugins/local/grok-wallpaper"
# Keep a local plugin copy Cursor can discover, without duplicating git history or build output.
rsync -a --delete \
  --exclude '.git' --exclude '.build' --exclude 'release' --exclude 'node_modules' \
  --exclude 'plugin/.venv' --exclude '.venv' \
  "$ROOT/" "$HOME/.cursor/plugins/local/grok-wallpaper/"

if [ -d "$HOME/.claude" ]; then
  mkdir -p "$HOME/.claude/skills" "$HOME/.claude/commands"
  copy_dir "$ROOT/plugin/skills/create-wallpaper-pack" "$HOME/.claude/skills"
  copy_dir "$ROOT/plugin/skills/create-pet-pack" "$HOME/.claude/skills"
  copy_commands "$HOME/.claude/commands"
  echo "Claude Code: skills and commands installed"
else
  echo "Claude Code: ~/.claude not found, skipped"
fi

if [ -d "$HOME/.codex" ]; then
  mkdir -p "$HOME/.codex/skills"
  copy_dir "$ROOT/plugin/skills/create-wallpaper-pack" "$HOME/.codex/skills"
  copy_dir "$ROOT/plugin/skills/create-pet-pack" "$HOME/.codex/skills"
  echo "Codex: skills installed"
else
  echo "Codex: ~/.codex not found, skipped"
fi

if [ -d "$HOME/.grok" ]; then
  mkdir -p "$HOME/.grok/skills"
  copy_dir "$ROOT/plugin/skills/create-wallpaper-pack" "$HOME/.grok/skills"
  copy_dir "$ROOT/plugin/skills/create-pet-pack" "$HOME/.grok/skills"
  echo "Grok: skills installed in ~/.grok/skills"
fi

chmod +x "$ROOT/plugin/mcp-server/start.sh" "$ROOT/plugin/scripts/matte-chroma.py" || true

VENV="$ROOT/plugin/.venv"
if [ ! -x "$VENV/bin/python" ]; then
  if command -v uv >/dev/null 2>&1; then
    uv venv "$VENV" >/dev/null
    uv pip install --python "$VENV/bin/python" numpy pillow scipy >/dev/null
  else
    python3 -m venv "$VENV"
    "$VENV/bin/python" -m pip install numpy pillow scipy >/dev/null
  fi
fi

status() {
  local label="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    echo "$label: ok"
  else
    echo "$label: missing"
  fi
}

echo "Cursor skills: $HOME/.cursor/skills/create-wallpaper-pack and create-pet-pack"
echo "Cursor commands: $HOME/.cursor/commands/customize-character.md, customize-wallpaper.md, customize-pet.md, wallpaper-control.md"
echo "Cursor local plugin: $HOME/.cursor/plugins/local/grok-wallpaper"

if command -v ffmpeg >/dev/null 2>&1 || [ -x /opt/homebrew/bin/ffmpeg ] || [ -x /usr/local/bin/ffmpeg ]; then
  echo "ffmpeg: ok"
elif [ -x "$HOME/Library/Application Support/bilibili/ffmpeg/ffmpeg" ]; then
  echo "ffmpeg: ok (found outside PATH)"
elif command -v swift >/dev/null 2>&1; then
  echo "ffmpeg: missing (macOS AVFoundation decoder will be used)"
else
  echo "ffmpeg: missing"
fi
status "python3" command -v python3
if [ -x "$VENV/bin/python" ] && "$VENV/bin/python" -c "import numpy, PIL, scipy" >/dev/null 2>&1; then
  echo "python packages: ok ($VENV)"
else
  echo "python packages: missing numpy/pillow/scipy"
fi
status "swift" command -v swift
if command -v node >/dev/null 2>&1 || [ -x /opt/homebrew/bin/node ] || [ -x /usr/local/bin/node ]; then
  echo "node: ok"
else
  echo "node: missing"
fi

START="$ROOT/plugin/mcp-server/start.sh"
MCP_SNIPPET=$(cat <<EOF
{
  "mcpServers": {
    "agent-live-wallpaper": {
      "command": "$START",
      "args": [],
      "env": { "AGENT_WALLPAPER_URL": "http://127.0.0.1:4789" }
    }
  }
}
EOF
)

merge_mcp() {
  local file="$1"
  mkdir -p "$(dirname "$file")"
  if [ -f "$file" ]; then
    cp "$file" "$file.bak"
    echo "Backup: $file.bak"
  fi
  python3 - "$file" "$START" <<'PY'
import json, sys
from pathlib import Path
path = Path(sys.argv[1])
start = sys.argv[2]
data = {}
if path.exists() and path.read_text().strip():
    data = json.loads(path.read_text())
if not isinstance(data, dict):
    raise SystemExit("MCP config is not a JSON object: " + str(path))
servers = data.setdefault("mcpServers", {})
if not isinstance(servers, dict):
    raise SystemExit("mcpServers is not an object: " + str(path))
servers["agent-live-wallpaper"] = {
    "command": start,
    "args": [],
    "env": {"AGENT_WALLPAPER_URL": "http://127.0.0.1:4789"},
}
path.write_text(json.dumps(data, indent=2) + "\n")
print("Registered MCP server in", path)
PY
}

if [ "$REGISTER" -eq 1 ]; then
  merge_mcp "$HOME/.cursor/mcp.json"
else
  echo "MCP is not registered. Re-run with --register-mcp, or merge this into ~/.cursor/mcp.json:"
  echo "$MCP_SNIPPET"
fi
