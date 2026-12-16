<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/Friday-Logo-on-Dark.svg">
    <img src="docs/brand/Friday-Logo-on-Light.svg" alt="Friday" width="300">
  </picture>
</h1>

<p align="center">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-black?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/no%20Xcode-SwiftPM-black" alt="Builds with SwiftPM, no Xcode project">
</p>

<p align="center"><b>A crew of AI agents that works your Mac for you.<br>Each with its own cursor. None of them takes yours.</b></p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#things-to-try">Things to try</a> ·
  <a href="#how-it-works">How it works</a> ·
  <a href="#features">Features</a> ·
  <a href="#safety">Safety</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="docs/">Docs</a>
</p>

<p align="center">
  <img src="docs/media/two-agents-chess.gif" alt="A chess board in Chrome. Two cursors labelled Atlas and Maya take turns clicking a piece and its square, playing the opening of a Queen's Gambit." width="520"><br>
  <sub>Atlas and Maya playing each other in a real Chrome window, each with their own mouse. A real run; only the thinking pauses are shortened.</sub>
</p>

Friday is a native macOS app. Say what you want, out loud or in a chat, and a crew of named agents does it in your real apps,
files, terminal and browser. They work in windows behind yours while you carry on, and each one has its own coloured cursor
with its name on it, so you can always see who is doing what.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/ui-shots/readme/dashboard-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/ui-shots/readme/dashboard-light.png">
    <img src="docs/ui-shots/readme/dashboard-light.png" alt="Friday's dashboard: three agents working at once, each shown live in the app it is using with its own named cursor." width="900">
  </picture>
</p>

It starts with one agent, Friday. Add specialists when you want them, and they can split up work, hand it over, or argue it
out in a group chat.

> [!WARNING]
> **Friday is early, experimental software with real autonomy.** It can click, type, run shell commands and send messages
> for you. Read [Safety](#safety) first and keep backups. It calls the Anthropic API (and optionally OpenAI) with **your own
> key, so using it costs money**. Spend and budgets are in Settings › Usage.

## Install

macOS 14 or later on Apple silicon. There is no signed download yet; build it from source. It needs only the Command Line
Tools (`xcode-select --install`), not Xcode.

```bash
git clone https://github.com/kiran-firedrill/friday.git && cd friday
cp .env.example .env          # put ANTHROPIC_API_KEY in .env (or paste it in Settings later)
make app                      # builds app/build/Friday.app, about 3 minutes the first time
make run                      # opens it
```

On first launch macOS asks for **Accessibility** and **Screen Recording**. Anything else (Microphone, Automation, Full Disk
Access) is asked for the first time a feature needs it. Friday lives in the Mac's Dock, the menu bar and the crew dock at the edge of
your screen:

| | |
|---|---|
| **⌥Space** | Command bar: ask anything from any app |
| **Hold Right ⌥** | Talk |
| **⌃⌥F** | Main window: dashboard, chats, tasks, memory, agents, activity |
| **⌃⌥L** | Live mode: keeps listening and acts while you talk |
| **⌃⌥Z** | Undo the last agent run |

A stable signing identity (so macOS remembers permissions across rebuilds), optional integrations and troubleshooting are in
**[docs/SETUP.md](docs/SETUP.md)**.

## Things to try

Press **⌥Space** and type one, or hold **Right ⌥** and say it:

- *"Sort my Downloads folder by type, and tell me what you moved."* Then press **⌃⌥Z** and watch it all go back.
- *"Every weekday at 9, tell me what's on my calendar and which emails need a reply."*
- *"Find every deadline in these PDFs and flag the ones that conflict."* Drop the files on an agent in the dock first.
- *"Watch me do this once."* Do the task yourself, and it becomes a skill Friday can repeat.
- *"Atlas, play Maya at chess in the browser window I have open."* Two agents, two cursors, one board.

## How it works

```mermaid
flowchart LR
    I[You<br/>command bar · voice · chat<br/>dock drop · Telegram · webhook] --> R
    R[Router<br/>picks the agent] --> A
    A[Agent loop<br/>streams the model,<br/>starts each tool as soon<br/>as its input is complete] --> G
    G{Policy gate<br/>allow · ask · deny} --> H
    H[Hands<br/>shell · AppleScript · AX tree<br/>browser · files · MCP<br/>mouse and keys last] --> M[Your Mac]
    M -->|results| A
    H --> L[Undo journal · audit log<br/>spend · run ledger]
    U[You move the mouse<br/>or type] -.->|pauses| H
```

Everything runs in the one app process: no server, no daemon. Agents pick the cheapest hand that can do the job: shell and
files first (milliseconds), then AppleScript, the accessibility tree, menus and browser APIs, and only then screenshots with
mouse and keyboard (seconds). The full tour is in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md).

## Features

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/ui-shots/readme/chat-live-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/ui-shots/readme/chat-live-light.png">
    <img src="docs/ui-shots/readme/chat-live-light.png" alt="A chat with Maya mid-turn: a finished turn folded into one line, then a live chain of steps (a thought, a file read, a mail draft running) joined by a thin rail." width="900">
  </picture>
</p>

- **A crew, not a chatbot.** Each agent has its own soul, memory, model and permissions. They work in parallel, see what the
  others are doing, hand work to each other, and can talk it out in a group chat.
- **Hands that don't take your screen.** Agents act inside apps in the background, read native UI as text, and drive your
  browser through its own APIs. Move the mouse or type and a driving agent pauses.
