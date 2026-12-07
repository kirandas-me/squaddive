# 07 — Feature Parity: Friday vs Claude and OpenClaw

Status as of 2026-12-06 (commit after `60f76d5`).

- ✅ **Shipped and verified:** exercised end-to-end in a real run.
- 🟡 **Shipped, partial or not yet verified live.**
- ❌ **Not built.**

## Conversations and interface

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Chat window with full history | ✓ | ✓ | ✅ | Per-agent sessions saved with transcript and raw API history; continue any session |
| Multiple sessions per agent; search; rename/delete | ✓ | partial | ✅ | Sidebar grouped by date; full-text search across all chats |
| Quick launcher (hotkey bar) | — | — | ✅ | ⌥Space / ⌃⌥Space command bar, HUD pills |
| Streaming replies, live tool steps | ✓ | ✓ | ✅ | Tools start as soon as their input finishes streaming |
| File attachments (images, PDFs) | ✓ | ✓ | ✅ | Sent as content blocks; other files passed as paths for tools |
| Office documents sent to the model directly | ✓ | partial | 🟡 | Agents read them with tools (textutil, python), not as native blocks |
| Canvas / artifacts (HTML, Markdown, SVG) | ✓ | ✓ (Live Canvas) | ✅ | `create_artifact`, rendered in WebKit |
| Canvas viewers: PDF, image, video/audio, web, code, Office/iWork | partial | partial | ✅ | PDFKit, AVKit, WebKit, Quick Look |
| Editing artifacts in place / version history | ✓ | partial | ❌ | |
| Projects (shared files and instructions) | ✓ | — | 🟡 | Per-agent SOUL.md and folders cover part of this; no project object |
| Markdown rendering in chat | ✓ | ✓ | 🟡 | Inline Markdown in chat; full Markdown (tables, headings) in the canvas |

## Agency

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Native Mac control (AX tree, AppleScript, menus) | partial | partial | ✅ | 14–90 ms UI reads; in-process AppleScript |
| Computer use (screenshots + mouse) | ✓ | ✓ | ✅ | `computer_toolset_20260801`; Friday's own UI excluded from screenshots |
| Shell like Claude Code (persistent cwd, background jobs) | ✓ | ✓ | ✅ | Built-in `bash`, `start_job` / `job_output` |
| File editor tool with backups | ✓ | partial | ✅ | Built-in `str_replace_based_edit_tool` |
| Writes and runs scripts | ✓ | ✓ | ✅ | `~/.friday/scratch` |
| Browser control in the user's real browser | ✓ (Claude in Chrome) | ✓ | 🟡 | Tabs verified. Read/act/JS needs Chrome's "Allow JavaScript from Apple Events" toggle |
| Dedicated automation browser (CDP, separate profile) | — | ✓ | ❌ | Next for background web work |
| Web search and web fetch | ✓ | ✓ | 🟡 | Anthropic server tools wired in; not yet exercised live |
| Named sub-agents with identity | ✓ (subagents) | ✓ | ✅ | Crew with SOUL/MEMORY, models, trust, tool allowlists |
| Temporary parallel sub-agents | ✓ | ✓ | ✅ | `spawn_subagents` (up to 6), available to every agent |
| Delegation between agents | — | ✓ | ✅ | `delegate`, runs in parallel |
| Goal mode (work until verified done) | partial | ✓ | ✅ | `/goal`; criteria → plan → verify → complete/blocked |
| Plan mode (approve a plan before acting) | ✓ | — | ❌ | |
| Undo / checkpoints | ✓ (Code checkpoints) | — | ✅ | File-level undo per run (editor, rm/mv/cp/mkdir, redirects). AppleScript-driven changes not covered |
| Context compaction for very long sessions | ✓ | ✓ | ❌ | Needed for multi-hour sessions |
| Image generation | ✓ (partial) | via skills | ❌ | |

## Memory

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Durable memory file per agent | ✓ | ✓ (MEMORY.md) | ✅ | `remember` |
| Dated daily memory per agent | — | ✓ | ✅ | `agents/<id>/memory/YYYY-MM-DD.md` |
| Shared knowledge graph | — | partial | ✅ | Entities, relations, `recall`, `kg_upsert` |
| Background consolidation ("dreaming") | ✓ (memory synthesis) | ✓ | ✅ | Core memory and dream journal; verified cross-agent recall |
| Private memory per agent | — | — | ✅ | Lock toggle in Settings › Crew |

## Automation

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Scheduled and recurring tasks | ✓ | ✓ (cron/heartbeat) | ✅ | Mission Control board, `create_task`, reminders |
| Task board with assignment | — | — | ✅ | Kanban; drag to agents |
| Workflows saved as commands | ✓ (slash commands) | ✓ (skills) | ✅ | `save_workflow` → `/name` |
| Hooks (run scripts on events) | ✓ | ✓ | ❌ | |
| Proactive watchers (folders, mail, calendar) | — | ✓ | 🟡 | Loops/tasks only; no event triggers yet |

## Extensibility

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| MCP servers (stdio) | ✓ | ✓ | ✅ | Claude Desktop/Code import |
| MCP over HTTP | ✓ | ✓ | 🟡 | Static headers only; OAuth not supported |
| Skills (SKILL.md) | ✓ | ✓ | ✅ | Includes `~/.claude/skills` |
| Plugins (skills + agents + MCP) | ✓ | ✓ (ClawHub) | 🟡 | Install from git/folder; no marketplace |

## Voice and presence

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Voice input | ✓ | ✓ | ✅ | Push-to-talk, on-device Parakeet, ~170 ms |
| Neural voice output | ✓ | ✓ | ✅ | On-device Phonon 31m, 21 ms to first audio |
| Wake word / always-on listening | — | ✓ | ❌ | Deliberately deferred (privacy, AirPods headset mode) |
| Messaging channels (Telegram, WhatsApp, Slack, iMessage) | — | ✓ | ❌ | Remote control from your phone |
| Mobile companion / multi-device | ✓ | ✓ | ❌ | |
| System notifications | ✓ | ✓ | ❌ | HUD pills and sounds only |

## Safety

| Feature | Claude | OpenClaw | Friday | Notes |
|---|---|---|---|---|
| Permission prompts for risky actions | ✓ | partial | ✅ | Deterministic gate; payload shown verbatim |
| Prompt-injection boundary | ✓ | partial | ✅ | Prompt plus gate; clipboard secret redaction |
| OS sandbox for agent-run code | ✓ (sandboxed bash) | Docker option | ❌ | Seatbelt profile planned |

## Next up (proposed order)

1. Context compaction (long sessions).
2. A dedicated CDP automation browser.
3. Plan mode.
4. Hooks and event triggers (folder, mail, calendar).
5. A Seatbelt sandbox.
6. MCP OAuth.
7. A Telegram/iMessage bridge.
8. System notifications.
9. In-place artifact editing.
