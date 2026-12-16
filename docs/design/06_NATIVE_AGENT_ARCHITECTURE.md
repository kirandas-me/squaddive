# 06 — Native Mac Agent: Architecture, Results & Roadmap

> **Direction change (2026-12-06).** SquadDive is now a **general-purpose agent that operates the whole Mac natively, faster than the user can**. It is no longer scoped to the folder/scraper demo of docs 01–05.
> - Where this doc and docs 02–04 disagree, this doc wins.
> - The named-orb crew and living folders become *features built on this engine*, not the engine itself.
>
> Code: [`app/`](../../app). Screenshots: [`docs/ui-shots/`](../ui-shots).

---

## 0. v0.2 — what's new (2026-12-06)

| Area | What shipped | Verified |
|---|---|---|
| **Voice** | Hold Right ⌥ to talk; on-device Parakeet v3 (FluidAudio) transcription; voice-reactive ring + waveform HUD; name routing ("Maya, …"); spoken replies with the best installed system voice; auto-picks the built-in mic over Bluetooth to avoid headset mode | Synthetic speech transcribed word-perfect in **172 ms** after first load; routed to the named agent |
| **Streaming** | SSE client that rebuilds content blocks verbatim (thinking signatures included); each tool starts the moment its input finishes streaming; `eager_input_streaming` on custom tools; live text + progress notes in the HUD | Multi-turn runs with cache reads of ~10k tokens; 1–3 s model turns |
| **Crew** | Named agents in `~/.squaddive/agents/<id>/` (`agent.json` + `SOUL.md` + `MEMORY.md`): SquadDive (chief), Fred (web), Maya (files/research), Atlas (engineer). Per-agent model/effort/trust/tool allowlist. Route by name, voice or click. `delegate` runs crew members **in parallel**, each in its own HUD pill. `remember` writes durable memory | Maya + Atlas launched concurrently from one delegation turn |
| **Crew Dock** | Glass rail of orbs; drag anywhere; snaps to any edge (vertical/horizontal); auto-hide to a glowing sliver; hide with ⌃⌥D; right-click menu. Drag an orb out → ghost orb follows the cursor, the target under it (Finder item/folder, Desktop, browser tab, any window) glows in the agent's color with a caption; drop → ripple + glass bubble with target-specific suggestions; type, click a chip, or hold ⌥ and speak | Screenshots: `docs/ui-shots/01–09` |
| **CLI like Claude Code** | Claude's built-in `bash` tool with a persistent working directory (10-min timeout); `start_job` / `job_output` / `stop_job` for long-running processes; built-in `str_replace_based_edit_tool` with automatic backups to `~/.squaddive/backups/` | `cd` persisted across calls; a Python script was written and run in a single step |
| **Goals** | `/goal <objective>` or "Goal: …": criteria → plan → execute → verify; `update_goal` / `complete_goal(done|blocked, evidence)`; nudged to continue if it stops early; up to 300 steps / 60 min; log in `~/.squaddive/goals/` | Completed a write-and-verify goal in 10 s; reported "blocked" honestly when a write was declined |
| **Loops** | `schedule_loop` tool, `/every 30m …`, `/daily 09:00 …`, Automations tab; runs in its own pill; results logged | Natural-language request became a 2-hour loop for Atlas |
| **Workflows** | `save_workflow` turns a working procedure (+ optional script) into a skill, runnable as `/name` | — |
| **Extensions** | MCP client (stdio + Streamable HTTP, tools exposed as `mcp__server__tool`, annotations respected by the gate), one-click import from Claude Desktop / Claude Code; skills (`SKILL.md`, incl. `~/.claude/skills`) via `load_skill`; Claude Code–style plugins (skills, agents, `.mcp.json`) from a git URL or folder | Picked up the user's 14 Claude Code skills; shown in `/` menu and Settings |
| **Policy** | Extended to bash/jobs, file edits (home-folder OK, credentials folders blocked), MCP tools (read-only/destructive hints + risky words); shell parser understands loops/conditionals, heredocs and `--version` checks; writes into `~/.squaddive/` allowed | — |

