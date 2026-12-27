# 07 — Feature Parity: SquadDive vs Claude and OpenClaw

Status as of 2026-12-06 (after the autonomy, vault and channels pass; see the end of this doc).

- ✅ **Shipped and verified:** exercised end-to-end in a real run.
- 🟡 **Shipped, partial or not yet verified live.**
- ❌ **Not built.**

## Conversations and interface

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Chat window with full history | ✓ | ✓ | ✅ | Per-agent sessions saved with transcript and raw API history; continue any session |
| Multiple sessions per agent; search; rename/delete | ✓ | partial | ✅ | Sidebar grouped by date; full-text search across all chats |
| One main window (chats central; tasks, memory, agents, settings in the sidebar) | ✓ | ✓ | ✅ | ⌘1–4, ⌘, ; real menu bar and Dock icon while it is open; collapsible sidebar |
| Quick launcher (hotkey bar) | — | — | ✅ | ⌥Space / ⌃⌥Space command bar, HUD pills |
| Streaming replies, live tool steps | ✓ | ✓ | ✅ | Tools start as soon as their input finishes streaming |
| File attachments (images, PDFs) | ✓ | ✓ | ✅ | Sent as content blocks; other files passed as paths for tools |
| Office documents sent to the model directly | ✓ | partial | 🟡 | Agents read them with tools (textutil, python), not as native blocks |
| Canvas / artifacts (HTML, Markdown, SVG) | ✓ | ✓ (Live Canvas) | ✅ | `create_artifact`, rendered in WebKit |
| Canvas viewers: PDF, image, video/audio, web, code, Office/iWork | partial | partial | ✅ | Dedicated viewers: CSV/TSV/XLSX grid (sort, filter, sheets, column stats), DOCX/DOC/RTF/ODT page, PDF (pages, find, thumbnails), image (zoom, frames), media info, code (line numbers, highlighting, JSON pretty); Quick Look for the rest |
| Editing artifacts in place / version history | ✓ | partial | ❌ | |
| Projects (shared files and instructions) | ✓ | — | 🟡 | Per-agent SOUL.md and folders cover part of this; no project object |
| Markdown rendering in chat | ✓ | ✓ | 🟡 | Inline Markdown in chat; full Markdown (tables, headings) in the canvas |

## Agency

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Native Mac control (AX tree, AppleScript, menus) | partial | partial | ✅ | 14–90 ms UI reads; in-process AppleScript |
| Computer use (screenshots + mouse) | ✓ | ✓ | ✅ | `computer_toolset_20260801`; SquadDive's own UI excluded from screenshots |
| Shell like Claude Code (persistent cwd, background jobs) | ✓ | ✓ | ✅ | Built-in `bash`, `start_job` / `job_output` |
| File editor tool with backups | ✓ | partial | ✅ | Built-in `str_replace_based_edit_tool` |
| Writes and runs scripts | ✓ | ✓ | ✅ | `~/.squaddive/scratch` |
| Browser control in the user's real browser | ✓ (Claude in Chrome) | ✓ | 🟡 | Tabs verified. Read/act/JS needs Chrome's "Allow JavaScript from Apple Events" toggle |
| Dedicated automation browser (CDP, separate profile) | — | ✓ | ✅ | `browser: "agent"`: own headless Chrome profile in `~/.squaddive/browser-profile`, real mouse/keyboard input, screenshots, PDF export; `show` makes it visible for sign-ins |
| Web search and web fetch | ✓ | ✓ | 🟡 | Anthropic server tools wired in; not yet exercised live |
| Named sub-agents with identity | ✓ (subagents) | ✓ | ✅ | Crew with SOUL/MEMORY, models, trust, tool allowlists |
| Temporary parallel sub-agents | ✓ | ✓ | ✅ | `spawn_subagents` (up to 6), available to every agent |
| Delegation between agents | — | ✓ | ✅ | `delegate`, runs in parallel |
| Goal mode (work until verified done) | partial | ✓ | ✅ | `/goal`; criteria → plan → verify → complete/blocked; an independent Haiku verifier must agree before a goal closes |
| Plan mode (approve a plan before acting) | ✓ | — | ❌ | |
| Undo / checkpoints | ✓ (Code checkpoints) | — | ✅ | File-level undo per run (editor, rm/mv/cp/mkdir, redirects). AppleScript-driven changes not covered |
| Context compaction for very long sessions | ✓ | ✓ | ✅ | Server-side `compact_20260112`; system prompt pinned per conversation so the cache survives; huge tool outputs archived to `~/.squaddive/tool-output`. Verified: a ~170K-token conversation compacted to a 705-character summary; the next turn cost 469 input tokens and still recalled a fact from the start |
| Restart recovery | ✓ | ✓ | ✅ | Run ledger + per-step checkpoints; interrupted chats, goals and tasks resume on launch. Verified: killed with `kill -9` after 2 of 4 files; on relaunch it checked, made only the missing 2, and passed the goal check |
| Loop guard | ✓ | ✓ | ✅ | Identical call + identical result: note at 3, refused at 6 |
| Use a Claude / ChatGPT subscription | ✓ | ✓ | ✅ | `coding_agent` runs the official `claude` / `codex` CLIs under the user's own login (no token handling) |
| Image generation | ✓ (partial) | via skills | ❌ | |

