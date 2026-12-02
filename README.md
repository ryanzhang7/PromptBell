# PromptBell

[中文文档](README.zh-CN.md)

> **Native macOS SwiftUI menu bar scheduler for AI coding agents** — wake up **Codex**, **Claude Code**, **Gemini CLI**, and custom CLIs after 5-hour usage limits reset or on daily/weekly schedules. **No Accessibility hacks. Works while your screen is locked. Zero external dependencies.**

---

## Why PromptBell?

If you run overnight or multi-hour coding workflows on ChatGPT Plus/Pro (Codex) or Claude Code, hitting the rolling **5-hour usage limit** stops your session cold at 2 AM. Existing workarounds usually suffer from one of two issues:

1. **GUI keystroke automation** requires macOS Accessibility permissions, steals window focus, and **breaks the moment your Mac locks its screen**.
2. **Naive `codex exec resume` scripts** collide with ChatGPT/Codex desktop app writer locks (`already has an active writer`).

**PromptBell** solves this cleanly using native, documented mechanisms:

| Feature | PromptBell | GUI Typing Tools | Shell Cron Scripts |
|---|:---:|:---:|:---:|
| Zero Accessibility permission needed | ✅ | ❌ | ✅ |
| Works while macOS screen is locked | ✅ | ❌ | ✅ |
| Delivers directly into open Codex Desktop threads (`codex queue`) | ✅ | Fragile | Manual |
| Multi-agent: Codex + Claude Code + Gemini CLI + Custom CLI | ✅ | Partial | Manual |
| Auto-detects usage limit reset time (1-click `Reset + 3m`) | ✅ | Manual countdown | ❌ |
| Local read-only Quota & Usage Telemetry (Codex 5h/7d remaining %, Claude/Gemini/Antigravity local logs) | ✅ | ❌ | ❌ |
| Auto-launch Codex Desktop & activate target windows before live delivery | ✅ | ❌ | ❌ |
| Auto backoff retry if limit lifts slightly late (`+2m → +5m → +10m`) | ✅ | ❌ | ❌ |
| Multi-window tasks with independent multi-thousand-char Markdown prompts & 1-click Snooze | ✅ | Single text box | Hard to escape |
| Native macOS `launchd` (runs even if menu bar app is quit; upgrade-safe signing) | ✅ | App must stay open | ✅ |
| Native bilingual UI (English / 简体中文) & zero 3rd-party dependencies | ✅ | Varies | ❌ |

---

## Supported Providers

- **OpenAI Codex (Desktop & CLI)**
  - Read-only discovery from `~/.codex/state_5.sqlite` + active desktop lock detection (`~/.codex/thread-writer-locks`).
  - Automatic reset-time parsing from `~/.codex/logs_2.sqlite` (`idx_logs_ts` indexed query).
  - Auto-launches Codex/ChatGPT Desktop if closed (safely clearing dead singleton locks), waits for `app-server` readiness, activates target threads via `codex://threads/<id>`, and delivers via `codex queue --thread <UUID> --message <TEXT>` with 8s verification (plus optional CLI fallback).
  - Read-only local Quota Telemetry: parses official 5h & 7d remaining percentages and reset timestamps from `~/.codex/sessions/**/*.jsonl` + 7-day activity trends.
- **Claude Code (`claude`)**
  - Read-only discovery from `~/.claude/projects/*/*.jsonl` with token-size estimation and reset-time detection.
  - Delivers via `claude --resume <id> -p <prompt> --permission-mode <mode>` (or starts new scheduled tasks with explicit user-chosen permission mode).
- **Gemini CLI (`gemini`) & Antigravity Local Telemetry**
  - Read-only discovery from `~/.gemini/tmp/*/.project_root` & `chats/session-*.jsonl`, plus read-only local token/turn aggregation from Antigravity's public conversation transcripts (`~/.gemini/antigravity/brain/*/.system_generated/logs/transcript.jsonl`).
  - Delivers via `gemini --resume <id> -p <prompt> --approval-mode <mode>` or new tasks.
- **Custom CLI Command**
  - Plug in **OpenCode**, **Cursor Agent**, **Kimi**, **Grok**, or any local script using safe env-backed placeholders: `{prompt_file}`, `{cwd}`, `{session_id}`.
- **Note on Antigravity**: Antigravity currently has built-in `/schedule` inside its own sessions and does not expose a public standalone external CLI for injecting messages into existing GUI conversations. PromptBell follows a strict *no undocumented private IPC probing / no fragile UI hacks* policy and will add an official provider once a public CLI exists.

---

## Quick Start

### Option 1: Download Prebuilt App (macOS 14+, Apple Silicon)

Grab the latest `.dmg` or `.zip` from [GitHub Releases](https://github.com/ryanzhang7/PromptBell/releases), drag `PromptBell.app` into `/Applications`, and launch it.

> - **First launch (unnotarized ad-hoc build)**: Right-click → **Open**, or run `xattr -dr com.apple.quarantine /Applications/PromptBell.app` in Terminal if macOS Gatekeeper blocks it.
> - **Architecture**: Prebuilt `.dmg`/`.zip` releases are compiled for **Apple Silicon (`arm64`, M1/M2/M3/M4)**. If you are on an **Intel Mac (`x86_64`)**, please build from source using Option 2 below.

### Option 2: Build from Source (Zero Dependencies)

Requires macOS 14+ and Xcode Command Line Tools (Swift 5.9+):

```zsh
git clone https://github.com/ryanzhang7/PromptBell.git
cd PromptBell
chmod +x build.sh
./build.sh            # add --dmg --zip to also package installers
open build/PromptBell.app
```

---

## Headless CLI (`promptbell-runner`)

Every `PromptBell.app` bundles an independent headless binary used by `launchd` (also usable directly from Terminal):

```zsh
RUNNER="/Applications/PromptBell.app/Contents/MacOS/promptbell-runner"

# Inspect detected providers, binaries, and session counts
"$RUNNER" preflight

# List discovered sessions across Codex, Claude Code, and Gemini CLI
"$RUNNER" sessions

# Check detected usage limit reset times
"$RUNNER" limits

# Read local quota & 7-day usage telemetry across providers
"$RUNNER" quota

# List scheduled tasks & recent run history
"$RUNNER" list

# Trigger a task immediately
"$RUNNER" run <task-uuid> --manual
```

---

## Reliability & Safety Design

- **Read-Only Inspection**: PromptBell opens Codex SQLite databases strictly with `SQLITE_OPEN_READONLY` and never mutates agent internal databases directly.
- **Auto Backoff Retry**: If a scheduled run fires 1 minute before the server actually lifts the cap, PromptBell detects the still-limited signal and schedules automatic retries at `+2m → +5m → +10m`.
- **Sleep Catch-up Window**: Configurable catch-up limit (default 6h) prevents stale one-time prompts from firing days later if your laptop was closed.
- **Idle Sleep Prevention**: Uses native IOKit `IOPMAssertion` while an upcoming task is within 24h (automatically released when empty). *(Do not close the MacBook lid; macOS lid-close sleep pauses `launchd`.)*
- **Local & Transparent**: All data and logs live in `~/Library/Application Support/PromptBell/`; schedules live in `~/Library/LaunchAgents/io.promptbell.*.plist`. Zero telemetry, zero cloud accounts.
- **Compliance**: PromptBell never bypasses rate limits, quotas, or authentication—it simply waits for your legitimate reset window and resumes your own workflow.

---

## License

[MIT License](LICENSE)
