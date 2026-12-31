English · [简体中文](README_zh.md)

<img src="Assets/app-icon.png" width="82" alt="X Island application icon">

# X Island

See which coding agents need you, review their proposed changes, and continue the right conversation from the top of your Mac screen. One compact panel follows tasks across terminals and editors. It can collapse when you move the pointer away.

**[Download 3.2.0](https://github.com/Meteorkid/XIsland/releases/download/v3.2.0/XIsland-3.2.0.dmg)** · [Release notes and SHA-256](docs/releases/3.2.0.md) · [User manual](docs/guide/en.md) · [Find your client](#client-directory) · [Website](https://www.imagentx.top/en/products/xisland) · [Community & remixes](https://www.imagentx.top/en/products/xisland/community)

**Apple Silicon · macOS 14 or later · 7-day trial**

The official build uses a persistent self-signed certificate and has not been notarized by Apple. Check the download source and checksum on first install. Meteorkid maintains this project. Its official channels are this repository and `imagentx.top`. Other projects using similar names, including `xisland.app`, are independent.

## Follow a task from start to finish

| Find the task | Review the request | Continue the conversation |
| --- | --- | --- |
| <img src="Assets/screenshots/3.0-two-tasks.png" width="280" alt="Two sessions with the reply composer just below the last card"> | <img src="Assets/screenshots/3.0-map-expanded.png" width="300" alt="Context map with file counts and the current request expanded"> | <img src="Assets/screenshots/3.0-direct.png" width="300" alt="Reply target, ID suffix and send action"> |
| Recognize the app and chat. Open a card for tools, subtasks and results. | Filter files by operation, read the plan and inspect the change before deciding. | Check the X Island session ID. Wait for a receipt, or copy the draft and finish in the original client. |

These native macOS examples use synthetic data and Chinese labels. The first image is from the isolated candidate, the others from component renders. See the [earlier workflow video](https://github.com/Meteorkid/XIsland/releases/download/v2.0.16/XIsland-AgentFlow-demo.mp4) for a moving example.

## First run

1. [Download the DMG](https://github.com/Meteorkid/XIsland/releases/latest), compare the checksum, then drag **X Island.app** into Applications. Open Settings from its menu bar item. Existing licenses carry over.
2. Go to **Settings → Agents → App connections and authorization → Review connections**. Choose a client. Use automatic setup when available, or follow the steps for its plugin or connector.
3. Review any trust prompt in the client itself. For example, use `/hooks` in a compatible [Codex CLI](docs/compatibility/codex-setup.md) to inspect X Island commands. Keep credentials in the client.
4. Start a new task such as “Reply only with XI-OK-01. Use no tools.” Open the matching card and check its title and last response. A real model request may consume account credits.
5. If the task is missing, run [Connection health](#connection-health). Task delivery and approval-map connectivity have separate indicators.

To use Homebrew, run the commands below. For an existing cask, replace `install` with `upgrade` on the second line.

```bash
brew tap meteorkid/tap
brew install --cask meteorkid/tap/x-island
```

[Official cask](https://github.com/Meteorkid/homebrew-tap/blob/main/Casks/x-island.rb) · [Install, update, permissions and rollback](docs/guide/en.md#install)

## Updating to 3.2.0

Choose **Check for Updates** in the menu bar or open **Settings → About**, then click **Update to 3.2.0 & Restart**. Starting with 3.2.0, X Island downloads and verifies updates in the background and offers optional idle auto-install. If your current copy cannot connect, [download the signed DMG](https://github.com/Meteorkid/XIsland/releases/download/v3.2.0/XIsland-3.2.0.dmg) and verify the [checksum](docs/releases/3.2.0.md#checksums). [Full changes](docs/releases/3.2.0.md) · [Update guide](docs/guide/en.md#install)

## What changed in 3.2.0

- **Unified auto-update switches**: Both macOS and Android Companion now provide **Check automatically** (on), **Download automatically** (on), and **Install automatically** (off, opt-in).
- **macOS background preparation & idle auto-install**: Verified DMGs are cached in `.readyToInstall` and reused without re-downloading; idle auto-install waits until there are no pending interactions, active sessions, drafts, or phone sessions.
- **Android in-app updater**: Adds a zero-dependency pure-Java RFC 8032 Ed25519 verifier, Wi-Fi-only auto-download, four-layer fail-closed checks, `PackageInstaller` (`USER_ACTION_NOT_REQUIRED` on API 31+ with ROM fallback), and a matching-keystore preview APK (`versionCode=7`) attached to this release.

[Full release notes and limits](docs/releases/3.2.0.md) · [Changelog](CHANGELOG.md) · [Companion guide](companion-48h/README.md)

## What changed in 3.0.0

- **Connection health** checks registered commands, unreadable configuration and duplicate WorkBuddy observers. Task activity has its own status.
- **Quick replies** now reach eligible WorkBuddy sessions. Cursor has an optional 18-second reply window, off by default. Drafts stay with their original sessions even when titles match.
- **Adaptive sizing** follows task count and text height. In an isolated two-task example the window shrank from 688 to 429 points, with a 12-point gap above the composer. Longer lists scroll.
- **Client support** adds a separate Grok terminal route, distinguishes shared Copilot hooks from legacy Local sessions, detects CLI-only Cursor installations and reconciles duplicated WorkBuddy prompts.

[Full release notes and limits](docs/releases/3.0.0.md) · [Changelog](CHANGELOG.md) · [Local client checks with fixed responses](docs/compatibility/offline-acceptance-2026-12-26.md)

## Connection health

At the bottom of the connections window, select **Health check** to open **Connection health**. This check is read-only. The example shows duplicate WorkBuddy observers, a TRAE command preview and pending Codex trust. Use **Review** to locate a client, then **Check again** after making a decision.

<img src="Assets/screenshots/3.0-en-health-dark.png" width="540" alt="Connection health, review actions and verified commands for five example clients">

| What you see | What to do |
| --- | --- |
| Commands verified, no task | Confirm the active profile, reload the client and start a fresh task with a unique phrase. |
| Waiting for tasks | The map connected first. Trigger a task. Doubao Work needs an actual `xisland_activity` call. |
| Waiting for MCP | A task arrived. Check the optional approval-map server and its consent if you want maps. |
| Command count or plugin mismatch | Check intentional edits, preserved third-party entries, client edition and the destination socket. |
| Copy or Copy & open only | Check the original conversation before pasting. If you sent a message and have no receipt, check there before retrying. |

## Feature guide

| Goal | Component | What to look for |
| --- | --- | --- |
| Monitor concurrent work | [Island and task cards](docs/guide/en.md#island) | Recent tasks, mascots, ticker, tools, subtasks, search, grouping and exact navigation |
| Continue a conversation | [Quick replies](docs/guide/en.md#reply) | Send vs. copy, phrases, receipts and drafts that still need confirmation |
| Make a decision | [Approvals, questions and plans](docs/guide/en.md#decide) | Inspect inputs and file previews, then use the actions the client exposes |
| Read the proposed change | [Context map and MCP](docs/guide/en.md#map) | Reason, scope, file filters, annotations, comparisons and proposed nodes |
| Adjust the panel | [General, Permissions and Display](docs/guide/en.md#appearance) | Collapse delay, sizing, themes, motion, haptics, summaries and macOS access |
| Connect another workspace | [Integration and remote sessions](docs/guide/en.md#links) | X Nook switching, SSH, usage sources and companion previews |
| Control interruptions | [Sound, notifications and automation](docs/guide/en.md#alerts) | Alert rules, push channels, reminders and sleep settings |
| Review previous work | [History, Approvals and Statistics](docs/guide/en.md#records) | Export, audit, retention, usage trends, diagnostics and license status |
| Explore the implementation | [Components and data flow](docs/guide/components.md) | Native app, bridge, protocol, updater, editor extension and companion boundaries |

## Client directory

There are **32 macOS routes** in 3.2.0. The table describes implemented capabilities. For observation-only routes, handle decisions in the original client. You can draft a reply for any route. Direct delivery depends on a current session, turn and transport. Each client name links to setup, trust, verification and recovery steps, mostly in Chinese.

[Capabilities and evidence](docs/compatibility/client-capabilities.md) · [Agent-assisted setup prompts](docs/compatibility/llm-setup-prompts.md) · [Reply requirements](docs/compatibility/quick-reply.md) · [Troubleshooting](docs/guide/en.md#trouble)

| Client and guide | Setup | Decision controls | Follow-up |
| --- | --- | --- | --- |
| [Claude Code CLI](docs/compatibility/claude-code-setup.md) | User hooks and custom profile | Permissions, edits, session rules, questions and plans | If verified |
| [Codex CLI / desktop core](docs/compatibility/codex-setup.md) | Profile-specific hook trust | Allow, deny with reason or defer | If verified |
| [Gemini CLI](docs/compatibility/gemini-cli-setup.md) | User settings.json | Observe | Copy |
| [Antigravity App / CLI / IDE](docs/compatibility/antigravity-setup.md) | Global hooks with call pairing | Observe | Copy |
| [Cursor CLI / IDE](docs/compatibility/cursor-setup.md) | User hooks, project scope varies | Deny or defer | Opt-in, 18 s |
| [Grok Terminal UI](docs/compatibility/grok-terminal-setup.md) | Separate terminal hooks | Observe | Copy |
| [TRAE CN / Global](docs/integrations/trae-hooks.md) | Six events per edition | Observe | Copy |
| [Doubao Work](docs/compatibility/doubao-work-setup.md) | Import local STDIO connector | Observe | Copy |
| [Muse desktop](docs/compatibility/muse-setup.md) | Opt-in local file reports, experimental | Observe | Copy |
| [OpenCode](docs/compatibility/opencode-setup.md) | Plugin in the active instance | Allow, deny and answer | Live channel |
| [Factory Droid](docs/compatibility/droid-setup.md) | Prefers .factory/hooks.json | Observe | Copy |
| [Qoder CLI / Qoder CN CLI](docs/compatibility/qoder-setup.md) | Separate global and CN profiles | Permissions, denial reason and plans | Copy |
| [VS Code Copilot Local](docs/compatibility/vscode-copilot-setup.md) | Legacy Local by editor edition | Observe | Copy |
| [CodeBuddy Code CLI](docs/compatibility/codebuddy-code-setup.md) | Ten user hook events | Observe | Copy |
| [WorkBuddy desktop / bundled CLI](docs/compatibility/workbuddy-setup.md) | Enable observer, bundled CLI for replies | Observe | If verified |
| [Qwen Code](docs/compatibility/qwen-setup.md) | User settings and plan events | Permissions, denial reason and plans | Copy |
| [Kimi Code CLI](docs/compatibility/kimi-setup.md) | Separate Node and Python paths | Observe | Copy |
| [DeepSeek-TUI / Codewhale](docs/compatibility/codewhale-setup.md) | Version-specific Codewhale hooks | Observe | Copy |
| [Kiro CLI V3](docs/compatibility/kiro-setup.md) | Export V3 observer config | Observe | Copy |
| [Amp](docs/compatibility/amp-setup.md) | TypeScript plugin | Observe | Copy |
| [Pi](docs/compatibility/pi-setup.md) | Extension with profile support | Observe | Copy |
| [Kilo Code CLI / VS Code](docs/compatibility/kilo-setup.md) | Dedicated plugin and session prefix | Observe | Copy |
| [Hermes Agent](docs/compatibility/hermes-setup.md) | Export and enable Python plugin | Observe | Copy |
| [Aider](docs/compatibility/aider-setup.md) | Explicit xisland-aider wrapper | Observe | Copy |
| [Devin CLI / Desktop](docs/compatibility/devin-setup.md) | Dedicated settings | Allow and deny | Copy |
| [Tabnine CLI](docs/compatibility/tabnine-setup.md) | Legacy CLI only, check version | Observe | Copy |
| [Sourcegraph Cody](docs/compatibility/cody-setup.md) | Explicit JSON-RPC stdio wrapper | Observe | Copy |
| [Cline VS Code](docs/compatibility/cline-setup.md) | User event scripts | Observe | Copy |
| [GitHub Copilot (VS Code / CLI)](docs/compatibility/copilot-cli-setup.md) | Personal hooks with COPILOT_HOME | Observe | Copy |
| [PearAI](docs/compatibility/pearai-setup.md) | Optional VS Code extension, off by default | Observe | Copy |
| [Zed external agents](docs/compatibility/zed-setup.md) | Explicit external ACP | Observe | Copy |
| [JetBrains AI Assistant external agents](docs/compatibility/jetbrains-ai-setup.md) | Explicit external ACP | Observe | Copy |

[GLM](docs/compatibility/glm-setup.md) is tracked through its host client. Grok Build's Agents Window uses a separate route from the terminal. See [historical routes](docs/compatibility/README.md) for Windsurf, Continue, Roo Code and Amazon Q. See [platform scope](docs/guide/components.md#platforms) for Windows, browser, phone and watch work.

## Local data and source builds

Routine events travel through the local bridge and Unix socket. Review [data flow and opt-outs](docs/guide/en.md#privacy) before enabling remote summaries, push, SSH or device broadcasting. The bundled `xisland upgrade` command requires an authenticated GitHub CLI and the standard app location. You can also check for updates in About.

On macOS 14 or later, use Xcode 16+ with the Swift 6 toolchain. Run these commands at the repository root. Distribution also needs the product licensing public key, update signing key and pinned code-signing identity. See [build and test notes](docs/guide/components.md#build).

```bash
scratch="$(mktemp -d)"
swift build --scratch-path "$scratch"
swift test --scratch-path "$scratch"
bash Scripts/run-quality-gates.sh
```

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
