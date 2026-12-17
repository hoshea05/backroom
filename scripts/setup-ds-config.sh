#!/bin/zsh
# Create ~/.claude-ds: a separate Claude Code config folder that talks to DeepSeek only.
# Your normal ~/.claude is not changed. Safe to re-run; existing files are kept.
# Key: store it once in the macOS Keychain:
#   security add-generic-password -s deepseek-api-key -a "$USER" -w
set -euo pipefail
CFG="${CLAUDE_DS_DIR:-$HOME/.claude-ds}"
mkdir -p "$CFG/bin"

if [[ ! -f "$CFG/bin/deepseek-key" ]]; then
  cat > "$CFG/bin/deepseek-key" <<'EOF'
#!/bin/sh
exec /usr/bin/security find-generic-password -s deepseek-api-key -w
EOF
  chmod 700 "$CFG/bin/deepseek-key"
fi

if [[ ! -f "$CFG/settings.json" ]]; then
  cat > "$CFG/settings.json" <<EOF
{
  "apiKeyHelper": "$CFG/bin/deepseek-key",
  "env": {
    "ANTHROPIC_BASE_URL": "https://api.deepseek.com/anthropic",
    "ANTHROPIC_MODEL": "deepseek-flash[1m]",
    "ANTHROPIC_DEFAULT_OPUS_MODEL": "deepseek-v4-pro",
    "ANTHROPIC_DEFAULT_SONNET_MODEL": "deepseek-flash[1m]",
    "ANTHROPIC_DEFAULT_HAIKU_MODEL": "deepseek-flash",
    "CLAUDE_CODE_SUBAGENT_MODEL": "deepseek-flash",
    "CLAUDE_CODE_AUTO_COMPACT_WINDOW": "786432",
    "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1",
    "DISABLE_TELEMETRY": "1",
    "DISABLE_ERROR_REPORTING": "1",
    "DISABLE_AUTOUPDATER": "1",
    "DISABLE_BUG_COMMAND": "1"
  },
  "effortLevel": "high",
  "attribution": { "commit": "", "pr": "" },
  "includeCoAuthoredBy": false
}
EOF
fi

if [[ ! -f "$CFG/CLAUDE.md" ]]; then
  cat > "$CFG/CLAUDE.md" <<'EOF'
# DS mode
You run inside Claude Code, but the model is DeepSeek (main: deepseek-flash; "opus" slot: deepseek-v4-pro).
- Read the project's CLAUDE.md and docs before changing anything; follow documented scripts step by step.
- Before git push, app uploads or any other outward action, show the exact command and wait for approval.
- deepseek-v4-pro cannot see images; use the default model for screenshots.
EOF
  # Reuse your normal global instructions, if any.
  [[ -f "$HOME/.claude/CLAUDE.md" ]] && printf '\n@%s\n' "$HOME/.claude/CLAUDE.md" >> "$CFG/CLAUDE.md"
fi

[[ -f "$CFG/blocked-paths.txt" ]] || echo "# One folder per line. Backroom and dsc never run inside these." > "$CFG/blocked-paths.txt"

# Optional: share subagents with your normal Claude Code setup.
[[ -d "$HOME/.claude/agents" && ! -e "$CFG/agents" ]] && ln -s "$HOME/.claude/agents" "$CFG/agents"

echo "Ready: $CFG"
"$CFG/bin/deepseek-key" >/dev/null 2>&1 && echo "DeepSeek key: found" || echo "DeepSeek key: missing (see top of this script)"
