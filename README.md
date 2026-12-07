# Friday

A native macOS agent that operates your Mac for you: faster than you can, without screenshots wherever possible.

- **Hands:** in-process AppleScript/JXA, the Accessibility tree, menu-bar navigation, shell, and vision (screenshot + mouse/keyboard) as the fallback.
- **Brain:** Claude, with Opus 5.5 by default.
- **Safety:** a deterministic gate. Irreversible actions wait for ⌥↩; a short hard-deny list holds in every mode.
- **Interface:** a Liquid Glass command bar (⌃⌥Space) and a HUD under the menu bar.
- **The Crew:** named agents (Friday, Fred, Maya, Atlas, plus your own) on a draggable, dockable orb rail.
  - Click an orb to talk to that agent.
  - Drag an orb onto any folder, file, browser tab or window.
  - Hand work to several agents at once.
- **Voice:** hold Right ⌥ and talk. Transcription runs on-device (Parakeet), and replies can be spoken.
- **Works like Claude Code:** a persistent bash shell, background jobs, a file editor, and scripts it writes and runs itself.
- **Chats and canvas (⌃⌥F):**
  - Every agent's sessions with full history: continue any of them, search all chats, attach files.
  - A canvas for PDFs, images, video, web pages, documents and artifacts.
- **Memory:**
  - Dated logs per agent.
  - A shared knowledge graph.
  - Nightly "dreaming" that consolidates what the agents learned.
  - Optional private memory per agent.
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
