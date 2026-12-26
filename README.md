<h1 align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/brand/SquadDive-Logo-on-Dark.svg">
    <img src="docs/brand/SquadDive-Logo-on-Light.svg" alt="SquadDive" width="300">
  </picture>
</h1>

<p align="center">
  <a href="https://github.com/kiran-firedrill/squaddive/actions/workflows/ci.yml"><img src="https://github.com/kiran-firedrill/squaddive/actions/workflows/ci.yml/badge.svg" alt="CI"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-black" alt="License: MIT"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-black?logo=apple" alt="macOS 14 or later">
  <img src="https://img.shields.io/badge/Swift-6-black?logo=swift&logoColor=white" alt="Swift 6">
  <img src="https://img.shields.io/badge/models-Claude%20%2B%20OpenAI-black" alt="Works with Claude and OpenAI models">
</p>

<p align="center"><b>You talk. Your agents work in parallel.</b><br>
Open-source AI agents for macOS.</p>

<p align="center">
  <a href="https://squaddive.com/">squaddive.com</a> ·
  <a href="#install">Install</a> ·
  <a href="#one-voice-several-cursors">How it works</a> ·
  <a href="#things-to-try">Things to try</a> ·
  <a href="#why-dive-solo">Compared</a> ·
  <a href="#safety">Safety</a> ·
  <a href="#faq">FAQ</a> ·
  <a href="docs/">Docs</a>
</p>

<p align="center">
  <img src="docs/media/three-agents-three-apps.gif" alt="Numbers, Keynote and Pages side by side. Three labeled cursors work at the same time: Maya fills in a revenue table with a total, Atlas writes a title slide and adds a second one, and Fred types a memo." width="960"><br>
  <sub><b>One spoken request, three agents, three apps, at the same time.</b> Maya builds the revenue sheet in Numbers, Atlas the deck in
  Keynote and Fred the memo in Pages, by clicking and typing in the apps. A real run in Live mode, sped up 1.25× and starting once
  the three documents are open. The voice is a macOS <code>say</code> clip; for the recording, the windows were lined up and the
  rest of the screen hidden.</sub>
</p>

<p align="center">
  <img src="docs/media/two-agents-chess.gif" alt="A chess board in Chrome. Two cursors labeled Atlas and Maya take turns clicking a piece and its square, playing the opening of a Queen's Gambit." width="460"><br>
  <sub><b>Two agents in the same window.</b> Atlas and Maya play each other at chess in Chrome, each with their own cursor. A real run;
  only the thinking pauses are shortened.</sub>
</p>

Tell your Mac what you need. Create a team of AI agents that work in parallel across your apps, each with its own labeled
cursor, so you can see who is working where. Hold Right Option to talk, or turn on Live mode and they act as you speak.

It's a native Swift app, free and open source, and it runs on **Claude or OpenAI models with your own key**: either one is
enough, and with both you can pick a model for each agent.

