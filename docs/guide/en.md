# X Island 3.2.0 user manual

[Home](../../README.md) · [简体中文](zh.md) · [Client directory](../../README.md#client-directory) · [Implementation](components.md)

For a first task, follow the first two sections. If you already see tasks, jump to [replies](#reply) or [reviewing a request](#decide). The interface examples below use synthetic data.

[Installation](#install) · [Connections](#connect) · [Tasks](#island) · [Replies](#reply) · [Approvals](#decide) · [Maps](#map) · [Display](#appearance) · [Integration](#links) · [Alerts](#alerts) · [History](#records) · [Keyboard](#keys) · [Privacy](#privacy) · [Troubleshooting](#trouble)

<a id="install"></a>

## 1. Install, update and roll back

Use the official DMG on Apple Silicon with macOS 14 or later. See [platform scope](components.md#platforms) for separate clients and previews.

1. Download `XIsland-3.2.0.dmg` from [this release](https://github.com/Meteorkid/XIsland/releases/tag/v3.2.0). Check the file before opening it.
   ```bash
   shasum -a 256 "$HOME/Downloads/XIsland-3.2.0.dmg"
   ```
2. Compare every character with the [published checksum](../releases/3.2.0.md#checksums). Stop on a mismatch. Drag **X Island.app** to Applications and open it there. Close the mounted image.
3. Releases since 2.5.1 use the same dedicated self-signed certificate. Apple has not notarized this build. If macOS blocks a verified download you trust, go to **System Settings → Privacy & Security → Open Anyway** for this app. Check for multiple copies if permissions keep recurring.
4. Use the menu bar icon to open Settings. Check the version in About. Initial activation requires a network connection. Previously activated devices use their existing authorization.

### Update inside the app

1. Select **Check for Updates** in the menu bar or open **Settings → About**. Review the installed version, latest version and last check. Automatic checks never start an installation on their own.
2. If an update is offered, finish or copy unsent reply drafts. Click **Update to … & Restart** once. X Island downloads the files, checks the signed manifest and DMG, saves history and requests a restart after replacement. Check the version in About when it reopens.
3. If you are running 3.0.0, its existing confirmation flow still applies for this upgrade. The one-click action is available starting with 3.0.1. Use the official download above if the older checker cannot connect.

**If an update stops**, reconnect and check again. A retryable GitHub DMG download failure triggers one attempt through the official website. The signature files still come from GitHub. Resolve any missing signatures, mismatches or history errors first. If another installer changed the copy on disk, reopen the installed app. If the current volume is read-only, move the app to a writable Applications folder first.

**Other methods.** Homebrew users can run `brew upgrade --cask meteorkid/tap/x-island`. With an authenticated GitHub CLI and the standard install location, `~/.xisland/bin/xisland upgrade` is another option. Use one method at a time.

Before downgrading, export important history, retain the old app and back up local data you need. Verify the original download for the version you intend to restore. Quit the app before switching versions. Check storage compatibility before opening an older build. The [history archive](../history-archive.md) is a portable reference, with no guarantee of direct import. Avoid resetting permissions or deleting a store to troubleshoot an update.

<a id="connect"></a>

## 2. Connect one client, then add more

Go to **Settings → Agents → App connections and authorization → Review connections**. Startup and setup actions can prepare supported configuration for enabled clients. Click **Health check** at the bottom. The **Connection health** window inspects what is present without changing it.

1. Match the client to its profile. CLI, desktop and editor installations may use different directories. Check `CODEX_HOME` or `CLAUDE_CONFIG_DIR` in particular. A Finder-launched app can see a different environment from a shell.
2. For hooks, prepare the commands and inspect them in the client. For WorkBuddy, import and enable the observer plugin. For Doubao Work, add a local STDIO connector. For Muse desktop, opt into file reporting and have a task write a report in the selected directory.
3. When available, bulk setup prepares multiple clients. Review each app's own trust prompt. Approval graph MCP registration has a separate consent dialog with paths and arguments.
4. Start a new conversation in the original client. Ask it to reply only with `XI-OK-01` without using tools. Confirm the client, folder, task text and outcome on the island. Real requests can incur charges.
5. Repeat with unique markers for other clients. If using [agent-assisted setup](../compatibility/llm-setup-prompts.md), keep intentional customizations and third-party commands.

<img src="../../Assets/screenshots/3.0-en-health-dark.png" width="540" alt="Connection health with pending, mismatched and verified examples">

| Health result | What it means and what to try |
| --- | --- |
| Bridge unavailable | Check the running app and the executable at `~/.xisland/bin/di-bridge`. A config file can outlive the executable. |
| Cannot inspect | Keep the original file. Check the profile, format and permissions. Retry in the same environment. |
| Preview | Compare existing and proposed X Island commands. A separate count shows retained commands. Check whether you intentionally reduced the set. |
| Multiple observers or missing socket | Inspect WorkBuddy marketplace registration, explicit plugin loading and old destinations. Verify a good observer before disabling a duplicate. |
| Authorization pending | Review commands inside the original client. In compatible Codex CLI versions use `/hooks`. |
| Waiting for tasks or MCP | Send a new task for the former. Check the optional server for the latter. Doubao Work needs an actual `xisland_activity` report. |
| Connected | The required evidence reached this route. See the [matrix](../compatibility/client-capabilities.md) for supported decisions and follow-ups. |

**Review** locates the affected client, **Guide** opens its instructions, and **Check again** takes a new reading. The check cannot sign you into an account or decide which plugin to delete.

<a id="island"></a>

## 3. Identify and navigate tasks

**Collapsed island.** The mascot shape identifies a client. Color helps distinguish conversations, while expressions and indicators show progress, waiting or unread completion. Colors can repeat. Use Display to open the legend, select a style, or show one to five recent tasks. The default is three. Counts, usage and ticker text have separate controls.

**Expanded panel.** Click the island. You can also enable hover or scroll-down expansion. Pending interactions appear first. Group other cards by agent, workspace, state or date. Open the filter or press ⌘F to search. Clear filters to return. The active window controls which cards appear. Older records remain searchable while retained.

**Cards and details.** Depending on the client, a card can show the task, latest response, tool, elapsed time and child sessions. Open details to inspect messages and results. Expand a child to find the responsible agent. Use the activity log for a chronological view of calls. A status-only source can leave some fields empty.

**Return to the client.** Click the title. The app prefers a session link, terminal identifier, TTY or another unique target. tmux also requires the right pane. The [VS Code extension](../../Sources/XIslandVSCode/README.md) can target integrated terminals. If several candidates match, choose manually. Opening the list alone keeps completed tasks unread. Opening details or deliberately navigating to the task acknowledges it.

<a id="reply"></a>

## 4. Continue a conversation

<img src="../../Assets/screenshots/3.0-direct.png" width="405" alt="A targeted reply with a thread suffix and Send button">

Go to **Settings → General → Behavior → Quick replies**. Turn off automatic presentation if you prefer to click Reply on eligible cards. If you want the composer on completion, also check task and completion alerts. Opening a notification leaves keyboard focus where it was.

1. Verify the client, title and last six characters of the X Island ID. Hover for the full value. WorkBuddy uses an encoded ID here, so its native suffix can differ. Child tasks and pending decisions have separate controls.
2. Click the editor or fill the draft with one of three editable phrases. Shift-Return starts a new line. Return performs the labeled action, after text composition is finished. Use plain text up to 16 KiB.
3. **Send** uses the original client and can incur usage. **Copy & open** copies text and requests navigation. **Copy** puts text on the clipboard. For either copy action, paste and submit yourself.
4. Wait for a receipt. The meaning depends on the client. Check the original conversation for execution and any further approvals. If a receipt is missing, check the original thread before acknowledging and deciding whether to retry. The app keeps the draft and does not automatically resend it.

| Direct route | Conditions |
| --- | --- |
| Codex | The local CLI can restore the exact thread. Its project, latest turn and idle state must match. |
| Claude Code | The same profile can resume the session. The app checks its identifier, message UUID and echoed input. |
| WorkBuddy | The primary task finished normally. The bundled CLI and Node can be found and the project, session and final turn agree. |
| OpenCode | The current plugin instance offers a one-use reply channel for about four minutes and rechecks the session. |
| Cursor / Grok Build Agents Window | The experimental switch is off by default. An eligible stop waits up to 18 seconds. A matching `beforeSubmitPrompt` event shows the follow-up reached pre-submission. Later rules can still block it. |

<img src="../../Assets/screenshots/3.0-cursor.png" width="355" alt="The experimental Cursor reply with its 18-second countdown">

Drafts live in memory per session. You can switch targets or close the editor and come back during the same run. Clearing the session or quitting discards that assurance. Recheck the target after a timeout or a new turn. Return will not silently change to a clipboard action after expiry. See [reply details and evidence](../compatibility/quick-reply.md).

<a id="decide"></a>

## 5. Review requests, questions and plans

| Component | Inspect | Action |
| --- | --- | --- |
| Permission card | Client, working directory, tool, arguments and paths | Approve a known operation, deny it, give a reason or return to the client where offered. |
| File preview | Proposed changes and affected range | Read the inline diff for supported Claude Code edits. Check the original file when context is incomplete. |
| Input edits and session rules | Revised command or JSON and scope | Eligible Claude Code requests can be edited before approval, denied with interruption, or allowed for one exact wildcard-free Bash command in this session. |
| Questions | Options, required answers and custom input | Choose, type or review multiple selections before submitting. Observation-only routes require an answer in the client. |
| Plan review | Goal, steps and affected files | Accept the plan or send feedback. A later permission request needs its own decision. |

Each pending item has its own request identity. Once the client has resolved it or the turn ends, leave the old card alone. Cursor supports denial or native handling. Automatic mode is off by default. It can allow operations, accept plans and choose a first answer for single-choice questions. Keep manual review for unfamiliar or sensitive work.

<a id="map"></a>

## 6. Read an approval map

<img src="../../Assets/screenshots/3.0-map-expanded.png" width="415" alt="Change counts, scope, plan and the pending request in the context map">

Toggle the map under **General → Behavior**. Expand its one-line summary. The pending request opens first. Expand task, plan or changes for the corresponding goal, headings and paths. Filter with the green create, orange modify or red delete counts. The reason or scope comes from a plan or request description when available. Missing tool reports can leave gaps. Check the full request before deciding.

- **Annotations** prepare a question or instruction for a node and request navigation. Review and send it yourself.
- **Previous turn** compares saved maps for this conversation. A first turn may have no baseline. Compare the actual files separately.
- **Optional MCP** lets an agent propose tasks and steps. Review client, command and path before registration. Keeping or withdrawing a proposed node affects the graph only. It cannot undo file changes. See [approval graph MCP](../compatibility/approval-graph-mcp.md).

<a id="appearance"></a>

## 7. General, Permissions and Display

| Location | Controls | How to tell it worked |
| --- | --- | --- |
| General | Language, login launch and Spaces | Check the menu bar item and island position with one copy running. |
| General → Behavior | Task alerts, collapse delay, fullscreen, idle visibility and smart suppression | A zero delay begins collapse when the pointer leaves both surfaces. Turn the switch off to disable it. Re-entry cancels the timer. Pending interactions remain available. |
| Permissions | Check the running copy and open macOS settings as needed | Some window matching uses [Accessibility](../accessibility-permission.md). Native replies do not simulate typing. Updates do not actively reset permissions. |
| Display → Appearance and sizing | Theme, icon style, collapsed dimensions, panel width of 320–600 points and content limit of 320–700 | The header, insets, transparent frame and separate activity log can add to the window height. |
| Display → Cards | Timestamps, compact badges, recap-only mode and active window | Keep a short list for scanning, then open details for the full result. |
| Display → Interaction | Hover, scrolling, reduced motion, animation intensity, symbol effects and haptics | Hover expansion starts off. Reduce motion if the spring effect is distracting. |
| Display → Collapsed modules | Icons, recent task count, session count, usage and ticker text and speed | Hide a module without losing the underlying session. Use the mascot legend to identify states. |
| Display → Summaries | Optional model summaries, provider, model, credentials and local Ollama settings | Remote summaries send selected material to that provider. Leave disabled for sensitive work or check a local Ollama model first. |

Changing width reflows text. Short lists fit the cards and composer. Long lists scroll internally. A first opening can use an estimate until content is measured. An unchanged ordinary list can reuse its last fitted height. Empty search results reserve space for recovery actions.

<a id="links"></a>

## 8. Integration, remote projects and devices

**X Nook.** Check installation, running state and protocol in Integration. Test the switch, then swipe horizontally with two fingers over a collapsed island and release. Adjust sensitivity and startup preference here. A short swipe springs back. A stopped, installed peer can be opened. The current island waits until the destination is visible before hiding. Check for duplicate installs and mismatched settings if the handoff fails.

**Editors and terminals.** The Agents pane separates editor discovery from task reporting. Terminal, iTerm2, WezTerm and Kitty need matching identifiers. Ghostty prefers TTY and falls back to a unique directory. Warp declines ambiguous panes and unaddressable tabs. Test with an identifiable new session while leaving the original open.

**SSH.** Under Agents, enter a label, host, port, user and optional identity file path. Click Test. A working login only confirms the connection. The remote machine also needs a compatible bridge, hooks and a tunnel. Verify the task source and marker. Stop dependent tasks before removing a server.

**Usage sources.** Enable individual providers under Agents and enter the matching credentials. Check the source, status and refresh time before using a value. A successful model list or rate-limit header does not establish a remaining balance. Use provider billing for definitive figures.

**iPhone and Apple Watch.** Broadcast in About starts off. When enabled, it can send session titles and project names to a nearby iPhone. The watch receives summaries via the phone. The remote-decision switch is independent. Keep it off for observation only. Use trusted networks. See [native companion status](../../ios/README.md). The [browser companion](../../companion-48h/README.md) is a separate preview with its own setup and validation.

<a id="alerts"></a>

## 9. Sound, notifications and automation

- **Sound** controls volume, event sounds and sound packs. Quiet hours can cross midnight. Mute rules can match clients, tools and paths. Test an enabled event outside those rules.
- **Task alerts** surface completion and decisions on the island. You can show an unread result and composer on completion. Check smart suppression and fullscreen settings if the island stays collapsed.
- **System notifications** need macOS consent. Approval actions have a separate switch and apply only to matching live requests. Open the full request when a notification lacks context.
- **Push & Webhook** supports Bark, ntfy, DingTalk, Feishu, WeCom, Slack, Telegram and Webhook. Review the destination and test with harmless text. You can restrict delivery to times when you are away. Redaction still leaves some project context. Push is informational.
- **Do Not Disturb** can silence folders, suppress child-session alerts, avoid interruptions while you interact and schedule follow-ups for unread items. Requests needing decisions have separate rules.
- **Session Lifecycle** can hide idle sessions and expire stale approvals when the client disappears. Hiding is separate from retention. Items needing a decision remain visible.
- **Keep Awake** offers off, while working and always. It prevents idle sleep only and pauses on low battery. The lid and shutdown controls still work.
- **Diagnostics** exports an archive of app information, settings, session status and recent logs. Inspect the redacted archive before sharing any files.

<a id="records"></a>

## 10. History, approvals, statistics and licensing

| Page | Use it for | Limits |
| --- | --- | --- |
| History | Search retained conversations, tools and saved maps, then export | Active visibility and history retention are separate. The default retention setting is 30 days. Export important data before changing it. |
| Export | Right-click a task card to export that session as JSON, Markdown or CSV. Use [versioned JSON](../history-archive.md) for all history. | Raw exports can include prompts, paths and results. Treat them as private. |
| Approvals | Filter decisions, check the previous-hash chain and export JSONL | Distinguish approval, denial, deferral, timeout and native handling. Payload digests cannot reconstruct original commands. |
| Statistics | Choose week, month or all time. Inspect session count, duration, cost, tokens, daily trends, agents and tools. | Coverage depends on retained history and client reporting. Use the provider statement for billing. |
| License | Review trial, device binding and expiry. Deactivate online before transferring a device if needed. | Seven-day trial, ¥12.9 one-time purchase, up to three devices. Background checks reuse the existing authorization. The signed offline lease lasts up to seven days. See [licensing](../software-licensing.md). |
| About | Version, updates, maintenance and companion switches | Retain the prior version and logs if installation fails. Use [recovery guidance](../history-recovery.md) for actual storage issues. |

<a id="keys"></a>

## 11. Panel shortcuts

Focus the island first. Editors and input methods handle their own text operations. Check the current request before using a decision shortcut.

| Keys | Action |
| --- | --- |
| ⌘F / ⌘O | Toggle search / activity log |
| ⌘[ / ⌘] | Navigate backward / forward through sessions |
| ⌘T | Toggle the theme |
| ⌘Y / ⌘N | Accept / decline the current permission or plan |
| ⌘1, ⌘2, ⌘3 | Choose a numbered answer. Single-choice answers can submit immediately. Multiple-choice answers toggle. |
| Return / Shift-Return | Perform the displayed reply action / insert a newline |
| Esc | Close the current detail or collapse, depending on focus and editing state |

<a id="privacy"></a>

## 12. Where the data goes

- **Local events.** The bridge uses `~/.xisland/di.sock`. The default history directory is `~/Library/Application Support/XIsland/`. Keep project material and entire stores out of issue reports.
- **Client accounts.** A direct reply can trigger a model call and further tool requests in the original client. Copy actions use the system clipboard. Each client's login and safety controls still apply.
- **Optional destinations.** Check summary providers, outbound channels, remote servers and device broadcasting independently. Turn off the corresponding feature or disconnect to stop a route. Activation and update checks have separate purposes.
- **Disconnecting.** Resolve pending requests, disable the source under Agents and review any plugin, connector or MCP entry in the original client. Revoke that specific grant if needed. Preserve unrelated configuration.

<a id="trouble"></a>

## 13. Troubleshooting

| Symptom | First step | Then check |
| --- | --- | --- |
| Empty after updating | Open the installed app, avoiding the DMG, duplicate builds and isolated profiles | Verify the active user, bridge location and socket. Run a new task before making any data changes. |
| Tasks but no maps | Check the map timestamp | Review map settings, grant and MCP loading. |
| WorkBuddy shows a task twice | Check the enabled observer count and old socket destinations | Resolve overlapping registrations in WorkBuddy. The update prevents new duplicates and leaves earlier history intact. |
| Same chat title in multiple windows | Verify the folder, ID suffix and latest turn | If uncertain, copy and choose the conversation manually. |
| Panel stays open | Look for pending decisions and active editing | Move outside both island and panel. A zero-second delay still allows the collapse animation. |
| A tool has no result | Check whether the integration reports tool completion | Confirm in the client. A start event alone cannot establish success. |
| An authorization prompt appears | Identify the app path, version and issuer of the dialog | Check macOS permissions, product activation and client hook trust independently. |

For [bug reports](https://github.com/Meteorkid/XIsland/issues), include app and client versions, route, minimal steps and a redacted screenshot. Never send credentials, activation codes or real conversations.
