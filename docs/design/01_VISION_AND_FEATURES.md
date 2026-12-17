# 01 — Vision, UX & Core Features
> **Working Codename:** `SquadDive` *(Rename-ready: all user-facing branding is decoupled from internal modules so the product name can be swapped at any time.)*

---

## 1. Product Vision
**SquadDive** is an ambient, local-first **Agentic OS Shell** for macOS—not another chatbot window. It sits invisibly on top of your existing apps, files, and workflows, combining **wordless-first interaction**, **always-on local voice**, **proactive background execution**, and **user-named sub-agents** so your computer feels alive like Iron Man's F.R.I.D.A.Y.

### Core Design Principles
1. **Wordless First, Voice Second, Text Optional:** Move past the friction of typing paragraphs or even speaking full sentences. Dragging an agent onto a folder or hitting `Opt+Tab` to approve a staged action beats opening a chat box every time.
2. **Stage, Don't Interrupt:** Never hijack the user's screen or talk over calls. Quietly prepare actions in the background and surface a tiny, dismissible Staging Pill when ready.
3. **Artifacts, Not Chat Bubbles:** When expanded, show live objects (drafted emails, file diffs, call notes, CSV outputs)—never a cluttered scrolling chat log.
4. **Zero-Fluff Personality:** High-agency, concise, and direct.
   - *Never:* "Certainly! I'd be happy to help you organize those files!"
   - *Always:* "Sorted 14 receipts. Found a duplicate charge from AWS—flagged it in `/Taxes`."
5. **Single-Player First:** Built for local power without auth, cloud backends, or bloat in v0—focused 100% on the "holy shit" daily workflow before packaging as a product.

---

## 2. Signature Features

### A. Floating Named Agent Orbs (The Crew)
Instead of one generic assistant, users hire and name their own team of specialized agents docked as tiny glowing orbs along the edge of the screen (e.g., **Fred** the web scraper, **Maya** the file/research analyst, and the root **Chief of Staff**).
- **Call by Name:** Say *"Fred, scrape this page"* or *"Maya, summarize this folder"*—local voice routing wakes that exact agent with your active screen context.
- **Drag-to-Web (Zero Words):** Drag an agent's orb directly onto any browser window (Chrome, Arc, Safari). The agent grabs the active tab's URL and executes immediately (e.g., dropping a structured CSV onto your Desktop).
- **Drag-to-Folder (Reverse Interaction):** Instead of dragging files *into* an AI app, drag an agent *onto* any native Finder folder.
  - **The Folder *Is* the Sandbox & Prompt:** The agent is strictly jailed to that directory.
  - **Folders Become "Alive":** The folder gets a subtle custom badge and an active watcher. Whenever a new PDF, receipt, or screenshot lands inside later, the agent processes it automatically.

### B. Always-On Local Ears (Wispr Flow + Granola → Proactive)
- Captures both microphone (`[YOU]`) and system audio (`[SYSTEM]` — Zoom, Meet, Slack Huddles) natively on macOS with **zero meeting bots** and **zero cloud audio streaming**.
- **Contextual Mode Switching:**
  - *During calls / media playback:* Shifts automatically to silent **Stage-Only Mode** (transcribing, extracting commitments, and quietly staging follow-up emails or calendar invites).
  - *Solo at your desk:* Shifts to **Live Mode** (ready to act immediately on direct voice commands or named-agent invocations).

### C. Always-On Granola-Style Note-Taking
- **Auto-Session Detection:** Automatically starts a live note during calls (Zoom, Meet, Teams, Slack), in-person conversations, or on-demand (*"Take notes on this"*), while ignoring music/entertainment (Spotify, Netflix).
- **Hybrid Scratchpad + AI Enhance:** Open the Command Card during a call to jot rough 2-word bullets (e.g., `"pricing pushback"`). When the call ends, the agent uses your bullets as priority anchors, expanding them with exact quotes and context from the local transcript (your notes in crisp primary text, AI expansions in muted gray).
- **Notes as Live Agent Fuel:** Saved as plain Markdown in `~/.squaddive/notes/` and indexed locally. Unlocks 2-minute pre-call briefs, cross-call queries (*"Maya, what were the top 3 objections this week?"*), and instant post-call action staging.

