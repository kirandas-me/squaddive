# Architecture

SquadDive is one native macOS app written in Swift (SwiftUI and AppKit), built as a single SwiftPM package in `app/`. There is
no server and no helper daemon: agents, tools, voice and the UI all run in the app process (one optional speech engine has a small process of its own), and everything it stores lives in
`~/.squaddive`.

The original design notes, with measurements and the history of decisions, are in [design/](design/), mainly
[06_NATIVE_AGENT_ARCHITECTURE.md](design/06_NATIVE_AGENT_ARCHITECTURE.md).

## The big picture

```
 you ──► command bar · voice · chat · dock · channels · webhooks · MCP
            │
            ▼
        CommandRouter ──► Crew (picks the agent) ──► AgentSession (one conversation)
                                                        │
                    ┌───────────────────────────────────┼─────────────────────────┐
                    ▼                                   ▼                         ▼
             Model clients                        Tools (hands)              Policy gate
       Anthropic Messages API (SSE)     shell · AX tree · AppleScript ·   deterministic allow /
       OpenAI Responses API             act (mouse+keys) · browser ·      ask / deny, then the
       chat completions (any other)     files · MCP · memory · tasks …    Seatbelt sandbox
       Codex app-server (ChatGPT plan)
                    │                                   │
                    └──────────────► UndoJournal · Audit · Spend · RunLedger ◄────────┘
```

1. **Input.** Every surface (command bar, push-to-talk, wake word, Live mode, the chat window, a dock drop, a channel
   message, a webhook, an MCP call) turns into a request for an agent. `CommandRouter` handles slash commands; `Crew.route`
   sends "Maya, …" to an agent the user named Maya, and everything else to the agent who leads the squad.
2. **The agent loop.** `AgentSession` streams the model's reply and starts each tool the moment its input is complete, so
   work begins before the model finishes writing. Results go back to the model until it stops. In goal mode an independent
   checker decides whether the goal is really done.
3. **Tools.** Each agent gets a tool set based on its capabilities: the shell, the accessibility tree, AppleScript, `act`
   (a run of mouse and keyboard steps), the browser, files, memory, tasks, MCP tools, the crew itself, and more.
4. **Safety.** Every tool call goes through `Policy` before it runs. Commands and scripts then run inside a Seatbelt sandbox.
5. **Bookkeeping.** File changes go to the undo journal, actions to the audit log, costs to the spend ledger, and in-progress
   runs to the run ledger so they can resume after a crash or reboot.

## How agents see and act

SquadDive prefers the cheapest, most exact way to do something and falls back only when it has to:

| Order | Hand | Speed | Where |
|---|---|---|---|
| 1 | Shell and files | ms | `Hands/Shell.swift`, `Agent/ToolsCLI.swift` |
| 2 | AppleScript / JXA, run in-process | ms | `Hands/ScriptRunner.swift` |
| 3 | Accessibility tree: read UI as text, act by element id | tens of ms | `Hands/AX.swift` |
| 4 | Menus and keyboard shortcuts | tens of ms | `Hands/AX.swift`, `Hands/Input.swift` |
| 5 | Browser APIs (tabs via AppleScript, pages via DevTools) | tens of ms | `Hands/Browser.swift`, `Hands/AgentBrowser.swift` |
| 6 | Screenshots plus mouse and keyboard | seconds | `Hands/Screen.swift`, `Hands/Act.swift` |

**Held windows** (`Hands/AppWindows.swift`, `Hands/HeldTabs.swift`) tie each agent to one window per app, by the window
server's id, and one tab per browser. Before every step `Act.ready` checks that the window is open and still shows the page
the agent last saw; coordinates follow a window that moved and are refused for one that was resized. An app has one keyboard,
so agents in different windows of it take turns, and it goes back to the window the user was in. Element numbers are never
reused, so one from an old snapshot can't name something new. A new message from the user lets go of everything held.

**Background hands** (`Hands/BackgroundHands.swift`) deliver events to a specific process and capture a specific window, so
an agent can work in a covered window or another Space without moving your pointer or taking focus. **Takeover**
(`Hands/Takeover.swift`) watches for your own mouse and keyboard and pauses an agent that is driving the screen.

## Agents and the squad

An agent is a folder in `~/.squaddive/agents/<id>/`: `SOUL.md` (identity and instructions), `MEMORY.md` (always in its prompt,
size-limited), dated logs, settings (model, voice, trust mode, capabilities) and an optional avatar. `Crew` loads them, owns
one `AgentSession` per conversation, and routes requests. `CrewLink` is a live board where agents working at the same time
see each other and message each other. `Background` runs temporary helpers in parallel.

