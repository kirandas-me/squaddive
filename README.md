<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/Friday-Logo-on-Dark.svg">
    <img src="docs/brand/Friday-Logo-on-Light.svg" alt="Friday" width="300">
  </picture>
</h1>

<p align="center">
  <a href="https://github.com/kiran-firedrill/friday/actions/workflows/ci.yml"><img src="https://github.com/kiran-firedrill/friday/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-black?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/models-Claude%20%2B%20OpenAI-black" alt="Works with Claude and OpenAI models">
</p>

<p align="center"><b>The open-source alternative to OpenAI Skydive, with a whole crew.<br>Drop an agent on anything. It gets to work, and you keep your mouse.</b></p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#drop-an-agent-on-it">What it does</a> ·
  <a href="#things-to-try">Things to try</a> ·
  <a href="#friday-compared">Compared</a> ·
  <a href="#safety">Safety</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="docs/">Docs</a>
</p>

<p align="center">
  <img src="docs/media/two-agents-chess.gif" alt="A chess board in Chrome. Two cursors labelled Atlas and Maya take turns clicking a piece and its square, playing the opening of a Queen's Gambit." width="520"><br>
  <sub>Atlas and Maya playing each other in a real Chrome window, each with their own mouse. A real run; only the thinking pauses are shortened.</sub>
</p>

Friday puts a crew of AI agents on your Mac. Say what you want, type it, or drag an agent onto the thing you mean, and it does
the work in your real apps, files, terminal and browser. The agents work in windows behind yours while you carry on. Each has
its own coloured cursor with its name on it, so you always see who is doing what.

It's a native Swift app, it's free, and it runs on **Claude or OpenAI models with your own key**: either one is enough, and
with both you can pick a model for each agent.