## Memory

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Durable memory file per agent | ✓ | ✓ (MEMORY.md) | ✅ | `remember` |
| Dated daily memory per agent | — | ✓ | ✅ | `agents/<id>/memory/YYYY-MM-DD.md` |
| Shared knowledge graph | — | partial | ✅ | Evolving and temporal. After conversations, a cheap model extracts people, places, plans and preferences. Relations carry since/until, confidence and source. A new exclusive fact (moved city, new job) supersedes the old one and keeps it as history. Aliases are resolved. Unused weak facts fade. Every change is logged. Memory page: force-directed map, list and history. `recall`, `kg_upsert` |
| Background consolidation ("dreaming") | ✓ (memory synthesis) | ✓ | ✅ | Core memory and dream journal; verified cross-agent recall |
| Private memory per agent | — | — | ✅ | Lock toggle in Settings › Crew |
| Learning from corrections | ✓ | ✓ | ✅ | Agents save “always/never…” as learned rules in SOUL.md; a background Sonnet review after corrections catches missed rules and adds lessons to installed skills; backups kept |
| Bounded always-loaded memory | — | ✓ | ✅ | MEMORY.md capped at 4,000 characters; the agent must consolidate when full; recency/usage ranking for search; dreaming edits with backups and restore |

## Automation

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Scheduled and recurring tasks | ✓ | ✓ (cron/heartbeat) | ✅ | Mission Control board, `create_task`, reminders; unattended runs see the previous result and may reply `[SILENT]`; optional `check_script` pre-check skips the model when nothing changed |
| Task board with assignment | — | — | ✅ | Kanban; drag to agents |
| Workflows saved as commands | ✓ (slash commands) | ✓ (skills) | ✅ | `save_workflow` → `/name` |
| Hooks (run scripts on events) | ✓ | ✓ | 🟡 | Webhooks and `wait_for`; no local event-hook scripts yet |
| Proactive watchers (folders, mail, calendar) | — | ✓ | 🟡 | Loops/tasks, `wait_for` (file, url, process, command, job, webhook) |
| Programmable dashboard | — | — | ✅ | Empty by default. 17 widget kinds, from metric, list, events, checklist, chart and counter to html. Sources: agent prompt (optionally on a cheaper model), sandboxed script, URL JSON, MCP tool, or push. 16 recipes. `dashboard` tool, `/api/widgets` (bearer token), and the `SquadDive --mcp` stdio server for outside agents. Verified by `--personal-probe` and `--live-personal-probe` |
| Proactive heartbeat | — | ✓ | ✅ | Every 60 min by default on Haiku, with quiet hours: meeting prep, travel, stale widgets, due tasks, `notify` without repeats; `[SILENT]` when there's nothing to do. Off switch and interval in Settings › Proactive |
| Reminders and alarms | — | ✓ | ✅ | `reminders` tool: one-off or repeating (hourly, daily, weekdays, weekly, every N minutes inside a time window). Alarms ring until stopped or snoozed; any reminder can run an agent prompt |
| Incoming webhooks | — | ✓ | ✅ | `POST /hook/<name>` on 127.0.0.1 with a per-hook token; wakes an agent with the payload as data, or records it for `wait_for kind=webhook`; optional cloudflared tunnel |

## Extensibility

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| MCP servers (stdio) | ✓ | ✓ | ✅ | Claude Desktop/Code import |
| MCP over HTTP | ✓ | ✓ | 🟡 | Static headers only; OAuth not supported |
| Skills (SKILL.md) | ✓ | ✓ | ✅ | Includes `~/.claude/skills` |
| Self-improvement | — | ✓ | ✅ | `self_improve`: agents edit their own SOUL.md, role and tone, and write skills; every change is backed up and can be rolled back; the chief can edit the crew. Nightly reflection during quiet hours |
| Plugins (skills + agents + MCP) | ✓ | ✓ (ClawHub) | 🟡 | Install from git/folder; no marketplace |