What the user says to several agents, or about where they should go, is settled in code when the words are certain:

- `Voice/SquadSpeech.swift` is the grammar. It turns a sentence into commands (gather, take out, empty, open the chat, send, a
  shared request, parts for several agents) or into nothing, and then the message goes where it always went.
- `Crew/SquadHands.swift` carries the commands out through the dock, the basket and the drop box that the mouse uses. Live mode,
  push-to-talk, the wake word and the command bar all ask it before anything else. The lead agent's `squad` tool uses the same code for
  looser wording.
- `Crew/NamedTarget.swift` finds what "this" or "the Invoices folder" is: under the pointer, selected or in front; or by exact
  name in Finder, open windows and tabs, the standard folders, then Spotlight with a time limit. It never picks between two.
- `Hands/ScreenMoment.swift` is the screen as it was when the user spoke. The first "this" or "here" fixes the pointer and the
  target, even while they go on talking. The screen is read once, off the main thread, and shared by every agent that starts then.
- `Agent/SharedTalk.swift` remembers the last few things said to any agent (in memory, 8 at most, half an hour). Each run gets the
  ones its agent hasn't seen, in the part of the prompt that changes anyway, so the cached part stays the same.

Agents run on the main actor, so nothing slow may happen there: the screen is read, scripts run and chats are written to disk
elsewhere, and all agents of a provider share one connection.

## Safety

The guard rails are code, not prompts, and the model never decides whether its own action is allowed.

- **`Agent/Policy.swift`: the gate.** Every tool call is classified as *allow*, *ask* or *deny* before it runs.
  - *Deny* (every trust mode): reading credential stores (`security find-generic-password`, Keychain and browser cookie
    files), `sudo`, turning off system security (`csrutil`, `spctl`), and wiping the home folder or disks.
  - *Ask* (only for agents in ask-first mode): irreversible or outward actions such as sending, deleting, paying, submitting,
    or shell writes outside safe places. Shell commands are parsed: command substitutions, pipes into `xargs`, wrappers
    like `env` and `command`, and redirects are all checked, so a write can't hide inside a read-only-looking command.
    AppleScript and JXA ask unless every word in them is known to only look (`Agent/ScriptReads.swift`).
  - Everything else runs.
  - *Dry run* (`Agent/DryRun.swift`): only what is known to read runs. Every other call answers with what it would have done.
- **`Hands/OffLimits.swift`: left to the user.** Clicks and keys never go to the windows macOS shows for permission and
  password prompts, and text typed by an agent never goes into a password field. Only the vault fills those.
- **`Hands/PrivateApps.swift` and `Hands/Sight.swift`: private apps.** Every picture and recording goes through `Sight`, which
  names the apps that may appear, so a private app opened a moment ago is left out too. Tools, scripts and the sandbox refuse the
  same apps.
- **`Agent/SendOnce.swift`, `Hands/KeyboardGuard.swift` and `Agent/StillGuard.swift`: steps that go wrong.** Something that already
  went out isn't sent again after an interruption, typing stops when another window takes the keyboard, and an agent whose
  actions change nothing is told so and then stopped.
- **`Agent/Trust.swift`: approvals you can judge.** An approval card shows what an action will really do: the files a
  command would delete or overwrite, the diff of an edit, and where on screen a click lands.
- **`Hands/Sandbox.swift`: Seatbelt.** What agents write and run goes through `sandbox-exec`: shell commands, jobs, task checks,
  watches, waits, dashboard scripts, and AppleScript and JXA (`Hands/ScriptRunner.swift`). Child processes inherit it. The *guarded*
  level blocks reading and writing the Keychain, browser cookies, Messages, the Vault index and `~/.ssh` (also where it links
  to), and writing LaunchAgents. The *strict* level also confines writes to the working folder, temp and `~/.squaddive`, blocks
  the network, and stops scripts from controlling other apps. The protections come last in the profile, so nothing allowed before
  them counts. An approval doesn't change the level, and when a level can't be enforced nothing runs.
  - macOS refuses Apple events from a sandboxed program unless it is signed with `temporary-exception.apple-events`, so the app is
    (`scripts/SquadDive.entitlements`). It changes nothing for a program that isn't sandboxed.
  - Opening something from inside the sandbox would run it outside, so that is blocked, and so is scripting a terminal. The `open`
    tool opens apps, files and links instead, but no command files, and no apps from outside the Applications folders.
  - What SquadDive does itself for an agent (editing, opening, waiting on a file, undo copies) asks `Sandbox.holdsKeys` first.
  - Commands can't change what holds them: SquadDive's settings, `agent.json`, `SOUL.md`, `mcp.json` and the plugins folder are
    read-only to them, and undo doesn't put anything back there or in a login-items folder.
  - A connector program that an agent adds runs in that agent's sandbox (`sandbox` in `mcp.json`). A plugin an agent made itself
    can't bring one. Connectors the user adds aren't sandboxed.
  - AppleScript events to other apps are checked for paths into `~/.ssh` as they are sent. JXA has no such hook: only paths written
    out in the script are noticed.