### v0.3 — Mission Control (Task Board)
- **Board:** a kanban window (⌃⌥T, dock button, `/tasks`) with Inbox → To Do → Scheduled → Running → Needs You → Done.
  - Drag cards between columns, or drop a card on an agent's avatar to assign it.
  - Approve or deny a running task's action right on its card.
  - Each card has a menu for assign, schedule, priority, done and delete, plus its run history.
- **Scheduling:** run now, once at a time ("in 45m", "17:30", a date), or recurring (every N minutes, daily at HH:mm, chosen weekdays).
  - The scheduler runs due tasks with their agent, up to 3 at once.
  - Recurring tasks reschedule themselves.
  - Your own to-dos come due as reminders: a HUD pill, a sound, then a move to the Inbox.
- **Agent tools:** `create_task`, `list_tasks`, `update_task`, `run_task`, `delete_task`, `show_task_board`. SquadDive turns a one-sentence plan into assigned, scheduled tasks (verified: 4 tasks, correct owners and times, one run immediately).
- **Migration:** loops became recurring tasks (`loops.json` migrates automatically). `/every` and `/daily` create board tasks; `/task <title>` adds a to-do.
- **Isolated test data:** `SQUADDIVE_DATA_DIR` points tests at a separate folder.

### Known gaps after v0.2
- **Keychain prompts on dev builds:** a dev build signed with the self-signed identity still prompts for Keychain access once per rebuild ("Always Allow" sticks until the next build). Developer ID signing removes this.
- **Remote MCP auth:** remote MCP servers support static headers only (no OAuth yet). MCP server→client requests (sampling, elicitation) are ignored.
- **Drop targets:** detection uses AX (Finder items), AppleScript (Finder windows, Chrome/Safari tabs) and CGWindow (any app). Dropping on a specific element inside other apps targets the whole window.
- **Spoken replies:** these use the system voice; on-device Kokoro/PocketTTS would sound more natural.

## 1. What exists today (v0.1, working)

A single native Swift app (`SquadDive.app`) that lives in the menu bar.

| Layer | What it does |
|---|---|
| **Command bar** | Summoned with ⌥Space or ⌃⌥Space. A Liquid Glass input that takes focus without activating SquadDive, so your app stays frontmost. Follow-ups within 5 minutes continue the same conversation. |
| **HUD pill** | Sits under the menu bar and never steals focus. Shows live steps with timings, the Thinking Orb in rotating HUD rings, and a light beam orbiting the edge while SquadDive works. Approval cards show the **exact payload**. Results auto-dismiss. |
| **Brain** | Claude over raw HTTPS (there is no Swift SDK): Opus 5.5 by default, Sonnet or Haiku 5.5 selectable. Adaptive thinking with progress updates, server-side refusal fallbacks, and a prompt cache on the system prompt and tools. |
| **Hands** | In-process AppleScript/JXA, the Accessibility tree (read, press, set value, focus, select), menu-bar paths, `open`, shell, clipboard. The computer toolset (screenshot, click, type, key, scroll, zoom) is the fallback. |
| **Policy gate** | Deterministic code runs before every tool call. No model judgment is involved. |
| **Context** | Front app, window title, browser URL, running apps and clipboard go with each command. **The clipboard is redacted when it looks like a secret.** |
| **Dev modes** | `--selftest` benchmarks the hands. `--run "<cmd>"` runs one task headlessly with a timed trace. `--demo-ui` screenshots every UI state. |

### Hands, in the order the agent is told to prefer them

1. **Programmatic:** `run_shell`, `run_applescript`, `open`, `menu`. Nearly instant, and immune to UI layout.
2. **Accessibility tree:** `ax_snapshot` then `ax_act`. Reads and operates any native app, plus web content in Chrome/Safari/Electron, with no pixels involved.
3. **Vision:** `computer_toolset_20260801` (screenshot + mouse/keyboard), only for canvas apps and custom-drawn UIs. SquadDive's own HUD is excluded from screenshots.

### Safety model (kept deliberately small)

- **Always blocked, in every mode:**
  - `sudo`
  - Keychain dumps
  - Disabling SIP or Gatekeeper
  - Disk erase, and `rm -rf ~` or `/`
  - Typing into password fields
  - Scripts that request admin rights