### D. The Morphing HUD (Always One Tap Away)
No permanent Dock window—just one translucent native HUD with three states plus Pin Mode:
1. **Ambient Dot:** Tiny breathing indicator in the menu bar + floating Orb Rail. Zero clutter.
2. **The Staging Pill (`NSPanel`):** Floating, non-activating pill that never steals keyboard focus. Displays 1-line staged actions (`Drafted email to Jake + Q4_Deck.pdf  [Opt+Tab: Send]  [Esc: Dismiss]`).
3. **Expanded Command Card (`Opt+Space` or Menu Bar Click):** Reachable anytime from any app or full-screen Space. Contains:
   - **Top:** Optional text & voice input bar (pre-loaded with live active window, URL, clipboard, and Finder context).
   - **Middle:** Live Feed, readable outputs, and Granola-style scratchpad.
   - **Bottom:** Active watched folders, running sub-agent chips, and 1-click **Undo**.
4. **Pin Mode:** Click the pin icon to keep the card floating on top or docked while reading, editing, or taking call notes.

### E. Permanent & Temporary Sub-Agents (User-Created)
Users create and name agents in three ways:
1. **Voice-to-Hire:** *"Create a permanent agent named Fred. His job is scraping any website I drop him on into a CSV on my Desktop."* → 1-tap approval card → Fred's orb appears on the rail instantly.
2. **10-Second `+` Card:** Set Name, Orb Color/Icon, Plain-English Role, Allowed Tools/Scope, and Lifespan.
3. **Direct `SOUL.md` Editing:** Power users can edit plain-text agent files in VS Code/Cursor with instant hot-reload.

| Class | Lifespan | Identity & Memory | Best Use Cases |
|---|---|---|---|
| **Permanent ("The Staff")** | Persists across reboots | Own `SOUL.md`, `MEMORY.md`, `policy.json`, `orb.json`, `skills/` | Folder-pinned specialists (`/Taxes`, `/Codebase`), Web Scraper (`Fred`), Research Analyst (`Maya`) |
| **Temporary ("Ephemeral")** | Single job (auto-cleans after TTL) | Dynamic mini-`SOUL.md` + task scratchpad | Parallel batch research, heavy PDF parsing, isolated experiments |

### F. OpenClaw-Grade Local Autonomy
- **Self-Writing Skills (`~/.squaddive/skills/`):** If an agent lacks a tool for a recurring task (e.g., parsing a weird bank CSV), it writes, tests, and saves a local Python/Bash script to reuse in 200ms next time.
- **Plain-Text Identity & Memory (`SOUL.md` & `MEMORY.md`):** Human-editable Markdown files instead of opaque cloud memory.
- **Proactive Heartbeat:** Periodic cron + event loop (e.g., 8:30 AM morning brief, 2-minute pre-call context staging, calendar conflict alerts).
- **Desk + Pocket Continuity:** Optional lightweight Telegram/WhatsApp bridge wired to the exact same local daemon so you can text your Mac while away from your desk.

---

## 3. The 45-Second Demo Script (Zero Chat Box)
*Cast: **Fred** (Scraper), **Maya** (File Analyst), **Chief of Staff** (Always Listening).*

1. **0:00 – 0:10 | Drag-to-Web (Zero Words):** On a dense directory/listings webpage, grab **Fred's orb** from the screen edge and drop him onto the browser. Fred pulses for 2 seconds and drops a clean `listings.csv` onto the Desktop.
2. **0:10 – 0:20 | Call by Name (Hands Off):** Switch to a second tab. Say out loud: *"Fred, grab this page too and append it to the same sheet."* Fred's orb flashes *"Appended 24 rows."*
3. **0:20 – 0:35 | Drag-to-Folder + Voice:** Switch to Finder (`/Deal_Room` with 30 PDFs and the new CSV). Drag **Maya's orb** onto the folder icon. Say: *"Maya, find every mention of pricing or deadlines in here and pull the outliers."*
4. **0:35 – 0:45 | The Payoff:** Go back to browsing—zero waiting. Five seconds later, the translucent Staging Pill slides in: `Maya: Found 6 pricing terms + 1 conflict in Contract_v2.pdf  [Opt+Tab]`. Hit `Opt+Tab` to expand the clean summary with clickable file links. **Never opened a single chat window.**
