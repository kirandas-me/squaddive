# What SquadDive does

The shortcuts are also in the app, under Settings › Advanced › Shortcuts. You name every agent yourself; the names here, such as
Maya and Atlas, are examples.

## Shortcuts

### Anywhere on your Mac

| | |
|---|---|
| Ask the agent who leads your squad | ⌥Space or ⌃⌥Space |
| Talk | hold Right ⌥ |
| Live mode: always listening, acts as you talk | ⌃⌥L |
| Stop everything (agents and Live mode) | Esc Esc |
| Open the SquadDive window | ⌃⌥F |
| Watch and learn / done watching | ⌃⌥W |
| Undo the last agent action | ⌃⌥Z |
| Tasks | ⌃⌥T |
| Show or hide the dock on the desktop | ⌃⌥D |
| Shrink the dock to one small circle, and open it again | The small button at its end, then the circle |
| Hide SquadDive from screen sharing | ⌃⌥H |
| Background mode (no pop-ups) | ⌃⌥B |

### In the menus

SquadDive's icon by the clock holds what you want while another app is in front: open the window, ask, go Live, hide or show the dock,
Settings and Quit. While agents work, record your screen or watch you, it also has the line that stops them.

Everything else is in the menu bar at the top of the screen while SquadDive is in front. **Agents** has Talk, Watch and Learn, Record Screen,
Background Mode and Hide from Screen Sharing. **View** goes to every page and shows or hides the canvas and the dock. **Edit** undoes the
last thing an agent did.

### While agents work

| | |
|---|---|
| Approve the staged action | ⌥↩ |
| Deny, or stop the run | ⌥Esc |

Each agent has its own cursor, in its own color with its name, like people in a shared design file. It appears only where
the agent really points, drags, scrolls or types, fades when another window covers the app, and flies back to the rail when
the work is done. Your own pointer stays yours. What an agent types is never shown in the label. Turn cursors off in
Settings › Advanced › On screen.

Each agent has its own clipboard too. What it copies stays with it, and yours is put back after every copy or paste. Ask for
something on your clipboard and it goes there. Until an agent copies something itself, it pastes what you copied.

### In the SquadDive window

| | |
|---|---|
| Board / Chat / In the background | ⌘0 / ⌘1 / ⌘2 |
| Connectors / Tasks / Memory / Activity | ⌘3 / ⌘4 / ⌘5 / ⌘6 |
| About this agent | ⌘I |
| Settings | ⌘, |
| New agent | ⌘N |
| Start fresh with this agent | ⌥⌘N |
| New task | ⇧⌘N |
| Send a message, also while they work | ↩ |
| Toggle the canvas | ⌥⌘C |

### Commands

Type them in the command bar or a chat; type `/` to see them all.

| | |
|---|---|
| `/goal <objective>` | Work until an independent check agrees it's done |
| `/task <title>` | Add a task |
| `/tasks` | Open Tasks |
| `/every 30m <task>` | Repeat on an interval |
| `/daily 09:00 <task>` | Repeat every day |
| `/undo` | Undo the last agent action |
| `/dream` | Consolidate memory now |
| `/new` | Start a fresh conversation |
| `/<skill name>` | Run a saved skill or workflow |

### Say it

Hold Right ⌥, or turn on the wake word in Settings › Voices.

| | |
|---|---|
| "Hey Maya, …" | Wake word, with the name you gave them ("Hey SquadDive" works too) |
| "Maya, …" | Talk to one agent |
| "Put Maya and Atlas in the basket" | Gather a group |
| "Drop them on this and …" | Send them to what you point at |
| "Maya, … . Atlas, …" | Give each their own part |
| "Watch this and learn" | Start teaching |
| "Done, call it Weekly report" | Finish and name it |
| "Stop" · "Cancel" | Stop talking, or stop the task |
| "Scroll down" · "Next tab" · "Press command S" · "Open Calculator" · "Type hello" | Done right away, without a model |

Esc closes the voice pill without sending anything.

## Features