## Voice and presence

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Voice input | ✓ | ✓ | ✅ | Push-to-talk, on-device Parakeet, ~170 ms |
| Neural voice output | ✓ | ✓ | ✅ | On-device Phonon 31m, 21 ms to first audio |
| Wake word / always-on listening | — | ✓ | 🟡 | “Hey SquadDive” / “Hey <agent>”, on-device Apple speech; off by default (Settings › General); not yet tested with a live microphone |
| Per-agent voice and tone | — | partial | ✅ | Agent options: neural voice, tone line added to the prompt, autonomy and sandbox overrides |
| Messaging channels (Telegram, WhatsApp, Slack, iMessage) | — | ✓ | 🟡 | Telegram (long poll), iMessage/SMS (Messages database + AppleScript, needs Full Disk Access), Slack (Socket Mode), Twilio SMS/WhatsApp and voice calls (signed webhooks). Pairing codes: strangers get a code and wait for approval; the owner pairs with a one-time code. Guests run ask-first with the strict sandbox and no vault. Pairing and webhooks verified by `--gateway-probe`; live channels need the user's tokens |
| Agents message you (notify when done, call you) | — | ✓ | 🟡 | `send_message`; paired contacts run without asking, unpaired recipients always ask |
| Mobile companion / multi-device | ✓ | ✓ | ❌ | |
| System notifications | ✓ | ✓ | ✅ | `notify` tool and reminders post macOS notifications (optionally spoken); a log stops the heartbeat repeating itself |
| People and face recognition | — | — | 🟡 | People page and `people` tool: relation, details, aliases, birthday, contacts; mirrored into the knowledge graph and the prompt. Faces: Vision face detection plus image feature prints from the user's photos, matched with a confidence level; all on-device. Not yet measured on real faces (`SQUADDIVE_FACE_DIR` in the probe tests held-out photos); a dedicated face-embedding model would be more accurate |

## Safety

| Feature | Claude | OpenClaw | SquadDive | Notes |
|---|---|---|---|---|
| Permission prompts for risky actions | ✓ | partial | ✅ | Deterministic gate; payload shown verbatim |
| Prompt-injection boundary | ✓ | partial | ✅ | Prompt plus gate; clipboard secret redaction; web page text wrapped as `<untrusted_web_content>` |
| OS sandbox for agent-run code | ✓ (sandboxed bash) | Docker option | ✅ | Seatbelt (`sandbox-exec`) on every agent shell command and job. Guarded (default): no reading Keychains, cookies, saved browser logins, Messages or the vault index; no writing login items, ~/.ssh or SOUL.md. Strict: working folder only, no internet. Verified by `--selftest` probes |
| Vault for confidential information | partial | partial | ✅ | Keychain-backed; agents list and *use* items (fill a field, `$VAULT_NAME` in shell) but never read them; values scrubbed from all tool output; site/app and per-agent limits; Touch ID to reveal. Verified by `--vault-probe` |
| Default autonomy | — | — | ✅ | Full autonomy by default; hard-deny list, sandbox and vault still apply |
| Skill and plugin vetting | — | partial | ✅ | Dangerous findings (remote script piping, obfuscation, credential reads, reverse shells, invisible characters, prompt injection, paste/webhook drops, vault references) block agent installs and move them to ~/.squaddive/quarantine |
| Prompt checks | — | — | ✅ | `SquadDive --prompt-check`: every agent's prompt and tools — size, real token count, duplicate tools, tools mentioned but missing, secret leaks, memory over its limit |

## Next up (proposed order)

1. MCP OAuth (HTTP servers that need a sign-in).
2. Plan mode.
3. Local event hooks (folder, mail, calendar triggers).
4. A dedicated on-device face-embedding model (more accurate than generic feature prints).
5. In-place artifact editing.
6. Live tests of each channel with real tokens, and of the wake word with a microphone.

## What we took from OpenClaw, Hermes Agent and OpenBot

Read-only study of the three projects (2026-12-06). Adopted now:

- **Cache discipline** (all three): the system prompt is pinned per conversation; memory saved mid-conversation arrives as a `<memory_update>` note in the next user turn; date/time already lives in the user turn.
- **Independent finish check** (Hermes goal judge, OpenBot finish check): a cheap model must agree a goal is done, with the "fewer items is not done" and "one failed try is not blocked" rules. Fails open after two rejections.
- **Loop guard** (OpenClaw loop detection, Hermes guardrails): steer through the tool result instead of killing the turn.
- **Tool-output caps** (Hermes, OpenClaw): head + tail in context, full text on disk with a pointer.
- **Cheap scheduled work** (Hermes wake gate, OpenBot `checkScript`, OpenClaw `NO_REPLY`): pre-check scripts, `[SILENT]`, previous-result carry-over, unattended preamble.
- **Subscriptions the legitimate way** (OpenBot, OpenClaw CLI runtime): run the unmodified `claude` / `codex` CLIs; SquadDive never reads or forwards their tokens and strips its own API key from their environment. Hermes' and OpenClaw's token-impersonation paths were deliberately not copied.
- **Untrusted-content markers** (OpenClaw): web page text is labelled as data.

OpenBot was read again for the new design (2026-12-27), for ideas only, because its licence is noncommercial. Not adopted: an event store in
SQLite, threads and tabs, and workflow graphs. SquadDive keeps one conversation per agent.
