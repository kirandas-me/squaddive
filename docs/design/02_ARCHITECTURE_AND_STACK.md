# 02 — System Architecture, Stack & Model Adapters
> **Rename-Ready Convention:** Keep the working codename (`SquadDive`) isolated to a single display/config constant (`APP_NAME`, `DATA_DIR`). All internal Swift classes, daemon modules, and protocols must use generic names (`AgentDaemon`, `OrbRail`, `HandsEngine`, `STTEngine`, `ModelAdapter`) and a neutral Xcode Bundle ID (`com.yourname.agentos`) so rebranding takes under 5 minutes.

---

## 1. Tech Stack Decision (macOS Apple Silicon)

Skip Electron and Tauri for v0. Low-latency OS integration (`NSPanel`, `ScreenCaptureKit`, `AXUIElement`, `CGEvent`, `NSFilePromiseProvider`) is dramatically faster and more reliable in native Swift.

| Layer | Technology | Rationale |
|---|---|---|
| **Native Shell & HUD** | **Swift + SwiftUI + AppKit (`NSPanel`)** | Dock-hidden `MenuBarExtra` (`LSUIElement`), zero-focus-stealing floating pills (`.nonactivatingPanel`), global `CGEvent` hotkeys, and native drag-out to Finder. |
| **Audio Capture** | **`ScreenCaptureKit` (macOS 15+)** | Captures separate `mic` and `system` PCM tracks natively without virtual drivers (BlackHole) or meeting bots. |
| **Local Ears (STT)** | **FluidAudio (CoreML / Parakeet TDT v3)** | Runs on the **Apple Neural Engine (ANE)** (~66 MB RAM vs. 2 GB+ GPU on MLX/Python), ~2.5% WER at 155x realtime, with built-in speaker diarization. |
| **Agent Daemon** | **TypeScript (Bun) or Python over Unix Domain Socket** | Decouples LLM SDKs, MCP servers, `FSEvents` watchers, and sandboxed script execution from the Swift UI so daemon crashes never kill audio capture. |
| **Local State & Search** | **SQLite + `sqlite-vec` (or LanceDB)** | Single local database for rolling transcripts, note embeddings, folder-agent state, and atomic undo logs. Zero cloud DB required. |

---

## 2. Five Core Subsystems

### Subsystem A: Local Ears Pipeline (0 Cloud Audio)
1. `ScreenCaptureKit` captures two discrete PCM streams: `mic` (`[YOU]`) and `system` (`[SYSTEM]`).
2. Local VAD (Silero VAD / Apple Voice Processing) filters silence so STT only runs on speech.
3. The swappable `STTEngine` (default: FluidAudio Parakeet TDT v3) transcribes into a rolling 10-minute ring buffer with timestamps and speaker tags.
4. Raw audio buffers are discarded immediately after transcription (Granola privacy model).

### Subsystem B: World-State Buffer
Updated every 2 seconds and on app-switch notifications (`NSWorkspace`):
- **Active App & Window Title** (`NSWorkspace` + `AXUIElement`)
- **Active Browser URL** (`AXUIElement` address bar / AppleScript fallback)
- **Clipboard & Selected Text** (`NSPasteboard` change count + `AXSelectedText`)
- **Active Finder Selection** (currently highlighted file/folder path)
- **Active Audio Context** (detects Zoom/Meet/Slack vs. Spotify/Netflix)

### Subsystem C: Drop-Target Detector (Orb → Browser or Folder)
- **Drop on Browser:** Releasing a floating orb `NSWindow` at screen coordinates `(x, y)` calls `AXUIElementCopyElementAtPosition(x, y)` to identify the target window/app (Chrome, Arc, Safari), extracts the active tab URL, and dispatches the dropped agent.
- **Drop on Finder Folder:** Uses `NSFilePromiseProvider` inside an `NSDraggingSession` carrying a lightweight `.squaddive` manifest. When dropped onto any Finder folder, macOS invokes the callback with the exact destination URL on disk. The daemon registers the folder in SQLite, writes `.squaddive.json`, applies a custom folder badge, and attaches an `FSEvents` watcher.

### Subsystem D: Tiered Brain & Multi-Agent Router
1. **Local Name Pre-Router (<10 ms):** Scans utterances for registered agent names (e.g., `"Fred, ..."`, `"Maya, ..."`) with phonetic fuzzy matching. Routes directly to that sub-agent's `SOUL.md` + World State.
2. **Tier 1 — Reflex Router (~300 ms):** Fast/cheap model receives `[Recent Transcript + World State]` and classifies into `IGNORE`, `STAGE` (background prep), or `EXECUTE_NOW`.
3. **Tier 2 — Deep Brain:** Flagship reasoning model wakes only for `STAGE` or `EXECUTE_NOW`, executes via the 4-Speed Hands Engine, and emits a **Staged Action Card** to the Swift HUD over the Unix socket.