- **`Agent/Vault.swift`: secrets without exposure.** Values live only in the Keychain. Agents fill them into fields or pass
  them to commands as `$VAULT_NAME`; the value never enters the model's context. Clipboard text that looks like a secret is
  redacted (`Hands/WorldState.swift`).
- **`Undo/UndoJournal.swift`: reversibility.** File edits, folder checkpoints and app field changes are journaled per run
  and can be rewound.
- **`Agent/Spend.swift`: budgets.** Overall and per-agent caps stop runs before they overspend.

Channels add their own rules (`Agent/Gateway.swift`): unknown senders get a pairing code instead of an answer, and
every webhook needs its own token.

## Voice

Speech runs on-device unless somebody picks Google's engines. What listens and what speaks is chosen in Settings › General
(`UI/VoiceSettings.swift`); `Voice/SpeechEngines.swift` lists the engines, knows which are ready and runs their downloads.

| Listens | Runs | Good for |
|---|---|---|
| Parakeet (default) | Neural Engine, through FluidAudio | 25 European languages |
| Apple | macOS 26's recognizer (`Voice/AppleHearing.swift`), a fresh one for each phrase because a used one loses words | Names: it is told the agents' and open apps' names |
| Qwen3 | CPU, in `squaddive-speech` (`Voice/QwenHearing.swift`) | Chinese, Japanese, Korean, Arabic, Hindi and more |
| Google | Google's servers (`Voice/GeminiVoice.swift`) | Only when picked; sound leaves the Mac |

The chosen engine reads what is meant for an agent: push-to-talk, a request after the wake phrase, and each finished turn in
Live mode. Parakeet always spots the wake phrase, and its streaming model shows the words in Live mode, so an engine in the cloud
never gets the rest of what the microphone hears. If the chosen engine fails, Parakeet reads the phrase, unless it is in a language Parakeet can't write.

`squaddive-speech` (`app/Sources/SpeechHelper/main.c`) loads sherpa-onnx, which is downloaded with the model and signed by nobody we
control. In a process of its own, only that process needs to accept foreign libraries. It talks through pipes, puts itself in a
sandbox without network or access to your files, and ends after five quiet minutes. `Voice/PinnedDownload.swift` fetches the
files: fixed URLs, sizes and SHA-256, resumable, and no file gets its name before its hash is right.

A voice is saved by name: `en_gb_Maeve` is Phonon's, `kokoro:af_heart`, `system:<identifier>` and `gemini:Kore` say whose they are, and
`system:` is the best macOS voice there is. Replies in another language than English use a macOS voice, except with Google's.

- `Voice/PushToTalk.swift` and `Voice/VoiceEngine.swift`: hold Right ⌥, transcribe when you let go.
- `Voice/WakeWord.swift`: listens for "Hey SquadDive" or "Hey" and an agent's name. A name that is also a day only counts after a clear "hey" or "hi".
- `Voice/LiveMode.swift` and `Voice/LiveListener.swift`: an always-open microphone with a streaming model; every pause in
  your speech becomes a command. `Voice/LiveInstant.swift` runs plain commands (scroll, a shortcut, switch tabs, open an app)
  without a model call, from every way of talking and from the command bar. The final reading of a turn starts at the first
  0.2 s of quiet, before the turn is known to be over, and is thrown away if you talk on.
- `Voice/Speaker.swift`: spoken replies, streamed sentence by sentence. Callers say who is speaking: `say(_:as:)` for a whole
  reply, `enqueue(_:as:)` and `finished(_:)` for one that is still being written, `tell(_:as:)` for anything besides a reply.
- `Voice/SpeechQueue.swift`: whose turn it is. One agent's reply is said whole before the next one starts, an agent's newer reply
  replaces its older one, and Stop empties the queue and drops the rest of a reply that was still being written.
