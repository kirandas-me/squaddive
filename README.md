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
  <img src="https://img.shields.io/badge/models-Claude%20%C2%B7%20OpenAI%20%C2%B7%20Gemini%20%C2%B7%20local-black" alt="Works with Claude, OpenAI, Gemini and local models">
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
  <img src="docs/media/five-agents-five-windows.gif" alt="Five windows side by side, one for each agent. Maya finds the drive on a map in Chrome, Luna the forecast in another Chrome window, Atlas fills in a budget in Numbers, Iris writes the agenda in Pages and Fred a note to the customer in TextEdit, with labeled cursors working at the same time." width="960"><br>
  <sub><b>One spoken request, five agents, five windows, at the same time.</b> They prepare a customer visit: Maya finds the drive and Luna
  the weather in Chrome, Atlas does the budget in Numbers, Iris the agenda in Pages and Fred the note to the customer. They pass on
  what they find: Maya's 263 km become fuel in the budget, Luna's snow an earlier start. A real run in Live mode at 2× speed. The voice is a macOS
  <code>say</code> clip, the empty documents and pages were open and lined up, and the agents were set to click and type.</sub>
</p>

<p align="center">
  <img src="docs/media/two-agents-chess.gif" alt="A chess board in Chrome. Two cursors labeled Atlas and Maya take turns clicking a piece and its square, playing the opening of a Queen's Gambit." width="460"><br>
  <sub><b>Two agents in the same window.</b> Atlas and Maya play each other at chess in Chrome, each with their own cursor. A real run;
  only the thinking pauses are shortened.</sub>
</p>

Tell your Mac what you need. Create a team of AI agents that work in parallel across your apps, each with its own labeled
cursor, so you can see who is working where. Hold Right Option to talk, or turn on Live mode and they act as you speak.

It's a native Swift app, free and open source, and it runs on **the model you choose**: Claude, OpenAI, Gemini or OpenRouter with
your own key, your ChatGPT plan, or a local model in Ollama or LM Studio. One is enough, and every agent can have its own.