### Subsystem E: Notes & Heartbeat Engine
- Streams call/session transcripts into `~/.squaddive/notes/YYYY-MM-DD_title.md`.
- Merges user scratchpad bullets from the Command Card with transcript context upon session end.
- Indexes Markdown notes into `sqlite-vec` for semantic recall.
- Runs a lightweight Heartbeat loop (every 15 min + calendar triggers) for morning briefs and 2-minute pre-call summaries.

---

## 3. The 4-Speed Hands Engine
Agents always pick the fastest, least-intrusive hand available—only falling back to raw mouse/keyboard when an app has no programmatic interface.

| Tier | Hand | Latency | macOS Mechanism | Typical Use |
|---|---|---|---|---|
| **0** | **Direct OS & Code** | **5–20 ms** | Native FS, `ripgrep`, Bash/Python, `~/.squaddive/skills/` | File ops, PDF/CSV parsing, git, local scripts |
| **1** | **App & Browser Internals** | **50–150 ms** | Chrome DevTools Protocol (CDP), AppleScript/JXA, MCP | Scraping live tabs, form fills, Mail/Calendar/Notes |
| **2** | **Accessibility Tree** | **100–300 ms** | `AXUIElement` tree inspection + `AXPress` / `AXSetValue` | Clicking buttons/menus in native apps without screenshots |
| **3** | **Raw Mouse & Keyboard** | **500 ms–1.5 s** | Hardware `CGEvent` clicks/drags/keys + cropped vision | Canvas apps (Figma, Blender), legacy/custom UIs |

**Cursor Yield Kill-Switch:** During any Tier 3 (`CGEvent`) sequence, physical mouse movement or `Esc` immediately pauses the agent in `<10 ms` so the user never fights for cursor control.

---

## 4. Swappable Model Adapter Layer
Never hardcode vendor SDKs inside agent logic. Route every request through **capability slots** configured in `~/.squaddive/models.json`.

```json
{
  "slots": {
    "reflex": { "provider": "google", "model": "gemini-flash-lite", "fallback": "ollama/qwen3-4b" },
    "brain":  { "provider": "anthropic", "model": "claude-opus-5.5", "fallback": "openai/gpt-6.2-astra" },
    "vision": { "provider": "openai", "model": "gpt-6-luna" },
    "stt":    { "provider": "local-fluidaudio", "model": "parakeet-tdt-v3" },
    "embed":  { "provider": "local-ollama", "model": "nomic-embed-text" }
  }
}
```

- **Daemon LLM/Vision Adapter:** Thin internal `ModelAdapter` interface (`complete()`, `stream()`) backed by **Vercel AI SDK** (TypeScript/Bun) or **LiteLLM** (Python). Supports automatic fallback to local Ollama/MLX on rate limits or offline mode.
- **Swift STT Adapter:** `STTEngine` protocol (`startStream()`, `stopStream()`), allowing `FluidAudioEngine` to be swapped for any future CoreML/MLX model without touching the audio pipeline.
- **Per-Agent Overrides:** Any sub-agent's `policy.json` can override a specific slot (e.g., routing a scraper to a cheaper fast model while keeping a contract analyst on `brain`).

---

## 5. Local Filesystem Layout (`~/.squaddive/`)

```text
~/.squaddive/
├── config.json                # Central app/codename settings, hotkeys, daily token caps
├── models.json                # Capability slot -> provider/model + fallback mapping
├── SOUL.md                    # Root Chief of Staff personality & immutable safety rules
├── MEMORY.md                  # Global durable user facts
├── state.sqlite               # Rolling transcripts, watched folders, undo log, sqlite-vec
├── notes/                     # Granola-style auto-enhanced Markdown session notes
│   └── 2026-12-06_sync.md
├── skills/                    # Self-written reusable Python/Bash scripts
└── agents/
    ├── permanent/
    │   ├── fred/
    │   │   ├── SOUL.md        # Role, tone, scraping rules
    │   │   ├── MEMORY.md      # Learned site quirks & output preferences
    │   │   ├── policy.json    # Trust level (autonomous/gated), tool allowlist, slot overrides
    │   │   ├── orb.json       # Display name, wake-word aliases, color/icon
    │   │   └── skills/        # Agent-specific learned scripts
    │   └── maya/
    └── ephemeral/
        └── run_8f92a/         # Auto-created on spawn, purged after TTL
            ├── TASK.md        # Prompt + structured handoff contract
            └── output.json    # Compact result returned to Root Orchestrator
```