- **"Ask before irreversible actions" (default):** the following wait for one keystroke (⌥↩), and the card shows the real recipient, command or script:
  - Sending, deleting or trashing
  - Purchase- or submit-like presses and clicks (checked by hit-testing the actual element under the click)
  - State-changing shell commands
- **"Full autonomy":** everything except the always-blocked list runs immediately.
- **Untrusted content:** text in web pages, emails and files is treated as data. The system prompt says so, and the gate enforces it regardless of what the model says.

---

## 2. Measured on this Mac (M4, macOS 27.2)

| Operation | Time |
|---|---|
| Read Finder's UI tree | **17–34 ms** |
| Read Chrome's full page tree (350 elements) | **88–91 ms** |
| Find and press a menu-bar item | **14–17 ms** |
| AppleScript in-process (warm) | **0–90 ms**, vs 150 ms–2.7 s via `osascript` |
| Full-screen screenshot (1456 px JPEG) | **67–163 ms** |
| Shell command | **~130 ms** |
| Claude model turn (Opus 5.5, effort low, cached prompt) | **0.8–2.2 s** (5 s when planning 10 actions) |
| Local speech-to-text (Parakeet v3), 3–5 s command | **~50 ms**, 0% WER on synthetic speech |

### End-to-end tasks (headless, with trace)

| Task | Hands used | Result | Agent time* | Cost |
|---|---|---|---|---|
| Free disk space and battery | shell | Correct (desktop Mac, no battery) | ~1.5 s | $0.039 |
| Running apps and Chrome page title | AppleScript | Correct | ~8 s (first-time Automation prompt) | $0.008 |
| Compute 1234 × 5678 **with Calculator's buttons** | open → AX read → 10 presses → AX read | **7,006,652**, correct; the 10 presses took ~70 ms total | ~8.5 s, 5 model turns | $0.037 |
| New TextEdit doc with a haiku, unsaved | AppleScript | Correct | ~3.5 s plus app launch | $0.008 |
| Move a Desktop file to Trash | AppleScript, **gated** | Approval requested, declined, file untouched, honest reply | 2.6 s | $0.008 |

\* Excludes one-time macOS prompts (Keychain, Automation). Those happen once per app thanks to the stable signing identity.

**Takeaway:** the hands are effectively free (milliseconds), and **model turns are the whole latency budget**. Every speed win from here comes from fewer and faster model turns (§4.1–4.3).

---

## 3. Key decisions (and why)

| Decision | Why |
|---|---|
| **One Swift process, no Bun daemon** (reverses doc 02/04) | Every capability is one function call away. One signed binary owns all permissions, so the TCC attribution risk is gone. AppleScript in-process is 10–100× faster than spawning. The Bun + sqlite-vec spike (S6) still works if a sidecar is ever needed. |
| **AX before vision** | Pressing 10 Calculator buttons via AX took ~70 ms. The same through screenshots would be 10+ model turns. AX also works on background windows and doesn't move the cursor. |
| **Approval payloads shown verbatim** | An injected document can make the model *describe* an action dishonestly. It can't change the bytes on the card. |
| **Local self-signed signing identity** ("SquadDive Local Dev") | Ad-hoc signatures change every build, so macOS revoked Accessibility, Screen Recording and Keychain access each time. The stable identity's designated requirement survives rebuilds. |
| **Key stored in Keychain, re-saved by SquadDive** | An item created by `security` made macOS prompt on every read (11–23 s). After SquadDive takes ownership, reads take 0.01 s. |
| **Opus 5.5 at effort `low`** | Fast enough for interactive work; Sonnet and Haiku are one click away in Settings. |

---

## 4. Roadmap to "next-level JARVIS" (ordered by impact)

### 4.1 Voice: talk to it, hear it answer
- **Push-to-talk** (hold a key) using FluidAudio Parakeet; S5 measured ~50 ms per command. The Thinking Orb switches to its `listening` state with a voice-reactive ring (libraries.dev Voice Ring is MIT and macOS 14+, but needs Xcode to compile its Metal shaders).
- **Spoken replies** (optional, short) with FluidAudio Kokoro/PocketTTS, which runs on-device.
- Built-in mic by default, to avoid degrading AirPods into headset mode (see doc 04 C4).