- **You can watch it think.** Every turn shows its reasoning, tool calls with their inputs and outputs, and how long each
  took. Finished turns fold into one line; open it to see the whole chain.
- **Voice.** Hold Right ⌥ and talk, say "Hey Friday", or turn on Live mode and keep talking. Speech recognition and the
  voices run on your Mac.
- **Watch and learn.** Do a task once while Friday watches and it becomes a skill that replays in seconds, with no model calls.
- **Tasks and schedules.** One list of what needs you, what's running, what's scheduled ("every weekday at 9") and what's done.
- **Memory.** Per-agent memory, a shared knowledge graph you can browse, nightly consolidation, and lasting rules learned
  from your corrections. People you tell it about stay on your Mac.
- **Undo.** One click or ⌃⌥Z reverses the file changes an agent run made, with folders snapshotted before bulk changes.
- **Reach it from anywhere.** Telegram, iMessage and SMS, or a webhook.
- **Extensible.** MCP servers, Claude Code-style skills and plugins, and the Claude Code and Codex CLIs as workers.

Every feature with its shortcut: [docs/FEATURES.md](docs/FEATURES.md).

<table>
  <tr>
    <td width="50%"><img src="docs/ui-shots/readme/tasks-light.png" alt="The Tasks page: one list grouped into needs you, working, to do, scheduled and done, with the agent on each row."></td>
    <td width="50%"><img src="docs/ui-shots/readme/memory-dark.png" alt="The Memory page in dark mode: a map of people, places and projects and how they connect."></td>
  </tr>
  <tr>
    <td align="center">Tasks</td>
    <td align="center">Memory</td>
  </tr>
  <tr>
    <td><img src="docs/ui-shots/readme/hud-approval-light.png" alt="A floating card asking to approve sending an email, with Approve and Deny buttons."></td>
    <td><img src="docs/ui-shots/readme/dock-light.png" alt="The crew dock: four agent monograms and buttons for talk, live mode, watch and learn, chats, tasks and background mode."></td>
  </tr>
  <tr>
    <td align="center">Approvals float over any app</td>
    <td align="center">The crew dock</td>
  </tr>
</table>

## Safety

Friday is built for autonomy, with a few guard rails that hold in every mode:

- **Trust modes.** Each agent is *autonomous* or *ask first*. In ask-first mode anything that sends, deletes, pays, submits
  or writes outside safe places waits for your OK (⌥↩ approves, ⌥Esc stops).
- **A deterministic policy gate** ([Policy.swift](app/Sources/Friday/Agent/Policy.swift)) decides what needs approval; the
  model never judges its own actions. A short hard-deny list (reading credential stores, `sudo`, turning off system
  security) applies even to autonomous agents.
- **A sandbox on every shell command.** A Seatbelt profile blocks reading the Keychain, browser cookies and Messages, and
  writing LaunchAgents or `~/.ssh`. The strict level also confines writes to the working folder and blocks the network.
- **A vault for secrets.** Passwords and keys live in the Keychain. Agents can fill them into fields or pass them to commands
  as `$VAULT_NAME`, but never see the values.
- **An audit log** of every action, approval and result, with undo and replay.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#safety). To report a vulnerability, see [SECURITY.md](SECURITY.md).

## What leaves your Mac

Everything Friday stores lives in `~/.friday`: agents, memory, chats, tasks and logs.

| Goes to the model provider you chose | Stays on your Mac |
|---|---|
| The conversation and tool results | Speech recognition and voices |
| Screenshots, only when an agent looks at the screen | The people you add |
| | The personal index, memory files and audit log |
| | Vault values (agents never see them) |

Clipboard contents that look like secrets are redacted before they reach a model.

## FAQ

**Will it fight me for the mouse?** Not when it works in the background: clicks and keys go to the app's window, not your
pointer. When an agent does need the screen, it waits while you're using the mouse or keyboard. Press Esc twice to stop every agent.

**What does it cost?** Friday is free. You pay your model provider for what the agents use, and Settings › Usage shows the
spend and lets you set a budget.

**Which models?** Claude by default. An OpenAI key is optional.

**Can it undo what it did?** File changes, yes, one agent run at a time. A sent message stays sent, which is why *ask first*
mode exists.

**Windows, Linux or Intel Macs?** Not supported. Friday is built on macOS accessibility, AppleScript and on-device speech.

## Documentation

| | |
|---|---|
| [SETUP](docs/SETUP.md) | Install, keys, permissions, signing, integrations, troubleshooting, uninstall |
| [FEATURES](docs/FEATURES.md) | What Friday does, with shortcuts and slash commands |
| [ARCHITECTURE](docs/ARCHITECTURE.md) | How it works, the safety model, a map of the code |
| [TESTING](docs/TESTING.md) | Unit tests, on-device probes and screenshot runs |
| [CONTRIBUTING](CONTRIBUTING.md) | Building, testing and sending changes |

## Development

```bash
make test          # unit tests: no permissions, network or API calls
make app           # build the app bundle
make selftest      # on-device checks of the hands and the sandbox (no API calls)
make screenshots   # retake docs/ui-shots with sample data (no model calls)
```

One SwiftPM package in `app/`; no Xcode project. See [CONTRIBUTING.md](CONTRIBUTING.md).

## License

[MIT](LICENSE). Third-party code and models are credited in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
