# Create ~/.claude-ds on Windows: a separate Claude Code config folder that talks to DeepSeek only.
# Your normal ~/.claude is not changed. Safe to re-run; existing files are kept.
# The API key is added in the Backroom app (Settings -> Providers) and stored encrypted on this PC.
# Usage:  powershell -ExecutionPolicy Bypass -File scripts\setup-ds-config.ps1

$ErrorActionPreference = 'Stop'
$Cfg = if ($env:CLAUDE_DS_DIR) { $env:CLAUDE_DS_DIR } else { Join-Path $env:USERPROFILE '.claude-ds' }
$Utf8NoBom = New-Object System.Text.UTF8Encoding($false)
function Write-Text($Path, $Text) {
  [System.IO.File]::WriteAllText($Path, $Text, $Utf8NoBom)
}

New-Item -ItemType Directory -Force -Path (Join-Path $Cfg 'bin') | Out-Null

$settings = Join-Path $Cfg 'settings.json'
if (-not (Test-Path $settings)) {
  $json = @'
{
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
'@
  Write-Text $settings ($json + "`n")
}

$md = Join-Path $Cfg 'CLAUDE.md'
if (-not (Test-Path $md)) {
  $text = @'
# DS mode
You run inside Claude Code, but the model is DeepSeek (main: deepseek-flash; "opus" slot: deepseek-v4-pro).
- Read the project's CLAUDE.md and docs before changing anything; follow documented scripts step by step.
- Before git push, app uploads or any other outward action, show the exact command and wait for approval.
- deepseek-v4-pro cannot see images; use the default model for screenshots.
'@
  $globalMd = Join-Path $env:USERPROFILE '.claude\CLAUDE.md'
  if (Test-Path $globalMd) {
    $text = $text + "`n@" + $globalMd + "`n"
  }
  Write-Text $md $text
}

$blocked = Join-Path $Cfg 'blocked-paths.txt'
if (-not (Test-Path $blocked)) {
  Write-Text $blocked "# One folder per line. Backroom never runs inside these.`n"
}

Write-Host "Ready: $Cfg"
$claude = Get-Command claude -ErrorAction SilentlyContinue
if ($claude) {
  Write-Host "Claude Code: found ($($claude.Source))"
} elseif (Test-Path (Join-Path $env:USERPROFILE '.local\bin\claude.exe')) {
  Write-Host "Claude Code: found ($env:USERPROFILE\.local\bin\claude.exe)"
} else {
  Write-Host "Claude Code: not found. Install it first (irm https://claude.ai/install.ps1 | iex), then reopen Backroom."
}
