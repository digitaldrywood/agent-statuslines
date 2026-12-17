# Agent Statuslines (Claude Code · Codex CLI · Antigravity CLI)

One unified 2-line terminal cockpit across **Claude Code**, **Codex CLI** (via the new MCP `status_line_provider`), and **Antigravity CLI (`agy`)** — maintained by [Digital Drywood](https://digitaldrywood.com).

```text
🤖 Claude Opus 4.7  📂 ~/projects/my-app  ⚟ feat/my-branch ✓ (#42)  🔗 PR #692 ✓  👤 you@domain.com
🧠 28% (280k/1.0M)  🔥 94%  ⏳ 18% 5:30pm  ⑫  31% Dec 14  🌡 42°F
```

## What You Get Across All 3 CLIs

| Segment | Claude Code | Codex CLI (MCP) | Antigravity (`agy`) |
| --- | :---: | :---: | :---: |
| Model + reasoning effort | ✅ | ✅ | ✅ |
| Directory + Git branch / worktree (`⚟` vs `🌿`) + dirty (`*`/`✓`) | ✅ | ✅ | ✅ |
| Auto-detected issue (`#N`) + PR (`🔗 PR #N`) | ✅ | ✅ | ✅ |
| **Live PR CI check status (`✓` / `✗` / `⏳`)** | ✅ | ✅ | ✅ |
| **Clickable OSC-8 terminal links on PR & issue** | ✅ | — | ✅ |
| Context window `%` + token count (`280k/1.0M`) | ✅ | ✅ | ✅ |
| **Prompt cache hit ratio (`🔥 94%` / `🧊 cold`)** | ✅ | — | ✅ |
| 5-hour & weekly rate limits + local reset times | ✅ (native `stdin`) | ✅ | ✅ |
| Shared non-blocking `/tmp` PR + weather caches | ✅ | ✅ | ✅ |
| Active modes (thinking, plan, sandbox, subagents, fast) | ✅ | ✅ | ✅ |

## Quick Install

```bash
git clone https://github.com/digitaldrywood/agent-statuslines.git
cd agent-statuslines
./install.sh
```

Or install a specific CLI:

```bash
./install.sh --claude
./install.sh --codex
./install.sh --agy
```

### 1. Claude Code (`~/.claude/settings.json`)

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.claude/statusline.sh"
  }
}
```

### 2. Codex CLI (`~/.codex/config.toml`)

Uses Codex's MCP statusline provider (`v0.171.0+`):

```toml
[features]
tui_extensions_statusline = true

[mcp_servers.statusline]
command = "python3"
args = ["/absolute/path/to/home/.codex/statusline.py"]

[tui]
status_line_provider = { server = "statusline", tool = "statusline" }
status_line_use_colors = true
```

### 3. Antigravity CLI (`~/.gemini/antigravity-cli/settings.json`)

```json
{
  "statusLine": {
    "type": "command",
    "command": "~/.gemini/antigravity-cli/statusline.sh"
  }
}
```

## Optional Environment Variables

Keep secrets outside git (e.g. `~/.secrets` with `chmod 600`, sourced from `~/.zshrc` or `~/.bashrc`):

```bash
export OPENWEATHERMAP_API_KEY="your-openweathermap-key"
export STATUSLINE_LAT="44.9483"
export STATUSLINE_LON="-91.2974"
export STATUSLINE_SHOW_COST="1" # Optional: show session $X.XX in Claude Code
```

## Requirements

- `jq`, `git`
- `gh` (optional — enables live PR number, state, and CI check status)
- `python3` (for Codex CLI MCP provider)

## License

MIT — [Digital Drywood](https://digitaldrywood.com)