### 4.2 Streaming and speculative execution
- Stream the Messages API (SSE) so the HUD shows progress tokens live.
- Start executing each `tool_use` block as soon as its JSON input completes, instead of waiting for the whole response.
- Expected: a 30–50% cut in perceived latency on multi-tool turns.

### 4.3 Skills: learn once, replay in milliseconds
- After a successful task, distil the action trace into a parameterised **skill** stored in `~/.squaddive/skills/` (for example, "add event to Calendar", "export Keynote to PDF").
- Next time, the model calls `run_skill(name, args)` in **one turn** instead of rediscovering the UI.
- Per-app "quirks" memory (AX ids, menu paths, which hand works) goes into a compact `MEMORY.md` included in the cached prompt.
- This is where "faster than the user" becomes true for routine work.

### 4.4 Parallel and background execution
- Independent sub-tasks run concurrently (several AX/AppleScript calls per turn already work).
- Operate background windows via AX without stealing focus.
- For vision tasks, a virtual display so the user's screen and cursor are never touched.
- Cursor-yield kill-switch: physical mouse movement pauses any vision run within 10 ms.

### 4.5 Deeper browser control
- AX already reads Chrome page content.
- Next: a companion Chromium extension (DOM-level reads and actions, page JS) for speed and reliability on complex web apps. CDP into the real profile is blocked since Chrome 136.

### 4.6 Proactive layer (the original "Stage, don't interrupt")
- Watchers: folders (the living-folders idea from docs 01–03), calendar (pre-meeting briefs), mail (follow-up drafts), downloads.
- Results arrive as **staged pills**, approved with ⌥↩.

### 4.7 The Crew (the original orb UX, on top of this engine)
- Named sub-agents (Fred, Maya…) as glass orbs on a rail.
- Drag an orb onto a window, folder or file to set its target.
- Each orb is a `SOUL.md` plus tool allowlist plus model slot, running on the same hands and policy gate.

### 4.8 Reliability and trust
- **Undo journal:** APFS clone before any file change; one-click Undo in the HUD.
- **Multi-display:** screenshots and coordinates for the display under the target window.
- **Eval suite:** 50 scripted tasks across Finder, Mail, Calendar, Chrome, Notes, System Settings, Slack and Numbers. Track success rate, median time, and time vs a human baseline. Run nightly against prompt and model changes.
- **Cost meter** per task and per day, with daily caps (the API cost is already shown in the HUD).

### 4.9 Distribution (when ready)
- Developer ID signing, notarization, Sparkle updates, BYOK onboarding, and a permissions wizard.
- Direct DMG only: App Store sandboxing would block the hands.

---

## 5. Known gaps in v0.1

- **Non-streaming responses:** the HUD updates per model turn, not per token.
- **Main-display only:** screenshots and clicks cover only the main display.
- **No voice yet:** the STT pipeline is proven (S5) but not wired in.
- **Heuristic risk detection:** the risky-word list for AppleScript, AX presses and clicks is heuristic. Autonomous mode trusts the user's choice.
- **Synchronous AppleScript:** it runs on the main thread, so a long script freezes the HUD animation until it returns. Move it to a dedicated OSA thread.
- **No undo journal, skills or memory yet** (§4).

---

## 6. Developer workflow

```bash
cd app && ./scripts/build-app.sh            # builds + signs build/SquadDive.app ("SquadDive Local Dev")
open build/SquadDive.app                        # run it (menu bar ◉, ⌥Space / ⌃⌥Space)
open -n -W --stdout /tmp/t.txt build/SquadDive.app --args --selftest
open -n -W --stdout /tmp/t.txt --env SQUADDIVE_TRACE=1 build/SquadDive.app --args --run "your command"
open -n -W --stdout /tmp/t.txt build/SquadDive.app --args --demo-ui   # saves ~/.squaddive/ui-shots/*.png
```

Launch via `open`, not by running the binary directly, so macOS attributes permissions to SquadDive.app rather than your terminal.
