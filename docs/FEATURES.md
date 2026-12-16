# What Friday does

The same list, with buttons that open each feature, is on the Features page in the app (⌘/ in the main window).

## Shortcuts

### Anywhere on your Mac

| | |
|---|---|
| Ask Friday | ⌥Space or ⌃⌥Space |
| Talk | hold Right ⌥ |
| Live mode: always listening, acts as you talk | ⌃⌥L |
| Stop everything (agents and Live mode) | Esc Esc |
| Open the Friday window | ⌃⌥F |
| Watch and learn / done watching | ⌃⌥W |
| Undo the last agent action | ⌃⌥Z |
| Mission Control (tasks) | ⌃⌥T |
| Show or hide the crew dock | ⌃⌥D |
| Hide Friday from screen sharing | ⌃⌥H |
| Background mode (no pop-ups) | ⌃⌥B |

### While agents work

| | |
|---|---|
| Approve the staged action | ⌥↩ |
| Deny, or stop the run | ⌥Esc |

### In the Friday window

| | |
|---|---|
| Dashboard, Chats, Tasks, Memory, Agents | ⌘0 – ⌘4 |
| Extensions, Usage, Channels, Vault, People | ⌘5 – ⌘9 |
| Features and shortcuts | ⌘/ |
| Settings | ⌘, |
| New chat / new task | ⌘N / ⇧⌘N |
| Steer a running task | ⌘↩ |
| Stop the running task | ⌘. |
| Toggle the sidebar / the canvas | ⌃⌘S / ⌥⌘C |

### Commands

Type them in the command bar or a chat; type `/` to see them all.

| | |
|---|---|
| `/goal <objective>` | Work until an independent check agrees it's done |
| `/task <title>` | Add to the task board |
| `/tasks` | Open Mission Control |
| `/every 30m <task>` | Repeat on an interval |
| `/daily 09:00 <task>` | Repeat every day |
| `/undo` | Undo the last agent action |
| `/dream` | Consolidate memory now |
| `/new` | Start a fresh conversation |
| `/<skill name>` | Run a saved skill or workflow |

### Say it

Hold Right ⌥, or turn on the wake word in Settings.

| | |
|---|---|
| "Hey Friday, …" | Wake word |
| "Maya, …" | Talk to one agent |
| "Watch this and learn" | Start teaching |
| "Done, call it Weekly report" | Finish and name it |
| "Stop" · "Cancel" | Stop talking, or stop the task |

## Features

### Ask and talk

- **Command bar** (⌥Space): type a request, a slash command, or an agent's name to address that agent.
- **Voice:** push-to-talk, an optional wake word, and spoken replies in each agent's own voice. Transcription and voices run
  on-device.
- **Live mode** (⌃⌥L): Friday keeps listening and acts on each thing you say, without a key press. Simple commands
  (scrolling, shortcuts, switching tabs) run instantly without a model call.
- **Chats and canvas** (⌃⌥F): every agent's conversations with full history and search, file attachments, and a canvas with
  viewers for spreadsheets (CSV, XLSX), Word documents, PDFs, images, video, code, web pages and artifacts.
- **Channels:** reach the crew from Telegram, iMessage/SMS, Slack, WhatsApp or a phone call (Twilio), with pairing codes for
  anyone new. Agents can message or call you when work is done. Incoming webhooks wake agents from other apps.

### Work on your Mac

- **Hands:** in-process AppleScript and JXA, the accessibility tree, menu navigation, the shell, and screenshots with mouse
  and keyboard as the fallback.
- **Background hands:** agents act in an app's window without bringing it forward or moving your pointer, so you can keep
  working.
- **Browser and web:** control tabs and pages in your own browser; Friday's own headless Chrome (separate profile) for
  research and automation, with screenshots and PDF export; web search and fetch.
- **Code and scripts:** a persistent bash shell, background jobs, a file editor, and scripts it writes and runs itself. Big
  coding tasks can go to the official Claude Code or Codex CLIs, under your own login.
- **Meeting notes and screen recording:** notices calls, takes notes when you allow it, and records the screen to show you
  something.
- **Watch and learn** (⌃⌥W): do a task once while Friday watches; it saves a routine that replays in seconds without model
  calls.

### Your crew

- **Agents:** named agents (Friday, Fred, Maya, Atlas, plus your own), each with its own soul, memory, model, voice and
  permissions. Agents can edit their own `SOUL.md` and write skills, with backups and rollback.
- **Crew dock:** a draggable rail of orbs. Click one to talk to that agent, drag one onto a folder, file, browser tab or
  window to give it work there, or ⇧-drag several into a basket to hand work to a group.
- **Working together:** agents see what the others are doing, message each other, and spin up temporary helpers that work in
  parallel.
- **Mission Control** (⌃⌥T): a task board to assign work, schedule it, or make it recur. Agents plan onto it too.
- **Goals and automation:** `/goal` works until an independent check agrees it's done; `/every` and `/daily` loops stay
  quiet when nothing changed and can use zero-cost pre-check scripts.
- **Proactive check-ins:** an hourly heartbeat (on a cheap model) looks at what's coming up, preps meetings, refreshes stale
  widgets and nudges you. Reminders and alarms can run an agent when they fire.
- **Away mode:** when you step away, the crew keeps working and reaches you on your phone.

### Memory

- **Memory and knowledge graph:** dated logs per agent, a shared knowledge graph, and optional private memory per agent.
- **Dreaming:** a nightly pass consolidates what the agents learned and reviews their work.
- **Learns from corrections:** "always…" and "never…" become lasting rules.
- **People:** friends and family, how they relate to you, and anything worth knowing. Faces are learned from photos you add
  and recognised on-device.
- **Dashboard:** empty until your agents fill it. Widgets keep themselves fresh from an agent prompt, a script, a URL, an MCP
  tool or a push, and other tools can program it through the local API or `Friday --mcp`.

### Privacy and control

- **Access:** see everything Friday can reach on this Mac, read live from the system.
- **Vault:** passwords, keys and cards in the Keychain; agents use them without seeing them.
- **Rewind and undo:** every agent run's file changes can be reversed (⌃⌥Z, `/undo`, or the Files page).
- **Audit log:** every action agents took, and who approved it.
- **Usage and budgets:** spend by day, agent and model, with overall and per-agent caps.
- **Hide from screen sharing** (⌃⌥H) and **Background mode** (⌃⌥B).

### Extensible

- **MCP servers** (stdio and HTTP, with OAuth sign-in), importable from Claude Desktop and Claude Code.
- **Skills** (`SKILL.md`, including `~/.claude/skills`) and Claude Code-style **plugins**.
- **`Friday --mcp`:** a stdio MCP server so other agents can program the dashboard, tasks and crew.
- **Apple Shortcuts** in both directions.