### Ask and talk

- **Command bar** (⌥Space): type a request, a slash command, or an agent's name to address that agent.
- **Voice:** push-to-talk, an optional wake word, and spoken replies. Transcription and voices run on-device.
- **A voice for each agent:** every agent sounds different from the start, and you can pick and compare their voices in one
  list, or use one voice for everyone. Agents that answer at the same moment take turns.
- **A choice of speech engines:** listen with Parakeet, Apple's recognizer or Qwen3; speak with Phonon, Kokoro or any macOS
  voice. Google's cloud speech is there too, for those who want it.
- **Live mode** (⌃⌥L): SquadDive keeps listening and acts on each thing you say, without a key press.
- **Instant commands:** scrolling, keys and shortcuts, switching tabs, clicking where the pointer is, typing a few words, and
  opening an app, folder or website run in milliseconds without a model, from voice, Live mode or the command bar. Anything
  else goes to the agent. Change your mind halfway ("open Safari, actually open Notes") and only the last part happens.
- **A microphone that isn't working** is named, and switching headphones while you talk doesn't lose what you said.
- **Spoken replies in the reply's own language**, and speech recognition in 25 European languages, or
  30 with Qwen3, including Chinese, Japanese, Korean, Arabic and Hindi.
- **One chat per agent, and a canvas** (⌃⌥F): everything you and an agent said stays in one conversation, with file attachments. "Start
  fresh" lets them begin anew without losing it. Next to it is a canvas with viewers for spreadsheets (CSV, XLSX), Word documents, PDFs, images, video, code, web pages and artifacts.
- **Messages from other apps** (Settings › Advanced): reach your agents from Telegram or iMessage/SMS, with pairing codes for
  anyone new. Agents can message you when work is done. Incoming webhooks wake agents from other apps.

### Knows what you mean

- **"This", "that", "here":** with each request the agent is told the app and window in front, the open document or page, the
  text you've selected, and what's readable in the window. After a drop, "this" is the thing you dropped the agent on.
- **Looks before it asks:** if words aren't enough, it looks at the window itself.
- **Never sends what looks like a password or key** from your selection or clipboard.

### Work on your Mac

- **Hands:** in-process AppleScript and JXA, the accessibility tree, menu navigation, the shell, and screenshots with mouse
  and keyboard as the fallback.
- **Background hands:** agents act in an app's window without bringing it forward or moving your pointer, so you can keep
  working.
- **Browser and web:** control tabs and pages in your own browser; SquadDive's own headless Chrome (separate profile) for
  research and automation, with screenshots and PDF export; web search and fetch.
- **Their own window:** each agent keeps to the window and browser tab it's working in, even when you bring another one to
  the front, cover it, or another agent works in the same app. If that window closes, changes size or shows a different page
  than the agent last saw, it doesn't click or type; it looks again first.
- **Code and scripts:** a persistent bash shell, background jobs, a file editor, and scripts it writes and runs itself. Big
  coding tasks can go to the official Claude Code or Codex CLIs, under your own login.
- **Screen recording:** records the screen, a window or an app, for you or to show you something.
- **Routines** (⌃⌥W): let SquadDive watch you do a repetitive task once and save it as a routine that replays in seconds
  without model calls. Watch me, learn it, do it again.

### Your squad

- **Agents:** you name every one of them. Setup makes the first, who leads the squad; **+** on the rail (⌘N) adds more. Each has their
  own soul, memory, model (Claude, OpenAI, Gemini or a local one), voice and permissions, in About this agent (⌘I), where you
  can also rename them. Agents can edit their own `SOUL.md` and write skills, with backups and rollback.
- **The rail:** everyone in the squad, at the left of the window and, when you want it, on the desktop. Click an agent to talk to
  them. Each one wears their initial in silver pixels on black. When an agent works, their face lights up in their own color and the
  pixels fly apart into a moving orb; when they're done they settle back to silver. If they need your OK, you see the letter, still
  lit. So color always means work.