> [!WARNING]
> **SquadDive is early, experimental software with real autonomy.** It can click, type, run shell commands and send messages
> for you. Read [Safety](#safety) first and keep backups. It calls your model provider with **your own key, so using it costs
> money**. Spend and budgets are in Settings › Usage.

## Install

macOS 14 or later on Apple silicon.

<p>
  <a href="https://github.com/kiran-firedrill/squaddive/releases/latest/download/SquadDive.dmg"><img src="https://img.shields.io/badge/Download-SquadDive%20for%20macOS-black?style=for-the-badge&logo=apple" alt="Download SquadDive for macOS (DMG)"></a>
</p>

Or one line in Terminal. It checks the download's SHA-256 before it installs anything, and needs no sudo:

```bash
curl -fsSL https://raw.githubusercontent.com/kiran-firedrill/squaddive/main/install.sh | sh
```

**First open of the DMG.** SquadDive isn't signed with an Apple Developer ID yet, so macOS blocks the first open:

1. Drag SquadDive to Applications and open it once. macOS says it can't check it.
2. Open **System Settings › Privacy & Security** and click **Open Anyway**.

Once is enough, and the one-line installer skips it.

**Setup takes a minute.** SquadDive asks for an [Anthropic](https://console.anthropic.com/settings/keys) or
[OpenAI](https://platform.openai.com/api-keys) key (saved in your Keychain), shows the two Mac permissions it needs
(Accessibility, which macOS 27.3 calls System & App Protection Override, and Screen Recording), offers three agents to join your squad, and asks how much it may do without checking with you. The first
time you use your voice it downloads its speech model, about 0.5 GB, once.

<details>
<summary><b>Build it from source</b></summary>

You need the Command Line Tools (`xcode-select --install`), not Xcode.

```bash
git clone https://github.com/kiran-firedrill/squaddive.git squaddive && cd squaddive
make app                      # builds app/build/SquadDive.app, about 3 minutes the first time
make run                      # opens it
```

A stable signing identity (so macOS remembers permissions across rebuilds), keys in a `.env` file, optional integrations and
troubleshooting are in **[docs/SETUP.md](docs/SETUP.md)**.

</details>

## One voice. Several cursors.

Give your agents separate jobs or put them on the same task. You can keep using your Mac while they work.

1. **Create your squad.** Name each agent, choose its model, and decide which tools it can use and what it may do without asking.
2. **Start talking.** Hold Right Option to talk. Turn on Live mode to let SquadDive listen and act as you speak.
3. **Work in parallel.** Each agent has a labeled cursor. Follow their progress across your apps from one dashboard.
4. **Stay in control.** Review sensitive actions before they happen. Press Esc twice to stop all agents at once.

SquadDive lives in the Mac's Dock, the menu bar and the agent dock at the edge of your screen:

| | |
|---|---|
| **⌥Space** | Command bar: ask anything from any app |
| **Hold Right ⌥** | Talk |
| **⌃⌥F** | Main window: dashboard, chats, tasks, memory, agents, activity |
| **⌃⌥L** | Live mode: keeps listening and acts while you talk |
| **⌃⌥Z** | Undo the last agent run |

## Drag one agent or a group

Drop agents onto a file, folder or window to show them where to work.

### Drop an agent on it

Grab an agent from the dock and let go over a file, a folder, a window or a browser tab. That's its job now: no path to type,
nothing to upload, no explaining which one you mean.

<p align="center">
  <img src="docs/media/drop-on-a-file.gif" alt="An agent is dragged from the dock onto a contract in Finder and asked about payment terms." width="760"><br>
  <sub>Drop an agent onto a contract and ask, “What are the payment terms here?”</sub>
</p>

### Or drop a group

Hold **⇧** while you drag and agents gather in a basket. Drop the basket on a folder and they split the work, check each other,
and come back with one answer.

<p align="center">
  <img src="docs/media/group-on-a-folder.gif" alt="Three agents are grouped and dropped onto a Finder folder to compare the files." width="760">
</p>

<p align="center">
  <img src="docs/media/group-result.png" alt="The group chat after the drop: the agents agree on two conflicts between the contract and the order form, shown in a table: net 60 against net 30, and 60 days' notice against 30." width="820"><br>
  <sub>What the group answered: two conflicts, cross-checked in 14 seconds. A real run on Claude Sonnet 5.5, with sample files.</sub>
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
    <img src="docs/ui-shots/readme/dashboard-light.png" alt="The SquadDive dashboard with three agents working at once, each shown live in the app it is using with its own named cursor." width="900">
  </picture><br>
  <sub>Three agents, three apps, three cursors, and yours is free.</sub>
</p>

## Things to try

Press **⌥Space** and type one, or hold **Right ⌥** and say it:

- *"Sort my Downloads folder by type, and tell me what you moved."* Then press **⌃⌥Z** and watch it all go back.
- *"Every weekday at 9, tell me what's on my calendar and which emails need a reply."*
- *"Find every deadline in these PDFs and flag the ones that conflict."* Select the files and drop them on an agent in the dock.
- *"Watch me do this once."* Do the task yourself, and it becomes a routine SquadDive replays without model calls.
- *"Play a game of chess against each other in the browser window I have open."* Two agents, two cursors, one board.

## Under the hood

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
    <img src="docs/ui-shots/readme/chat-live-light.png" alt="An agent at work in chat: a finished turn folded into one line, then a live chain of steps (a thought, a file read, a mail draft running) joined by a thin rail." width="900">
  </picture>
</p>

- **A squad, not a chatbot.** Each agent has its own soul, memory, model and permissions. They work in parallel, see what the
  others are doing, hand work to each other, and can talk it out in a group chat.
- **Hands that don't take your screen.** Agents act inside apps in the background, read native UI as text, and drive your
  browser through its own APIs. Move the mouse or type and a driving agent pauses.
- **You can watch it think.** Every turn shows its reasoning, tool calls with their inputs and outputs, and how long each
  took. Finished turns fold into one line; open it to see the whole chain.
- **Voice that stays on your Mac.** Hold Right ⌥ and talk, say "Hey SquadDive", or turn on Live mode and keep talking. Speech
  recognition (Parakeet) and the agents' voices (Phonon) run on your Mac, so your audio never leaves it and costs nothing.
- **Repeatable routines.** Let SquadDive watch a repetitive task once and save it as a routine that replays in seconds, with no
  model calls.
- **Tasks and schedules.** One list of what needs you, what's running, what's scheduled ("every weekday at 9") and what's done.
- **Memory.** Per-agent memory, a shared knowledge graph you can browse, nightly consolidation, and lasting rules learned
  from your corrections. People you tell it about stay on your Mac.
- **Undo.** One click or ⌃⌥Z puts back the files an agent run changed. SquadDive copies them before it touches them.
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
    <td><img src="docs/ui-shots/readme/dock-light.png" alt="The agent dock: four agent monograms and buttons for talk, live mode, watch and learn, chats, tasks and background mode."></td>
  </tr>
  <tr>
    <td align="center">Approvals float over any app</td>
    <td align="center">The agent dock</td>
  </tr>
</table>

## Why dive solo?

Freefall and Skydive let you control your Mac by voice. SquadDive lets you direct several agents at once, each with its own
cursor, tools and memory. Here's where each one stood in December 2026, from its own public pages. "Not stated" means we
couldn't find it there.

| | **SquadDive** | [OpenAI Skydive](https://help.openai.com/en/articles/20001745-using-skydive-on-your-mac) | [Grok Bot](https://grok.com/product/bot) | [Freefall](https://github.com/walidboulanouar/freefall) |
|---|---|---|---|---|
| Open source | Yes, MIT | No | No | Yes, MIT |
| Works on | Your Mac, in your own apps | Your Mac or Windows PC | Its own cloud computer | Your Mac |
| Models | Claude and OpenAI | OpenAI | Not stated | Any, including local ones |
| What you pay | Your own API use | ChatGPT Pro or Business Premium | A paid plan | Your own API use |
| Several agents at once | Yes, each with its own cursor and window | Not stated | Yes, each on its own cloud computer | [One acts at a time](https://github.com/walidboulanouar/freefall/blob/main/docs/release-notes/v0.3.0.md) |
| Agent group chat | Give a group one task and follow their conversation | Not stated | Not stated | Not stated |
| Drop agents and groups on a file, folder or window | Yes | Not stated | Not stated | Not stated |
| Speech recognition | On your Mac | Not stated | Not stated | Cloud by default, on-device optional |
| Undo file changes | Yes, a whole run at a time | Not stated | Not stated | Not stated |
| Runs on | macOS 14+, Apple silicon | macOS 26+, Windows | macOS, iOS, Slack, Teams | macOS 14+, Apple silicon; Windows and Linux in preview |

Want local models, Linux or published benchmarks? Freefall is a good pick. Want agents that run while your Mac is off? That's Grok Bot. Want several
agents working in your own apps next to you, in the open? That's SquadDive. If you came from HeyClicky or Clicky: same idea of an AI by
your cursor, but SquadDive is open source and there are several of them.

SquadDive isn't affiliated with any of these. Spotted something out of date? Open an issue or a pull request.

## Safety

SquadDive is built for autonomy, with a few guard rails that hold in every mode:

- **Trust modes.** Each agent is *autonomous* or *ask first*. In ask-first mode anything that sends, deletes, pays, submits
  or writes outside safe places waits for your OK (⌥↩ approves, ⌥Esc stops).
- **A deterministic policy gate** ([Policy.swift](app/Sources/SquadDive/Agent/Policy.swift)) decides what needs approval; the
  model never judges its own actions. A short hard-deny list (reading credential stores, `sudo`, turning off system
  security, answering macOS permission prompts) applies even to autonomous agents.
- **A sandbox on every shell command.** A Seatbelt profile blocks reading the Keychain, browser cookies and Messages, and
  writing LaunchAgents or `~/.ssh`. The strict level also confines writes to the working folder and blocks the network.
- **A vault for secrets.** Passwords and keys live in the Keychain. Agents can fill them into fields or pass them to commands
  as `$VAULT_NAME`, but never see the values. Typing anything else into a password field is refused.
- **An audit log** of every action, approval and result, with undo and replay.

Undo covers files: the ones an agent edits, moves, deletes or names in a command, and the folder when it runs a known bulk
command. A script that changes files without naming them can slip past it, and nothing can unsend a message. Keep backups.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#safety). To report a vulnerability, see [SECURITY.md](SECURITY.md).

## What leaves your Mac

SquadDive stores agents, memory, chats, tasks and logs locally. Fresh installs use `~/.squaddive`. [Upgrades reuse your existing workspace.](docs/SETUP.md#where-things-live)

| Goes to the model provider you chose | Stays on your Mac |
|---|---|
| What you ask, the conversation and tool results | Your voice: speech recognition and the agents' voices run here |
| With each request: the app and window in front, the open page or document, its selected and visible text, and the start of your clipboard | The audit log and the index of your files |
| Pictures of a window, only when an agent looks at it | Vault values (agents never see them) |
| What an agent looks up in its memory or the people you've added | Everything else in `~/.squaddive` |

Selections and clipboard contents that look like passwords or keys are left out. SquadDive has no server and no account, and sends
us nothing.

## FAQ

**Do I create the agents?** Yes. You start with one agent, SquadDive, and setup offers three more. Create as many as you like
and choose their names, personalities, models, voices and permissions. Each agent has its own memory.

**Do I need both keys?** No. An Anthropic key or an OpenAI key is enough. With both, every agent and chat can pick from either.

**Does it work while I'm using my Mac?** Yes. Agents act in background windows through app APIs and macOS accessibility, so
clicks and keys go to the app's window, not your pointer. When an agent does need the screen, it pauses while you move the
mouse or type. Some actions in the same app take turns. Press Esc twice to stop every agent.

**What does it cost?** SquadDive is free and open source under the MIT license. You pay your model provider for what the agents use, and Settings › Usage shows the
spend and lets you set a budget. For a sense of it, on Claude Sonnet 5.5 our small file tasks cost 2 to 10 cents each, and three
agents comparing a folder cost 34 cents. Bigger models cost more.

**Which models?** Claude Opus 5.5, Sonnet 5.5 and Haiku 5.5, and OpenAI's GPT-6.3 Astra, GPT-6.2 Sol, GPT-6.1 Terra and GPT-6
Luna.

**Can it undo what it did?** File changes, yes, one agent run at a time. A sent message stays sent, which is why *ask first*
mode exists.

**How do I update?** Run the one-line installer again, or download the new DMG. Your agents, memory and settings stay.

**Windows, Linux or Intel Macs?** Not supported. SquadDive is built on macOS accessibility, AppleScript and on-device speech.

## Documentation

| | |
|---|---|
| [SETUP](docs/SETUP.md) | Install, keys, permissions, signing, integrations, troubleshooting, uninstall |
| [FEATURES](docs/FEATURES.md) | What SquadDive does, with shortcuts and slash commands |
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
