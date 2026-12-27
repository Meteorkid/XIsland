[中文](README_zh.md) | English

<p align="center">
  <img src="Assets/app-icon.png" width="128" alt="X Island">
</p>

<h1 align="center">X Island</h1>

<p align="center">
  A macOS Dynamic Island-style control tower for all your AI coding agents.<br>
  Monitor Claude Code, Cursor, Codex, OpenCode, Gemini CLI and more — from a single floating panel.
</p>

> Downloads · docs · updates: <https://www.imagentx.top/en/products/xisland> · Community & remixes: <https://www.imagentx.top/en/products/xisland/community>

> **Name note** — this project is not affiliated with any other app called X Island or XIsland, including `xisland.app`, which is a separate project by a different author. Official downloads come only from this repository's Releases and `imagentx.top`.

## Demo

<p align="center">
  <img src="Assets/demo.gif" width="560" alt="X Island Demo">
</p>

▶ **[Watch the 30-second product demo](https://github.com/Meteorkid/XIsland/releases/download/v2.0.16/XIsland-AgentFlow-demo.mp4)** · 1080p · 32s

| Collapsed (Notch) | Collapsed (External) | Expanded | Blocked |
|:---------:|:---------:|:--------:|:--------:|
| <img src="Assets/screenshots/notch-collapsed.png" width="220" alt="Notch Collapsed"> | <img src="Assets/screenshots/external-collapsed.png" width="220" alt="External Collapsed"> | <img src="Assets/screenshots/notch-expanded.png" width="220" alt="Expanded"> | <img src="Assets/screenshots/notch-question.png" width="220" alt="Blocked"> |

## What It Does

X Island sits at the top of your screen as a compact pill. When your AI agents are working, it shows their status at a glance. Hover to expand and see all active sessions with full details.

**Core features:**

- **Unified dashboard** — See all AI coding agents in one place, regardless of which terminal or IDE they run in
- **Real-time status** — Live status dots (blue = working, green = done, orange = needs input, red = error)
- **Native agent hooks** — Prepares hooks for detected, enabled clients that support automatic setup. Each client keeps its own enablement and trust controls
- **Permission approval** — Approve or deny file/command permissions directly from the island, no need to switch windows; Claude Code denials can include a short reason that the agent receives through `decision.message`, Claude Code permissions can be approved with an edited command or JSON input via `decision.updatedInput`, Claude Code can deny and stop the current turn via `decision.interrupt`, an exact wildcard-free Bash command can be allowed for the current Claude session only via `decision.updatedPermissions`, and Claude `Edit` / `Write` / `MultiEdit` / `NotebookEdit` requests show an inline read-only diff preview before approval
- **Approval context map** — Review the task, plan, file changes and reason before approval, with node annotations and round-to-round diffs
- **Approval audit ledger** — Local append-only JSONL records every allow/deny/defer/expiry/native-resolution decision with a SHA-256 chain; Claude `Stop` / `SubagentStop` also clears the matching native prompt with a `native_turn_ended` record; a global Approvals pane verifies the chain, filters recent decisions and exports the raw JSONL; payloads are hashed, not copied
- **Approval graph MCP** — Agents can propose local task/step nodes while the user keeps or discards each node; no command, file or approval authority is granted
- **Guided MCP setup** — One review prompt configures supported local clients, while each client's own trust decision remains separate
- **Question answering** — Answer agent questions from the island UI
- **Plan review** — Review and approve agent plans inline
- **Smart notifications** — 8-bit sound effects for session events (configurable per event)
- **Multi-session support** — Multiple conversations per agent, each tracked independently
- **[Quick replies](docs/compatibility/quick-reply.md)** — Follow up from a completion alert or session card. Codex, Claude Code and OpenCode support verified sessions. This unreleased build adds WorkBuddy and an opt-in Cursor reply window. Without a receipt, the draft stays available.
- **Window jumping** — Click a session to focus its exact terminal tab, IDE window, or chat. Terminal tabs are exact for iTerm2/Terminal/WezTerm/Kitty when the session reports an ID, for Ghostty by TTY when its AppleScript exposes it (otherwise a unique CWD), and for tmux by switching the client to the pane’s session/window, selecting the pane, then the outer tab. Warp uses its local pane database plus `Cmd+1…9`; it refuses ambiguous panes, multiple windows, or a tab without a dedicated shortcut rather than guessing. Claude Desktop Code/Cowork uses its local `local_*` session index and `claude://` link; Claude Code VS Code uses the official session link only for completed sessions (upstream does not yet focus an already-open busy tab), and VS Code integrated terminals use the 1.1.0+ companion extension to reveal the exact TTY. Other IDE windows use project-level routing, then a strict unique AX row/tab match; duplicate titles fail closed.
- **Horizontal dragging** — Drag the island left/right along the top edge
- **Session titles** — Shows first user prompt as title, workspace folder as subtitle
- **Multi-language** — Supports English, Chinese, Korean, Japanese, French
- **Quota tracking** — Check remaining balance for Kimi, DeepSeek, GLM APIs
- **External monitor support** — Island automatically follows mouse between displays
- **Streaming thought display** — Real-time animated thinking indicator during agent reasoning
- **Activity log** — Chronological feed of all tool calls across all sessions
- **Tool event details** — Test result parsing and lines-read statistics per tool call
- **SSH Remote Manager** — Connect and monitor remote servers directly from the island
- **Panel size customization** — Adjustable panel width and max height (320–600/700 px)
- **Quiet Hours** — Time-based automatic mute with cross-midnight window support
- **Right-click context menu** — Quick access to Mute, Preferences, Dismiss All, and Quit
- **Session Recap** — Completed sessions show a toggleable AI-generated summary
- **Custom mute rules** — Regex-based mute rules matching agent type, tool name, or working directory
- **Bypass/Auto mode** — Auto-approve all permissions, questions, and plan reviews
- **Subagent nesting** — Visual indentation and expand/collapse for child agent sessions
- **Editor extension bridge** — Native task/message observation for pinned Roo Code and experimental PearAI fork versions
- **Language switcher** — Manual language override in Preferences (auto-detect or pick from zh/en/ko/ja/fr)

**AI integration targets:**

The [capability matrix for 32 client routes](docs/compatibility/client-capabilities.md) covers the working source. Grok Terminal UI, shared Copilot support and the additional reply paths are unreleased. See the [offline checks](docs/compatibility/offline-acceptance-2026-12-26.md) and [2.5.2 release notes](docs/releases/2.5.2.md). The table also includes retired routes and GLM as a model source.

| Agent | Target integration route | Current status |
|---|---|---|
| Claude Code | User settings hooks | CLI 2.1.334 read a fixture, accepted a one-time approval and a denial with a reason, and resumed one of two sessions using fixed local responses |
| [Codex CLI / desktop core](docs/compatibility/codex-setup.md) | Native hooks.json | Both discovered 12 commands and resumed the correct local test thread. Approval round trips used fixtures. Native approval remains unverified |
| Gemini CLI (enterprise / paid API key) | Native settings hooks; ACP planned | Individual plans ended 2026-06-18; enterprise and paid-key contracts passed, client verification pending |
| Antigravity (App / CLI / IDE) | Named global hooks in `~/.gemini/config/hooks.json` | Five official events contract-tested; PreToolUse returns neutral allow only; real-client loading pending |
| [Cursor / Grok Build Agents Window](docs/compatibility/cursor-setup.md) | Native hooks | Standalone CLI detection. The opt-in reply window has protocol tests only |
| [Grok Terminal UI](docs/compatibility/grok-terminal-setup.md) | Separate terminal hooks | 14 events replayed. Native client checks pending |
| TRAE CN / International | Hooks per IDE edition ([setup guide](docs/integrations/trae-hooks.md)) | Project tool calls verified in CN 3.4.28. Version 2.4.0 prepares international profiles. Native verification pending. Solo requires separate checks. |
| [Muse for Mac](docs/compatibility/muse-setup.md) | Optional local task reports | Experimental in 2.4.3. Muse 16.1 detected and file monitor tested in isolation. Native report delivery still needs verification. Approve in Muse |
| Doubao Work | STDIO custom connector → MCP activity reporting ([guide](docs/compatibility/doubao-work-setup.md)) | Observation only; no native hooks, no approvals; real-client loading pending |
| OpenCode | Plugin and same-instance SDK | 1.19.3 exercised selected permissions and questions with a local mock model. Provider verification pending |
| Factory Droid | Native hooks.json or settings fallback | Contract tests passed; real client verification pending |
| [Qoder CLI / Qoder CN CLI](docs/compatibility/qoder-setup.md) | Per-edition settings hooks | Version 2.4.0 recognizes qodercn and its custom directory. Real clients pending. |
| [Hermes Agent](docs/compatibility/hermes-setup.md) | Export a local observer plugin | Enable it in Hermes. Approvals and questions stay there. Available in 2.4.0. Native loading pending. |
| [VS Code Copilot Local](docs/compatibility/vscode-copilot-setup.md) | Legacy Local hooks | Separate checks for Stable and Insiders. A bundled extension alone does not register legacy hooks |
| CodeBuddy Code | CLI native settings hooks | Ten observation events under contract tests. IDE verification pending |
| [WorkBuddy](docs/compatibility/workbuddy-setup.md) | Observer plugin | The 5.13.2 bundled CLI loaded the plugin, read a fixture and resumed the original conversation. Desktop tab sync remains unverified |
| Qwen Code | Native settings hooks | CLI 0.29.6 read a fixture file using a local model stub. Tool events matched. Permissions and compaction still need client testing |
| Kimi Code CLI | Separate TOML hooks for Node and Python | Node 2.1.1 was tested with a local mock model. Permission decisions stay in the client |
| DeepSeek-TUI／Codewhale | Codewhale 0.10.0 hooks; legacy releases separately | Pinned contracts passed; client and interactions pending |
| Kiro CLI / IDE | Explicit Kiro CLI 2.31.0 V3 observer export | Contracts passed; native client and IDE acceptance pending |
| Amp | Plugin API | Contract tests passed; real client verification pending |
| [Pi](docs/compatibility/pi-setup.md) | TypeScript extension | CLI 1.3.0 and bundled 0.58.0 read a fixture with fixed local responses |
| GLM models | Metadata via Claude Code, OpenCode, Cline and Pi | Model display, filtering and history contracts passed; provider acceptance pending |
| Aider | Explicit xisland-aider launcher and native notifications | Offline/PTY contracts passed; real client and full interactions pending |
| Windsurf (retired) | Former Cascade hooks | Renamed to Devin Desktop on 2026-06-02; sessions kept, use Devin Desktop for new setups |
| Devin Desktop / Devin CLI；cloud separately | Native hooks; cloud API separately | Renamed desktop app reuses the Windsurf bundle id; real-client loading pending |
| Amazon Q CLI (merged into Kiro) | Former qchat 1.19.7 wrapper observation | Rebranded to Kiro CLI on 2025-11-17; history only |
| Tabnine (Tricentis) | Legacy CLI JSON hooks | Acquired 2026-07-30; 6.x CLI is an OpenCode branch, auto-config covers the legacy CLI only |
| Cody (EOL 2027-01-31) | Explicit jsonrpc-stdio Agent observation | Enterprise-only until EOL; Amp is a separate company |
| Cline VS Code／SDK CLI | VS Code event files; SDK plugins separately | Extension contracts passed; standalone CLI/SDK and clients pending |
| Continue (retired) | Former time-limited cn serve observation | Acquired by Cursor in 2026-06; use Cursor, sessions kept |
| [GitHub Copilot (VS Code / CLI)](docs/compatibility/copilot-cli-setup.md) | Shared personal hooks | Bundled extension detection and duplicate delivery tests passed. Signed-in sessions pending |
| Roo Code (retired) | Former pinned 3.54.0 task API companion | Shut down 2026-05-15; use Cline or Kilo Code |
| Kilo Code CLI / VS Code | Native global plugin on the OpenCode core | Plugin source and adapter contracts passed; real CLI/extension load, permission status and full interaction pending |
| PearAI Agent／Continue fork | Experimental Roo-fork observer companion | Off by default; contracts passed, shipped host and other variants pending |
| Zed external and built-in agents | Explicit external ACP v1/v2 wrapper | External observation contracts passed; built-in AI and clients pending |
| JetBrains AI / Junie / external agents | Explicit external ACP v1/v2 wrapper | External observation contracts passed; built-in variants and clients pending |

## Install

### Option 1: Download DMG (Recommended)

1. Go to [Releases](https://github.com/Meteorkid/XIsland/releases) and download the latest `.dmg` file
2. Open the DMG and drag **X Island** to your Applications folder
3. Launch X Island

From 2.3.4 onward, releases also publish `XIsland-<version>.manifest.json` and `XIsland-<version>.manifest.sig`. The in-app updater verifies that Ed25519 signature before mounting the DMG; manual DMG installation remains available.

> **macOS Gatekeeper**
> Starting with 2.5.1, official builds use a dedicated self-signed certificate and are not notarized by Apple. Verify the SHA-256 in the [release notes](docs/releases/2.5.1.md). If macOS blocks a verified download you trust, use **System Settings → Privacy & Security → Open Anyway** for X Island.

### Accessibility for session navigation

Some window navigation features use macOS Accessibility. Open **Settings → Permissions** to check access for the running copy of X Island. [Quick replies](docs/compatibility/quick-reply.md) use client APIs or an explicit copy action. They require no Accessibility permission and never simulate keystrokes.

Updates no longer clear Accessibility access. When moving from a previous signing identity, macOS may require a one-time confirmation. See [Accessibility permission](docs/accessibility-permission.md).

### Install with Homebrew

On an Apple silicon Mac, use the [official tap](https://github.com/Meteorkid/homebrew-tap/blob/main/Casks/x-island.rb).

```bash
brew tap meteorkid/tap
brew install --cask meteorkid/tap/x-island
```

If Homebrew requests trust, review the cask before deciding whether to run `brew trust --cask meteorkid/tap/x-island`. To download and verify without installing, run `brew fetch --cask meteorkid/tap/x-island`.

### CLI Upgrade

X Island installs a companion CLI at `~/.xisland/bin/xisland`.

If that directory is in your `PATH`, you can upgrade directly from GitHub Releases with:

```bash
xisland upgrade
```

Requirements:
- `gh` must be installed and authenticated
- X Island must already be installed in `/Applications/X Island.app`

If `xisland` is not found, add this to your shell profile:

```bash
export PATH="$HOME/.xisland/bin:$PATH"
```

`bash Scripts/build.sh` will also print the right profile file for your current shell after installing the CLI.

### Option 2: Build from Source

**Prerequisites:** macOS 14.0+, Xcode 16+ (Swift 6 toolchain; Swift 5 language mode)

```bash
git clone https://github.com/Meteorkid/XIsland.git
cd xisland
bash Scripts/build.sh
open ".build/X Island.app"
```

### Agent Configuration

1. Open **Settings → Agent Configuration → App connections and authorization → Review connections**. Enable the client you want to connect and choose **Set up automatically** when offered.
2. Complete any client-side trust, enablement, or plugin import step shown for that client. Run a short task in the client to verify that X Island receives activity.
3. If a row is still pending, follow its next step and choose **Check again**. For Doubao Work, add the STDIO connector in the Doubao Work app. [Doubao Work setup](docs/compatibility/doubao-work-setup.md)

Supported hooks call the local bridge at `~/.xisland/bin/di-bridge`. The `xisland` CLI in the same directory provides in-place upgrades.

For client-specific setup, authorization, and troubleshooting, see [WorkBuddy](docs/compatibility/workbuddy-setup.md), [Codex](docs/compatibility/codex-setup.md), [Claude Code](docs/compatibility/claude-code-setup.md), and [Cursor](docs/compatibility/cursor-setup.md). See the [integration matrix](docs/compatibility/README.md#接入路线) for the other client guides and their verification scope.

To let an agent configure the integration for you, copy the matching block from the [LLM setup prompt library](docs/compatibility/llm-setup-prompts.md) into Claude Code, Codex, Cursor, or another agent with local terminal access. The client-side enable/trust confirmation still requires your approval.

## Architecture

```
┌─────────────────────────────────────────────────┐
│                  X Island App                    │
│                                                  │
│   NotchWindow (NSPanel)                          │
│   ├── CollapsedPillView (status dots)            │
│   └── Expanded View                              │
│       ├── SessionListView (session cards)        │
│       ├── PermissionApprovalView                 │
│       ├── QuestionAnswerView                     │
│       └── PlanReviewView                         │
│                                                  │
│   SessionManager ← Unix Socket ← di-bridge      │
│   AudioEngine (8-bit sound synthesis)            │
│   ZeroConfigManager (auto-configures agents)     │
└─────────────────────────────────────────────────┘

Agent hooks fire → di-bridge encodes message → socket → SessionManager
```

**Key components:**

- **`XIsland`** — Main app. SwiftUI views hosted in an `NSPanel` for the floating island UI
- **`DIBridge`** — Lightweight CLI binary invoked by agent hooks. Reads stdin JSON, encodes it as a `DIMessage`, sends via Unix socket
- **`DIShared`** — Shared protocol definitions (`DIMessage`, socket config)

## Project Structure

```
Sources/
├── DIShared/          # Shared protocol & socket config
│   └── Protocol.swift
├── DIBridge/          # Bridge CLI binary
│   └── DIBridge.swift
└── DynamicIsland/     # Main app
    ├── XIslandApp.swift
    ├── AppDelegate.swift
    ├── NotchWindow.swift
    ├── Models/
    │   ├── AgentSession.swift
    │   ├── AgentType.swift
    │   ├── ToolEvent.swift
    │   ├── MuteRule.swift
    │   └── QuotaInfo.swift
    ├── Managers/
    │   ├── SessionManager.swift
    │   ├── AudioEngine.swift
    │   ├── SocketServer.swift
    │   ├── ZeroConfigManager.swift
    │   ├── TerminalJumpManager.swift
    │   ├── UpdateManager.swift
    │   ├── AppUpdater.swift
    │   ├── L10n.swift
    │   ├── QuotaTracker.swift
    │   └── SSHRemoteManager.swift
    └── Views/
        ├── NotchContentView.swift
        ├── CollapsedPillView.swift
        ├── SessionListView.swift
        ├── ExpandedSessionView.swift
        ├── AgentActivityView.swift
        ├── PermissionApprovalView.swift
        ├── QuestionAnswerView.swift
        ├── PlanReviewView.swift
        └── PreferencesView.swift

Sources/XIslandUITestDriver/    # UI test driver & scenario runner
Tests/
├── TowerIslandTests/            # Swift XCTest suites
├── Fixtures/                    # Test fixture data
└── TestUtilities/               # Shared test helpers

Scripts/
├── build.sh           # Release build + .app bundle
├── test-all.sh        # Full test suite (Swift + CLI)
├── test.sh            # Integration test suite
├── package-dmg.sh     # DMG packaging
└── xisland            # CLI helper script
```

## Testing

The project includes both Swift XCTest and bash integration test suites:

```bash
# Swift tests (no running app required)
swift test

# Full bash integration test suite (requires app running)
bash Scripts/test-all.sh

# Run specific modules
bash Scripts/test.sh M1 M15 M17
```

Enforce this workflow locally with git hooks:

```bash
bash Scripts/install-git-hooks.sh
```

After installation, every `git commit` will run `bash Scripts/test-all.sh` automatically.

Test modules cover: message encoding, session lifecycle, agent identity, permission/question/plan flows, multi-session support, completion sound dedup, configurable linger, and more.

## Configuration

All settings are accessible from the X Island Settings panel:

| Setting | Default | Description |
|---------|---------|-------------|
| Language | Auto | Manual language override (Auto/zh/en/ko/ja/fr) |
| Bypass mode | Off | Auto-approve all permissions, questions, and plan reviews |
| Auto-collapse delay | 3s | How long the panel stays open after interaction |
| Completed session display | 2 min | How long completed sessions remain visible (10s–5min or Never) |
| Smart suppression | On | Don't auto-expand when agent terminal is focused |
| Panel width | 420px | Expanded panel width (320–600, step 20) |
| Panel max height | 480px | Max list height (320–700, step 20) |
| Sound enabled | On | Master sound toggle |
| Volume | 1.0 | Sound effect volume slider |
| Quiet Hours | Off | Time-based auto-mute with From/To time pickers |
| Mute Rules | None | Regex-based per-event mute rules |
| Sound effects | Per-event | Toggle individual sound effects on/off |

## How It Works

1. **Zero-config setup**: On launch, X Island scans for installed agents and injects lightweight hooks into their config files
2. **Hook → Bridge → Socket**: When an agent event fires (tool use, permission request, completion), the hook invokes `di-bridge` which sends a structured message over a Unix socket
3. **Real-time UI**: The main app receives messages via `SocketServer`, updates `SessionManager`, and the SwiftUI views react immediately
4. **Interactive responses**: For permissions and questions, the bridge process stays alive waiting for the user's response, then writes it back to stdout for the agent to consume

## Acknowledgments

X Island is maintained, refactored, and continuously evolved by Meteorkid, based on the open-source project Tower Island (https://github.com/g535879/TowerIsland).

Thanks to the original authors: guyubin, leeekyrie (Kunyang Lee), and greatbean/g535879.

The upstream project was last updated on 2026-04-16; this repository has been maintained by Meteorkid since 2026-05-15.

## Feedback

Found a bug? Have a feature request? Want to tell us something? [Open an issue](https://github.com/Meteorkid/XIsland/issues). I read every one.

## License

This project is **licensed by content type** — different parts carry different terms:

| Content | License | Notes |
|---|---|---|
| **Source code**<br>`Sources/`, `Scripts/`, `Tests/`, `Package.swift` | Source-Available, Non-Commercial | Read, run locally, study. Commercial use, copying, forking and redistribution prohibited. Formerly MIT; adjusted 2026-08 |
| **Visual assets**<br>`Assets/`, app icons, screenshots, demo videos | All Rights Reserved | **Not licensed with the source code.** Derivative works must redraw every asset |
| **Brand**<br>X Island / XIsland names and icons | All Rights Reserved | Derivatives must rename; similar names and icons prohibited |
| **Audio** | All Rights Reserved | Synthesized at runtime; may not be extracted as sound material |
| **Upstream**<br>`Sources/TowerIsland/` | MIT | Copyright the Tower Island authors; not covered by this license |

**In one line: the code is readable, the brand and visuals are not transferable.**

The official build offers a **7-day trial** and is a **¥12.9 one-time purchase** (lifetime license): enter the activation code inside the app, one code binds up to **3 devices** and can be deactivated to move to another device, and the signed offline lease lasts up to 7 days. When the trial or license expires the app locks its main features but keeps local data and the activation entry available. What the ¥12.9 pays for is activation of the official build plus support; it does not grant source-code, redistribution or commercial-use rights beyond the layered license above, and upstream MIT material remains MIT.

Full terms: [`LICENSE`](LICENSE) · Asset terms: [`Assets/LICENSE`](Assets/LICENSE) · Brand policy: [`TRADEMARK.md`](TRADEMARK.md)

Commercial licensing, custom development, infringement reports: meteor@stu.gpnu.edu.cn