> [!WARNING]
> **Friday is early, experimental software with real autonomy.** It can click, type, run shell commands and send messages
> for you. Read [Safety](#safety) first and keep backups. It calls your model provider with **your own key, so using it costs
> money**. Spend and budgets are in Settings › Usage.

## Install

macOS 14 or later on Apple silicon.

<p>
  <a href="https://github.com/kiran-firedrill/friday/releases/latest/download/Friday.dmg"><img src="https://img.shields.io/badge/Download-Friday%20for%20macOS-black?style=for-the-badge&logo=apple" alt="Download Friday for macOS (DMG)"></a>
</p>

Or one line in Terminal. It checks the download's SHA-256 before it installs anything, and needs no sudo:

```bash
curl -fsSL https://raw.githubusercontent.com/kiran-firedrill/friday/main/install.sh | sh
```

**First open of the DMG.** Friday isn't signed with an Apple Developer ID yet, so macOS blocks the first open:

1. Drag Friday to Applications and open it once. macOS says it can't check it.
2. Open **System Settings › Privacy & Security** and click **Open Anyway**.

Once is enough, and the one-line installer skips it.

**Setup takes a minute.** Friday asks for an [Anthropic](https://console.anthropic.com/settings/keys) or
[OpenAI](https://platform.openai.com/api-keys) key (saved in your Keychain), shows the two Mac permissions it needs
(Accessibility and Screen Recording), introduces the crew, and asks how much it may do without checking with you. The first
time you use your voice it downloads its speech model, about 0.5 GB, once.

<details>
<summary><b>Build it from source</b></summary>

You need the Command Line Tools (`xcode-select --install`), not Xcode.

```bash
git clone https://github.com/kiran-firedrill/friday.git && cd friday
make app                      # builds app/build/Friday.app, about 3 minutes the first time
make run                      # opens it
```

A stable signing identity (so macOS remembers permissions across rebuilds), keys in a `.env` file, optional integrations and
troubleshooting are in **[docs/SETUP.md](docs/SETUP.md)**.

</details>

Friday lives in the Mac's Dock, the menu bar and the crew dock at the edge of your screen:

| | |
|---|---|
| **⌥Space** | Command bar: ask anything from any app |
| **Hold Right ⌥** | Talk |
| **⌃⌥F** | Main window: dashboard, chats, tasks, memory, agents, activity |
| **⌃⌥L** | Live mode: keeps listening and acts while you talk |
| **⌃⌥Z** | Undo the last agent run |

## Drop an agent on it

Grab an agent from the dock and let go over a file, a folder, a window or a browser tab. That's its job now: no path to type,
nothing to upload, no explaining which one you mean.

<p align="center">
  <img src="docs/media/drop-on-a-file.gif" alt="Maya is dragged from the crew dock onto a contract in a Finder window. The file lights up, a small box opens reading Maya to Contract v2.txt, and the question What are the payment terms here? is typed." width="760"><br>
  <sub>Maya, dropped on a contract. She answered in 3 seconds: net 60, with the line it came from.</sub>
</p>

### Or drop the whole crew

Hold **⇧** while you drag and agents gather in a basket. Drop the basket on a folder and they split the work, check each other,
and come back with one answer.

<p align="center">
  <img src="docs/media/group-on-a-folder.gif" alt="Maya, Atlas and Fred are dragged one by one into a basket, then the basket is dropped on a Finder window showing a folder called Deal Room, and the request Compare these and flag what conflicts is typed." width="760">
</p>

<p align="center">
  <img src="docs/media/group-result.png" alt="The group chat that follows: Atlas confirms Fred's findings, and Maya sums up two conflicts between the contract and the order form in a table: net 60 against net 30, and 60 days' notice against 30." width="820"><br>
  <sub>The group chat from that drop: two conflicts found and cross-checked in 13 seconds. Real runs on Claude Sonnet 5.5, with sample files.</sub>
</p>

### Or just say "this"

Agents know what you're looking at: the app and window in front, the document or page that's open, and the text you've selected.
So you can talk the way you would to someone sitting next to you.

- Select a clause and ask *"what does this mean?"*
- With a page open: *"save the table on this page as a spreadsheet."*
- After a drop, *"rename that to match the others"* means the file you dropped it on.

They keep track of their own windows too. Bring another window to the front, cover theirs, or switch tabs, and they stay on the
right one. If it changed since they last saw it, they look again before they click.

### And watch them work

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/ui-shots/readme/dashboard-dark.png">
    <source media="(prefers-color-scheme: light)" srcset="docs/ui-shots/readme/dashboard-light.png">
    <img src="docs/ui-shots/readme/dashboard-light.png" alt="Friday's dashboard: three agents working at once, each shown live in the app it is using with its own named cursor." width="900">
  </picture><br>
  <sub>Three agents, three apps, three cursors, and yours is free.</sub>
</p>

## Things to try

Press **⌥Space** and type one, or hold **Right ⌥** and say it:

- *"Sort my Downloads folder by type, and tell me what you moved."* Then press **⌃⌥Z** and watch it all go back.
- *"Every weekday at 9, tell me what's on my calendar and which emails need a reply."*
- *"Find every deadline in these PDFs and flag the ones that conflict."* Select the files and drop them on an agent in the dock.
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
- **Voice that stays on your Mac.** Hold Right ⌥ and talk, say "Hey Friday", or turn on Live mode and keep talking. Speech
  recognition (Parakeet) and the agents' voices (Phonon) run on your Mac, so your audio never leaves it and costs nothing.
- **Watch and learn.** Do a task once while Friday watches and it becomes a skill that replays in seconds, with no model calls.
- **Tasks and schedules.** One list of what needs you, what's running, what's scheduled ("every weekday at 9") and what's done.
- **Memory.** Per-agent memory, a shared knowledge graph you can browse, nightly consolidation, and lasting rules learned
  from your corrections. People you tell it about stay on your Mac.
- **Undo.** One click or ⌃⌥Z puts back the files an agent run changed. Friday copies them before it touches them.
- **Reach it from anywhere.** Telegram, iMessage and SMS, or a webhook.
- **Claude and OpenAI.** Opus, Sonnet and Haiku, or GPT-6. Give each agent its own model, and switch in the middle of a chat.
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

## Friday compared

Where each one stood in December 2026, from its own public pages. "Not stated" means we couldn't find it there.

| | **Friday** | [OpenAI Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) | [Grok Bot](https://grok.com/product/bot) | [Freefall](https://github.com/walidboulanouar/freefall) |
|---|---|---|---|---|
| Open source | Yes, MIT | No | No | Yes, MIT |
| Works on | Your Mac, in your own apps | Your Mac | Its own cloud computer | Your Mac |
| Models | Claude and OpenAI | OpenAI | Not stated | Any, including local ones |
| What you pay | Your own API use | ChatGPT Pro or Business Premium | A paid plan | Your own API use |
| Several agents at once | Yes, each with its own cursor and window | Not stated | Yes, each on its own cloud computer | Not stated |
| Drop agents and groups on a file, folder or window | Yes | Not stated | Not stated | Not stated |
| Speech recognition | On your Mac | Not stated | Not stated | Cloud by default, on-device optional |
| Undo file changes | Yes, a whole run at a time | Not stated | Not stated | Not stated |
| Runs on | macOS 14+, Apple silicon | macOS 26+ | macOS, iOS, Slack, Teams | macOS 14+, Apple silicon; Windows and Linux in preview |

Want local models or Windows? Freefall is a good pick. Want agents that run while your Mac is off? That's Grok Bot. Want a crew
that works in your own apps next to you, in the open? That's Friday. If you came from HeyClicky or Clicky: same idea of an AI by
your cursor, but Friday is open source and there are several of them.

Friday isn't affiliated with any of these. Spotted something out of date? Open an issue or a pull request.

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

Undo covers files: the ones an agent edits, moves, deletes or names in a command, and the folder when it runs a known bulk
command. A script that changes files without naming them can slip past it, and nothing can unsend a message. Keep backups.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#safety). To report a vulnerability, see [SECURITY.md](SECURITY.md).

## What leaves your Mac

Everything Friday stores lives in `~/.friday`: agents, memory, chats, tasks and logs.

| Goes to the model provider you chose | Stays on your Mac |
|---|---|
| What you ask, the conversation and tool results | Your voice: speech recognition and the agents' voices run here |
| With each request: the app and window in front, the open page or document, its selected and visible text, and the start of your clipboard | The audit log and the index of your files |
| Pictures of a window, only when an agent looks at it | Vault values (agents never see them) |
| What an agent looks up in its memory or the people you've added | Everything else in `~/.friday` |

Selections and clipboard contents that look like passwords or keys are left out. Friday has no server and no account, and sends
us nothing.

## FAQ

**Do I need both keys?** No. An Anthropic key or an OpenAI key is enough. With both, every agent and chat can pick from either.

**Will it fight me for the mouse?** Not when it works in the background: clicks and keys go to the app's window, not your
pointer. When an agent does need the screen, it waits while you're using the mouse or keyboard. Press Esc twice to stop every agent.

**What does it cost?** Friday is free. You pay your model provider for what the agents use, and Settings › Usage shows the
spend and lets you set a budget. For a sense of it, on Claude Sonnet 5.5 our small file tasks cost 2 to 10 cents each, and three
agents comparing a folder cost 34 cents. Bigger models cost more.

**Which models?** Claude Opus 5.5, Sonnet 5.5 and Haiku 5.5, and OpenAI's GPT-6.3 Astra, GPT-6.2 Sol, GPT-6.1 Terra and GPT-6
Luna.

**Can it undo what it did?** File changes, yes, one agent run at a time. A sent message stays sent, which is why *ask first*
mode exists.

**How do I update?** Run the one-line installer again, or download the new DMG. Your agents, memory and settings stay.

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