> [!WARNING]
> **SquadDive is early, experimental software with real autonomy.** It can click, type, run shell commands and send messages
> for you. Read [Safety](#safety) first and keep backups. With an API key, **using it costs money** at your model provider.
> Spend and budgets are in Settings › Usage.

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

Once is enough, and the one-line installer skips it. After an update, macOS may ask for SquadDive's permissions again, until
the app is signed with a Developer ID.

**Official downloads.** SquadDive is published only on this repository's
[Releases page](https://github.com/kiran-firedrill/squaddive/releases) and through `install.sh`. There is no other download site
and no Homebrew package yet.

<details>
<summary><b>Check a download</b></summary>

With `SquadDive.dmg` and `SHA256SUMS` from the release in the same folder:

```bash
shasum -a 256 --ignore-missing -c SHA256SUMS
```

With the [GitHub CLI](https://cli.github.com), check that GitHub built it from this repository:

```bash
gh attestation verify SquadDive.dmg --repo kiran-firedrill/squaddive
```

`SquadDive.spdx.json` lists what is inside.

</details>

**Setup takes a minute.** SquadDive asks which model to use: paste an [Anthropic](https://console.anthropic.com/settings/keys) or
[OpenAI](https://platform.openai.com/api-keys) key (saved in your Keychain), or connect another provider or a local model. It shows the two Mac permissions it needs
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

<p align="center">
  <img src="docs/media/work-alongside.gif" alt="Three windows side by side. A trip report is being typed in TextEdit while Atlas enters six receipts in Numbers with a cursor of their own, and Maya finds the euro rate on the European Central Bank's page in Chrome." width="960"><br>
  <sub><b>You keep working while they do.</b> You type your trip report. Maya looks up the euro rate at the European Central Bank, and
  Atlas enters your receipts in Numbers and converts them with it. Your pointer and your keyboard stay yours. A real run at 1.75× speed;
  a script types the report, the receipts are samples, and the voice is a <code>say</code> clip.</sub>
</p>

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

Hold **⇧** while you drag and agents gather in a small tray. Drop the tray on a folder and they split the work, check each other,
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
    <img src="docs/ui-shots/readme/dashboard-light.png" alt="The SquadDive dashboard: one agent working, one waiting for an OK with a Review button, two more ready, and widgets for meetings and weather below." width="900">
  </picture><br>
  <sub>Who is working, on what, and who needs you. When an agent works in an app, its card shows that window live. Pictures of the app
  itself on this page use sample data.</sub>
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
- **Voice that stays on your Mac.** Hold Right ⌥ and talk, say "Hey" and an agent's name, or turn on Live mode and keep talking. Speech
  recognition (Parakeet) and the agents' voices (Phonon) run on your Mac, so your audio stays there and costs nothing. You can
  switch to other engines, and only Google's sends sound away.
- **A voice for each agent.** They sound different from the start. Pick and compare voices in one list, or use one for everyone.
- **Direct the squad out loud.** "Put Maya and Atlas in the basket", "drop them on this folder", or a part for each of them in one
  sentence. They start together, and each knows what you told the others.
- **Repeatable routines.** Let SquadDive watch a repetitive task once and save it as a routine that replays in seconds, with no
  model calls.
- **Tasks and schedules.** One list of what needs you, what's running, what's scheduled ("every weekday at 9") and what's done.
- **Memory.** Per-agent memory, a shared knowledge graph you can browse, nightly consolidation, and lasting rules learned
  from your corrections. People you tell it about stay on your Mac.
- **Undo.** One click or ⌃⌥Z puts back the files an agent run changed. SquadDive copies them before it touches them.
- **Reach it from anywhere.** Telegram, iMessage and SMS, or a webhook.
- **Any model.** Claude, OpenAI, Gemini, OpenRouter, your ChatGPT plan, Ollama, LM Studio, or any OpenAI-compatible server. Give
  each agent its own, and switch in the middle of a chat.
- **Instant commands.** "Scroll down", "next tab", "open Calculator" and "type hello" run without a model, by voice or typed.
- **Dry run.** Agents look, plan and show what they would click, and change nothing.
- **Show me how.** Ask an agent to point instead of doing: its cursor circles or highlights the right place and waits for your click.
- **Private apps.** Keep any app out of every picture and out of agents' reach. Password managers always are.
- **Easy to stop.** Everything that floats has a close or a stop button, and Esc cancels what you're saying.
- **Connects to what you use.** 77 services with their own page: sign in, add a second account, and choose what agents may do
  with each one. Or any MCP server by its address.
- **Extensible.** Popular skills to install in one click, Claude Code-style plugins, and the Claude Code and Codex CLIs as
  workers. Other agents can use your squad too, over MCP.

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
| Models | Claude, OpenAI, Gemini, OpenRouter, and local ones | OpenAI | Not stated | Any, including local ones |
| What you pay | Your own API use, your ChatGPT plan, or nothing with a local model | ChatGPT Pro or Business Premium | A paid plan | Your own API use |
| Several agents at once | Yes, each with its own cursor and window | Not stated | Yes, each on its own cloud computer | [One acts at a time](https://github.com/walidboulanouar/freefall/blob/main/docs/release-notes/v0.3.0.md) |
| Agent group chat | Give a group one task and follow their conversation | Not stated | Not stated | Not stated |
| Drop agents and groups on a file, folder or window | Yes | Not stated | Not stated | Not stated |
| Speech recognition | On your Mac, cloud optional | Not stated | Not stated | Cloud by default, on-device optional |
| Undo file changes | Yes, a whole run at a time | Not stated | Not stated | Not stated |
| Runs on | macOS 14+, Apple silicon | macOS 26+, Windows | macOS, iOS, Slack, Teams | macOS 14+, Apple silicon; Windows and Linux in preview |

Want Linux or Windows? Freefall is a good pick. Want agents that run while your Mac is off? That's Grok Bot. Want several
agents working in your own apps next to you, in the open? That's SquadDive. If you came from HeyClicky or Clicky: same idea of an AI by
your cursor, but SquadDive is open source and there are several of them.

SquadDive isn't affiliated with any of these. Spotted something out of date? Open an issue or a pull request.

## Safety

SquadDive is built for autonomy, with a few guard rails that hold in every mode:

- **Trust modes.** Each agent is *autonomous*, *ask first* or in *dry run*. In ask-first mode anything that sends, deletes, pays,
  submits or writes outside safe places waits for your OK (⌥↩ approves, ⌥Esc stops). In dry run nothing is changed at all.
- **A deterministic policy gate** ([Policy.swift](app/Sources/SquadDive/Agent/Policy.swift)) decides what needs approval; the
  model never judges its own actions. A short hard-deny list (reading credential stores, `sudo`, turning off system
  security, answering macOS permission prompts) applies even to autonomous agents.
- **A sandbox on every shell command.** A Seatbelt profile blocks reading the Keychain, browser cookies and Messages, and
  writing LaunchAgents or `~/.ssh`. The strict level also confines writes to the working folder and blocks the network.
- **A vault for secrets.** Passwords and keys live in the Keychain. Agents can fill them into fields or pass them to commands
  as `$VAULT_NAME`, but never see the values. Typing anything else into a password field is refused.
- **Private apps.** Password managers, Keychain Access and macOS password and permission windows are left out of every picture and
  recording, and agents can't read them or work in them. Add any other app in Settings › Access.
- **Nothing sent twice, nothing typed in the wrong place.** If a run is cut off after something went out, the agent is held back from
  sending it again. If another window comes to the front, typing on your screen stops.
- **An audit log** of every action, approval and result, with undo and replay.

Undo covers files: the ones an agent edits, moves, deletes or names in a command, and the folder when it runs a known bulk
command. A script that changes files without naming them can slip past it, and nothing can unsend a message. Private apps have
limits too: a script that hides which app it means, or another program with its own screen access, can get around them. Keep the
shell sandbox on, and keep backups.

More in [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md#safety). To report a vulnerability, see [SECURITY.md](SECURITY.md).

## What leaves your Mac

SquadDive stores agents, memory, chats, tasks and logs locally. Fresh installs use `~/.squaddive`. [Upgrades reuse your existing workspace.](docs/SETUP.md#where-things-live)

| Goes to the model provider you chose | Stays on your Mac |
|---|---|
| What you ask, the conversation and tool results | Your voice, unless you pick Google's speech engine: recognition and the agents' voices run here |
| With each request: the app and window in front, the open page or document, its selected and visible text, and the start of your clipboard | The audit log and the index of your files |
| Pictures of a window, only when an agent looks at it | Vault values (agents never see them) |
| What an agent looks up in its memory or the people you've added | Everything else in `~/.squaddive` |

Selections and clipboard contents that look like passwords or keys are left out, and so are private apps and password fields. A
password shown in plain text can still appear in a picture. With a local model, requests stay on the computer it runs on.

SquadDive has no server, no account and no telemetry. Besides your model provider, it contacts GitHub once a day to look for a new
version (you can turn that off) and Hugging Face once for the voice models (other speech engines are
downloaded only when you ask for them), plus whatever you connect or ask for, such as web pages, Google,
Telegram or MCP servers.

## FAQ

**Do I create the agents?** Yes. You name your first one during setup and add as many as you like. A name is enough;
you can also choose personalities, models, voices and permissions. Each agent has its own memory.

**Do I need an API key?** Not always. One key from Anthropic, OpenAI, Google (Gemini) or OpenRouter is enough. You can also use your
ChatGPT plan through the Codex CLI, or run without any key on a local model.

**Can I use my ChatGPT plan?** Yes. Install the Codex CLI, run `codex login` in Terminal and choose ChatGPT. SquadDive runs Codex in
the background and never reads its sign-in files. Usage counts toward your plan's Codex limit. Agents on the plan can't search the web
through the model.

**How good are local models?** It depends on the model. Agents need one that can use tools and has a large context (32k or more);
small ones handle simple requests but lose their way in long tasks.

**Does it work while I'm using my Mac?** Yes. Agents act in background windows through app APIs and macOS accessibility, so
clicks and keys go to the app's window, not your pointer. When an agent does need the screen, it pauses while you move the
mouse or type. Some actions in the same app take turns. Press Esc twice to stop every agent.

**What does it cost?** SquadDive is free and open source under the MIT license. You pay your model provider for what the agents use, and Settings › Usage shows the
spend and lets you set a budget. For a sense of it, a small job costs about a third of a cent on Claude Haiku 5.5 and 3 cents on
Claude Sonnet 5.6 in our [benchmarks](BENCHMARKS.md), and three agents comparing a folder on Sonnet 5.5 cost 34 cents. Bigger models cost more.

**Which models?** Claude Opus 5.6, Sonnet 5.6 and Haiku 5.5, OpenAI's GPT-6.3 Astra, GPT-6.2 Sol, GPT-6.1 Terra and GPT-6 Luna,
and any other model from Gemini, OpenRouter, Ollama, LM Studio or your own server that can use tools.

**Can it undo what it did?** File changes, yes, one agent run at a time. A sent message stays sent, which is why *ask first*
mode exists.

**How do I update?** SquadDive tells you when there is a new version and installs it when you say so. It checks the download first and
waits until your agents are done. The one-line installer works too. Your agents, memory and settings stay.

**Something isn't working.** Settings › Access › Copy diagnostics gives you a report without keys or personal content to paste into an issue.

**Windows, Linux or Intel Macs?** Not supported. SquadDive is built on macOS accessibility, AppleScript and on-device speech.

## Documentation

| | |
|---|---|
| [SETUP](docs/SETUP.md) | Install, keys, permissions, signing, integrations, troubleshooting, uninstall |
| [FEATURES](docs/FEATURES.md) | What SquadDive does, with shortcuts and slash commands |
| [BENCHMARKS](BENCHMARKS.md) | Real jobs on three models: how many came out right, how long they took, what they cost |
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
