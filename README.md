# Friday

A native macOS agent that operates your Mac for you: faster than you can, without screenshots wherever possible.

- **Hands:** in-process AppleScript/JXA, the Accessibility tree, menu-bar navigation, shell, and vision (screenshot + mouse/keyboard) as the fallback.
- **Brain:** Claude, with Opus 5.5 by default.
- **Autonomy with guard rails:** full autonomy by default (or ask-first per agent). A short hard-deny list, a Seatbelt sandbox on every shell command, and a Vault for passwords and keys hold in every mode.
- **Vault:** passwords, API keys and cards in the Keychain. Agents fill them into fields or pass them to commands as `$VAULT_NAME`, and never see the values.
- **Interface:** a Liquid Glass command bar (⌃⌥Space) and a HUD under the menu bar.
- **The Crew:** named agents (Friday, Fred, Maya, Atlas, plus your own) on a draggable, dockable orb rail.
  - Click an orb to talk to that agent.
  - Drag an orb onto any folder, file, browser tab or window.
  - Hand work to several agents at once.
- **Voice:** hold Right ⌥ and talk, or say “Hey Friday” (optional wake word). Transcription runs on-device, and replies are spoken in each agent's own voice and tone.
- **Channels:** reach the crew from Telegram, iMessage/SMS, Slack, WhatsApp or a phone call (Twilio), with pairing codes for anyone new. Agents can message or call you when work is done. Incoming webhooks wake agents from other apps.
- **Dashboard:** empty until your agents fill it. Widgets keep themselves fresh from an agent prompt, a script, a URL, an MCP tool or a push. Built-ins cover weather, notes, activity, reminders and people; ready-made agent widgets cover meetings with prep, flights, fare tracking, hotels, food, social notifications, feeds, inbox, to-dos and water. Anything else can be a custom HTML widget. Other agents can program it through the local API or `Friday --mcp`.
- **Proactive:** a heartbeat (hourly by default, on a cheap model) checks what's coming up, preps meetings, fixes stale widgets and nudges you with notifications. Reminders and alarms repeat and can run an agent when they fire.
- **People:** friends and family, with how they relate to you and anything worth knowing. Faces are learned from photos you add (Vision, on-device) and recognised in photos, on screen or from the camera.
- **Self-improving:** agents edit their own SOUL.md and write skills (`self_improve`, with backups and rollback). A nightly reflection reviews each agent's work and improves it.
- **Works like Claude Code:** a persistent bash shell, background jobs, a file editor, and scripts it writes and runs itself.
- **Chats and canvas (⌃⌥F):**
  - Every agent's sessions with full history: continue any of them, search all chats, attach files.
  - A canvas with dedicated viewers for spreadsheets (CSV/XLSX), Word documents, PDFs, images, video, code, web pages and artifacts.
- **Memory:**
  - Dated logs per agent.
  - A shared knowledge graph.
  - Nightly "dreaming" that consolidates what the agents learned.
  - Optional private memory per agent.
  - Learns from corrections: "always…/never…" become lasting rules.
- **Undo:** one click or ⌃⌥Z reverses an agent run's file changes.
- **Browser and web:**
  - Control tabs and pages in your own browser.
  - Friday's own background Chrome (separate profile, headless) for research and automation, with screenshots and PDF export.
  - Web search and web fetch.
- **Coding agents on your subscription:** hand big code tasks to Claude Code or Codex (the official CLIs, under your own login).
- **Long sessions:** server-side context compaction, a cache-stable prompt, and a loop guard.
- **Sub-agents:** any agent can spin up temporary helpers that work in parallel.
- **Mission Control (⌃⌥T):** a task board to assign work to agents, schedule it, or set it to recur. Agents plan onto it too.
- **Goals and automation:**
  - `/goal`: work autonomously until an independent check agrees the goal is done.
  - `/every 30m …` and `/daily 09:00 …`: recurring loops that stay quiet when nothing changed, with optional zero-cost pre-check scripts.
  - Saved workflows that rerun with `/name`.
- **Extensible:** MCP servers (stdio and HTTP, importable from Claude), skills (`SKILL.md`, including `~/.claude/skills`), and Claude Code-style plugins.

Checks: `Friday --selftest` (hands and sandbox), `--vault-probe`, `--gateway-probe` (run these with `FRIDAY_DATA_DIR` set to a scratch folder), and `--prompt-check`.

See [`docs/06_NATIVE_AGENT_ARCHITECTURE.md`](docs/06_NATIVE_AGENT_ARCHITECTURE.md) for the architecture, measured results and roadmap, and [`docs/07_FEATURE_PARITY.md`](docs/07_FEATURE_PARITY.md) for the status against Claude and OpenClaw.

**API key:** put `ANTHROPIC_API_KEY=…` in a `.env` file in the project root (git-ignored) or in `~/.friday/.env`. The Keychain is a fallback.

## Build

Requires macOS 14+ on Apple Silicon and Swift 6 (Command Line Tools are enough; Xcode is not required).

```bash
cd app && ./scripts/build-app.sh   # → app/build/Friday.app
open build/Friday.app
```

On first launch, grant Accessibility and Screen Recording in System Settings, and add your Anthropic API key in Settings. The key is stored in the macOS Keychain.

For stable permissions across rebuilds, sign with a consistent identity (`FRIDAY_SIGN_ID`). The build script uses a local "Friday Local Dev" identity when one exists.

## Repository layout

| Path | Contents |
|---|---|
| `app/` | The app (SwiftPM package) |
| `docs/` | Specs, build plan, concept review, architecture |
| `spikes/` | De-risking experiments (local speech-to-text, Bun + sqlite-vec) |
