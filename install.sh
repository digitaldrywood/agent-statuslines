#!/usr/bin/env bash
# Install unified Digital Drywood statuslines for Claude Code, Codex CLI, and Antigravity CLI (agy).
# Usage:
#   ./install.sh              # installs all detected CLIs
#   ./install.sh --claude --codex --agy
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

DO_CLAUDE=false
DO_CODEX=false
DO_AGY=false

if [ $# -eq 0 ]; then
  [ -d "$HOME/.claude" ] && DO_CLAUDE=true
  [ -d "$HOME/.codex" ] && DO_CODEX=true
  [ -d "$HOME/.gemini/antigravity-cli" ] && DO_AGY=true
else
  for arg in "$@"; do
    case "$arg" in
      --all)    DO_CLAUDE=true; DO_CODEX=true; DO_AGY=true ;;
      --claude) DO_CLAUDE=true ;;
      --codex)  DO_CODEX=true ;;
      --agy)    DO_AGY=true ;;
      -h|--help)
        echo "Usage: $0 [--all | --claude | --codex | --agy]"
        exit 0
        ;;
      *) echo "Unknown flag: $arg" >&2; exit 1 ;;
    esac
  done
fi

if [ "$DO_CLAUDE" = true ]; then
  mkdir -p "$HOME/.claude"
  install -m 0755 "$SCRIPT_DIR/claude/statusline.sh" "$HOME/.claude/statusline.sh"
  echo "[ok] Installed ~/.claude/statusline.sh"
  echo "     Set in ~/.claude/settings.json:"
  echo '       "statusLine": { "type": "command", "command": "~/.claude/statusline.sh" }'
fi

if [ "$DO_CODEX" = true ]; then
  mkdir -p "$HOME/.codex"
  install -m 0755 "$SCRIPT_DIR/codex/statusline.py" "$HOME/.codex/statusline.py"
  echo "[ok] Installed ~/.codex/statusline.py"
  echo "     Add to ~/.codex/config.toml:"
  cat <<'EOF'
       [features]
       tui_extensions_statusline = true

       [mcp_servers.statusline]
       command = "python3"
       args = ["/Users/<you>/.codex/statusline.py"]

       [tui]
       status_line_provider = { server = "statusline", tool = "statusline" }
       status_line_use_colors = true
EOF
fi

if [ "$DO_AGY" = true ]; then
  mkdir -p "$HOME/.gemini/antigravity-cli"
  install -m 0755 "$SCRIPT_DIR/agy/statusline.sh" "$HOME/.gemini/antigravity-cli/statusline.sh"
  echo "[ok] Installed ~/.gemini/antigravity-cli/statusline.sh"
  echo "     Set in ~/.gemini/antigravity-cli/settings.json:"
  echo '       "statusLine": { "type": "command", "command": "~/.gemini/antigravity-cli/statusline.sh" }'
fi

echo ""
echo "Optional weather env vars (put in ~/.secrets and source from ~/.zshrc or ~/.bashrc):"
echo '  export OPENWEATHERMAP_API_KEY="your-key"'
echo '  export STATUSLINE_LAT="44.9483"'
echo '  export STATUSLINE_LON="-91.2974"'
echo '  export STATUSLINE_SHOW_COST="1"   # optional: show $X.XX session cost in Claude Code'