- `Voice/AgentVoices.swift`: the voice of an agent nobody picked one for. It comes from the default voice's engine, is one no
  other agent has while there are enough, and is kept in `agents/voices.json`, so it stays the same when the squad changes. The
  lead agent has the default voice. In another language the installed macOS voices for it are spread the same way. With
  "One voice for everyone" (`Settings.oneVoice`) none of this applies, and the picks in `agent.json` stay.

## Memory

- `Memory/MemoryStore.swift`: the shared knowledge graph (people, projects, places, preferences, facts and their relations).
- `Memory/Learning.swift`: each agent's `MEMORY.md`, nightly consolidation ("dreaming"), and rules learned from corrections.
- `Memory/PersonalIndex.swift`: an on-device index of files, Messages and browser history, in SQLite.
- `Memory/GraphView.swift`: the graph map, rendered by sigma.js in a web view (`app/Web/memory-graph`).

## Map of the code

All paths are under `app/Sources/SquadDive/`. Each file starts with a comment that says what it is for.

| Folder | What's in it |
|---|---|
| `App/` | Startup (`main.swift`, `AppDelegate.swift`), global hotkeys, settings, names and paths (`Brand.swift`), the local `/api/ask` endpoint and `squaddive://` links (`Inbound.swift`), the headless runner (`--run`, `--goal`), the MCP server (`--mcp`), `--doctor`, updates (`Updater.swift`, `UpdateInstaller.swift`), and the on-device probes and screenshot demo |
| `Agent/` | The agent loop (`AgentSession`), model clients, the crew and CrewLink, tools, the system prompt, policy and trust, the vault, channels (`Gateway`), proactive check-ins, away mode, alarms, spend and the run ledger |
| `Hands/` | Ways to act on the Mac: shell and sandbox, AX tree, AppleScript, `act`, input events, screen capture, browser control, background hands, takeover, watch-and-learn and routines |
| `Chat/` | The main window: chats, the canvas and its viewers, Markdown, how generated HTML is shown in light and dark (`WebPage.swift`), and the pages: Board, Memory, Agents, Activity and the Settings tabs, including Extensions (`ExtensionsPage.swift`, `ServicePage.swift`, `SkillPage.swift`) |
| `Crew/` | The dock of agent orbs, drag-and-drop targets, the drop box, the group tray, and the same by voice (`SquadHands.swift`) |
| `UI/` | Agents' named cursors (`AgentCursors.swift`), the command bar, HUD, floating panels, settings, the theme (`Theme.swift`), access map and shared views |
| `Voice/` | Push-to-talk, wake word, Live mode, speech output and voice visuals |
| `Memory/` | Knowledge graph, learning, personal index and graph view |
| `Tasks/` | The task store and scheduler, and the Tasks page |
| `Extensions/` | The MCP client (`MCP.swift`) and its sign-in (`MCPAuth.swift`), the directory of known services and skills (`Directory.swift`), accounts and per-tool rules (`Connections.swift`), secrets in the Keychain (`SecretStore.swift`), logos, the registry, skill and plugin installs (`Catalog.swift`), Google account |
| `Undo/` | The undo journal |

Other parts of `app/`:

| Path | What's in it |
|---|---|
| `Tests/SquadDiveTests/` | Unit tests (Swift Testing) |
| `Vendor/ThinkingOrbsKit/` | The animated orbs (MIT, vendored) |
| `Web/memory-graph/` | Source of the memory graph view; built into `Resources/MemoryGraph/` |
| `scripts/` | `build-app.sh`, `test.sh`, `probe.sh` |

## Design choices worth knowing

- **No Xcode project.** SwiftPM builds the binary; `build-app.sh` wraps it in a bundle and signs it.
- **Raw HTTPS model clients.** There is no official Anthropic Swift SDK, so `AnthropicClient` speaks the Messages API
  directly, with SSE streaming, prompt caching and server-side context compaction.
- **Capability-first prompts.** Tool descriptions say what a tool can do, not lists of example uses, so agents generalise.
  `--prompt-check` enforces size and secret-free prompts.
- **One place for names.** `Brand.swift` holds the app name, bundle id, Keychain service and data folder, so a fork can
  rename the app in one place.
- **Restrained UI.** One accent color for interaction and live work, amber only for "needs you", red only for failure,
  and an agent's own color only on its cursor and while it works or needs you. At rest every agent is black and silver
  (`UI/Theme.swift`, `UI/Avatar.swift`).