- **Liquid glass:** what you open flows out of the agent or button you opened it from: the talk box, voice and agent pills, the main
  window. It flows back when you close it. With Reduce Motion on, things simply fade.
- **Drop an agent on something:** drag one onto a file, folder, window or browser tab. What's under the pointer lights up,
  and a small box asks what to do there. You can also drop files on an agent on the rail.
- **Drop a group:** hold ⇧ while you drag to gather agents in a tray, then drop the tray. They get a group chat for that
  file, folder or window, split the work, and one of them gives you the joint answer.
- **The same by voice, or typed in the command bar:** "Put Maya and Atlas in the basket", "Take Maya out", "Empty the basket",
  "Drop them on this folder", "Maya and Atlas, take the Invoices folder and find the totals". No model is asked, so it happens
  as soon as you stop talking, and you see the agents go there. "This" is what your pointer was on when you said it, or what's
  selected. Things you name are looked for in Finder, your open windows and tabs, and then your home folder. If several fit,
  you're asked which one; if none does, the words go to the agents or to whoever leads the squad.
- **Several agents from one sentence:** "Maya, add up the invoices. Atlas, draw the chart." starts both at once. "Atlas, draw a
  chart from Maya's numbers" waits for Maya and starts with the result.
- **They know what you said to the others:** "Iris, do the same for the other one" works, because each agent gets the last things
  you said to the rest of the squad, what they were about and what came of them. Agents with private memory keep theirs to
  themselves.
- **Working together:** agents see what the others are doing, message each other, and spin up temporary helpers that work in
  parallel.
- **Tasks** (⌃⌥T): one list to assign work, schedule it, or make it recur. Agents add to it too.
- **Goals and automation:** `/goal` works until an independent check agrees it's done; `/every` and `/daily` loops stay
  quiet when nothing changed and can use zero-cost pre-check scripts.
- **Heartbeat:** ask an agent to keep an eye on something and it goes on that agent's own list. Every 30 minutes, outside quiet hours,
  a cheap model looks the list over and touches nothing. When something needs doing, the agent wakes in its own chat, does it and
  tells you. When nothing does, you hear nothing. Agents also look at what's coming up. It's on by default, up to $1 a day. Turn it
  off with "Agents follow up on their own" in Settings, set one agent's pace on its page, or change the limit in Settings ›
  Advanced › Check-ins and briefings. The list is a plain file, `HEARTBEAT.md`, in the agent's folder.
- **Loops that end:** a repeating task can go on until something is true, and then stops by itself.
- **Always on while it's open:** SquadDive opens when you log in, and on power the Mac doesn't go to sleep by itself while it runs. On
  battery it stays awake only while an agent works. The screen still turns off, and closing the lid still puts a Mac to sleep. Both
  are switches in Settings.
- **Briefings and reminders:** a morning and an evening briefing, meeting prep, and reminders that can run an agent when they fire.
- **Away mode:** when you step away, your agents keep working and reach you on your phone.

### Memory

- **Memory and knowledge graph:** dated logs per agent, a shared knowledge graph, and optional private memory per agent.
- **Dreaming:** a nightly pass consolidates what the agents learned and reviews their work.
- **Learns from corrections:** "always…" and "never…" become lasting rules.
- **People:** friends and family, how they relate to you, and anything worth knowing. Agents look them up when a name
  comes up.
- **Board:** whoever is working is shown live: the window they're in, their cursor, the current step, and Stop or Review.
  Pictures are taken only while the Board is visible, stay in memory, and are dropped when the work ends. Widgets below
  are empty until your agents fill them. Widgets fed by a script, a URL or an MCP tool keep themselves
  fresh for free. Widgets an agent fills refresh when you ask, or on a schedule you set. Other tools can program it through
  the local API or `SquadDive --mcp`.
- **Widgets of any kind:** ask any agent. It finds the API or connector, wires it up, and can write a page of its own that
  keeps what you do in it. When one needs an account, a key or a permission, the button for it is on the widget and in the
  chat; once that's done the widget fills itself.

### Privacy and control

- **Trust modes:** autonomous, ask first, or dry run, for everyone or per agent.
- **Dry run:** agents look, read and plan, and their cursor shows what they would click, but nothing is clicked, typed, sent or
  changed. You get the steps they would take.
- **Show me how:** ask an agent to show you instead of doing it. Its cursor goes to the right place and can circle, highlight
  or draw an arrow, one step at a time. It never clicks. The mark goes when you click the target, or after 45 seconds.
- **Private apps:** apps you add in Settings › Mac permissions are left out of every picture and recording, and agents can't read them or
  work in them. Password managers, Keychain Access and macOS password and permission windows always are.
- **Nothing sent twice:** when a run is cut off after something went out, the agent knows, and the same step is held back.
- **Lost connections:** a model that goes silent is asked again after a minute, and an answer cut off halfway is picked up from what
  already ran.
- **Typing stays where it belongs:** if another window comes to the front, typing on your screen stops.
- **Stuck agents stop:** after several actions that change nothing on screen, an agent has to try another way or tell you.
- **Stop anything:** every pill, tray and box has a close or stop button, and with several agents working there is one Stop all.
- **Mac permissions** (in Settings): see everything SquadDive can reach on this Mac, read live from the system.
  **Copy diagnostics** there gives you a report for a bug, without keys or personal content.
- **Updates:** SquadDive looks for a new version once a day (you can turn that off) and installs it when you say so, after
  checking the download.
- **Passwords and secrets** (Settings › Advanced): passwords, keys and cards in the Keychain; agents use them without seeing them.
- **Rewind and undo:** put back the files an agent run changed (⌃⌥Z, `/undo`, or Activity › Files). SquadDive copies the files a
  command names before it runs, and the whole folder before a known bulk command. A script that changes files without naming
  them can slip past it.
- **Activity:** every action agents took, who approved it, and the files they made.
- **Usage and budgets** (Settings › Advanced › Usage): spend by day, agent and model, with overall and per-agent caps.
- **Hide from screen sharing** (⌃⌥H) and **Background mode** (⌃⌥B).

### Models

- **With a key:** Claude (Opus, Sonnet, Haiku), OpenAI (GPT-6), Gemini, or anything on OpenRouter.
- **On your ChatGPT plan:** through the Codex CLI, without an API key. Usage counts toward your plan's Codex limit.
- **On your own computer:** Ollama, LM Studio, or any OpenAI-compatible server. Agents need a model that can use tools and has a
  context of 32k or more.
- **One is enough.** With several, each agent and chat picks its own, and a chat can switch in the middle.

### Extensible

- **Connectors:** 77 services on the Connectors page (⌘3), each with its own page. Most sign in through your browser; the others take
  a key, or an app you create once at the service, with the steps shown.
  - **Several accounts** for the same service. Name them, switch one off, or sign in again; agents see which account is which.
  - **What agents may do:** automatic, ask first, always allow or off, for a group of tools or a single one.
  - Sign-ins and keys stay in your Mac's Keychain, and each one only ever goes to the service it's for.
- **Any other MCP server** (stdio or HTTP): search the public registry, add one by its address or command, or import the ones you
  use in Claude Desktop and Claude Code.
- **Skills** (`SKILL.md`, including `~/.claude/skills`): install a popular one, search [skills.sh](https://skills.sh), or add one from
  a GitHub repository. You can read what a skill tells agents before you install it.
- Claude Code-style **plugins**, with search.
- **Checked before they load:** skills and plugins are scanned for risky code first, and you see what was found. An agent can't
  install one with a dangerous finding; it's set aside for you to look at.
- **`SquadDive --mcp`:** a stdio MCP server, so other agents can give your squad tasks and follow them, look at the screen, act
  in apps, and program the Board. The same trust mode, private apps and Stop apply to them.
  [How to connect one](SETUP.md#optional-integrations).
- **Local API:** `POST /api/ask` runs a request and returns the reply; `squaddive://` links open one for you to confirm.
