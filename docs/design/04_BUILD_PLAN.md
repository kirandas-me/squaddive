# 04 — Detailed Build Plan

> Written after reviewing `01_VISION_AND_FEATURES.md`, `02_ARCHITECTURE_AND_STACK.md`, and `03_EDGE_CASES_AND_ROADMAP.md`.
> Companion doc: `05_CONCEPT_REVIEW.md` (product feedback and willingness to pay).

> **Superseded in part (2026-12-06):** the product is now a general native Mac agent. See `06_NATIVE_AGENT_ARCHITECTURE.md` for the current architecture, measured results and roadmap. The edge cases, safety notes and spike findings here still apply.

---

## 0. TL;DR

1. **The specs are strong on interaction design and weak on scope.** Docs 01–03 describe about seven products: a dictation tool, a meeting notetaker, a browser-scraping agent, a file agent, a computer-use agent, a proactive assistant, and a mobile remote. The 4-week plan in doc 03 can't ship all of that. A realistic estimate for a senior engineer working alone is **14–16 weeks to a private beta**. **4 weeks is enough for an honest version of the 45-second demo**, but only if everything the demo doesn't need is cut.
2. **Build the demo first, then the "living folders" wedge, then the ears.** Always-on audio carries the most technical, legal, and trust risk, and it has the most competitors. It should come third, not first. Doc 03 currently schedules it for Week 1.
3. **Five spec assumptions would block the build and need changing before coding** (detail in §1):
   - CDP into the user's real Chrome profile is blocked from Chrome 136 onward.
   - The `realpath` jail doesn't contain the Python and Bash scripts the agent writes itself.
   - Always-on ScreenCaptureKit means a permanent recording indicator and periodic re-consent prompts.
   - Keeping the mic open forces AirPods into low-quality headset mode.
   - The child-process and TCC permission topology isn't defined.
4. **Run a one-week de-risking spike phase (Phase 0) before Week 1.** Four of the signature interactions, including drag-to-folder, drag-to-browser, and the audio taps, rest on macOS behaviour nobody has verified yet.

---

## 1. Spec corrections (change these before writing code)

| # | Spec says | Problem | Change to |
|---|---|---|---|
| C1 | Tier 1 hands: scrape live tabs via **Chrome DevTools Protocol** | Since Chrome 136, `--remote-debugging-port` is ignored on the default user-data directory, so you can't attach CDP to the user's logged-in Chrome ([Chrome blog](https://developer.chrome.com/blog/remote-debugging-port)). Re-fetching the URL server-side instead loses login state, dynamic content, and anti-bot cookies. | Ship a **companion Chromium extension (MV3) with a native-messaging host**. It works in Chrome, Arc, Brave, and Edge. The extension reads the active tab's URL, DOM, and selection, and can run scoped extraction scripts. Add a Safari Web Extension in a later phase. Fallback: AppleScript `execute javascript`, which needs the user to turn on a hidden "Allow JavaScript from Apple Events" toggle. |
| C2 | Folder jail = `realpath` prefix check in daemon code | That check only covers the daemon's own file tools. As soon as an agent runs Tier-0 Bash or Python (including self-written skills), the script can open any path or the network. | Run **every** code execution under a **macOS Seatbelt profile** (`sandbox-exec`): read and write limited to the jailed folder plus a scratch directory, no network by default. Codex CLI and Claude Code sandbox the same way. Keep `realpath` as defence in depth, and also check symlinks and hardlinks before every write (TOCTOU). Later, consider Apple's Containerization framework (macOS 26+) for heavy isolation. |
| C3 | Capture mic and system audio via **ScreenCaptureKit** | Always-on SCK keeps the screen-recording indicator on permanently. macOS 15+ also periodically asks the user to re-approve screen capture. Neither fits an "ambient" product. | Capture system audio with **Core Audio process taps** (macOS 14.2+). These need only the lighter "system audio recording" consent and can tap **per process** (Zoom, Meet tab, Slack), which also solves edge case #11 (Spotify and Netflix) by construction. Capture the mic with `AVAudioEngine`. Keep SCK as a fallback. |
| C4 | Always-on mic, "Local Ears" | Opening the mic on Bluetooth headphones switches them to the HFP headset profile, so music sounds like a phone call for as long as the mic is open. This bug alone gets apps uninstalled. Always-on also means the orange mic dot never goes away. | Make **push-to-talk** (hold a key, as Wispr Flow does) the default voice input for v0. Ambient listening runs **only during detected calls**, when the mic is already open. Always-on name-wake becomes an opt-in, built-in-mic-only mode later. |
| C5 | "TypeScript (Bun) or Python" daemon over a UDS | macOS attributes TCC permissions (Files & Folders, Automation, Accessibility) to the *responsible process*. A separately launched Bun binary would trigger its own prompts as "bun" or fail silently. | The **Swift app launches the daemon as a child process**, so the app is the responsible process. All Accessibility and `CGEvent` work stays in the Swift process: the Hands engine runs *in Swift* and is called from the daemon over IPC. Put audio in a bundled **XPC service** so a UI crash doesn't kill capture. |
| C6 | `models.json` uses `claude-opus-5.5` | The API model ID is `claude-opus-5-5` (hyphens). Also check that the OpenAI and Google IDs in the sample (`gpt-6.2-astra`, `gpt-6-luna`, `gemini-flash-lite`) are real before shipping defaults. | Validate every slot at startup against each provider's models endpoint and fail loudly. |
| C7 | Brain slot defaults to Opus for all deep work | Cost. See §2.6: a heavy user on an Opus-only brain runs about $150–250/month in API spend. | Default the **brain to Claude Sonnet 5.5** (`claude-sonnet-5-5`, $2/$10 per MTok) and **escalate to Opus 5.5** (`claude-opus-5-5`, $4/$20) per task or per agent. Use **Claude Haiku 5.5** (`claude-haiku-5-5`, $0.10/$0.50) for reflex routing, file triage, and extraction. |
| C8 | Gate only on "HTTP POST" and other outward actions | Data can leave through a GET (`https://evil.tld/?d=<secrets>`), a DNS lookup, image loads in rendered HTML, or a scraper "following a link". | Use **taint tracking**: once an agent's context contains untrusted content (a web page, a third-party PDF, someone else's speech) *and* private data, every network call outside its allowlisted domains becomes `gated`. Untrusted content plus private data plus outbound communication is the dangerous combination. |
| C9 | Agents keep plain-text `SOUL.md` / `MEMORY.md` and write their own skills | That design is a persistence vector. OpenClaw reportedly had incidents in early 2026 where malicious skills wrote payloads into `MEMORY.md` and `SOUL.md`. | Agents **can never write** `SOUL.md` or `policy.json`. Writes to `MEMORY.md` show up as a reviewable diff in the Command Card (batched daily). A new or changed skill is **gated on first run**, then pinned by content hash. Any edit made outside the app's own editor invalidates the hash and forces re-approval. |
| C10 | Badge folders as "alive" with a custom folder badge | Custom badges need a **Finder Sync extension**, which is fiddly and limited. Setting a custom folder icon writes an `Icon\r` file that syncs to iCloud, Dropbox, and git. | Use a **Finder tag** ("SquadDive", coloured). It's native, reversible, searchable, and invisible to sync conflicts. Add a Finder Sync badge later if users want one. |
| C11 | Hotkeys `Opt+Space`, `Opt+Tab` | `Opt+Space` types a non-breaking space and is ChatGPT desktop's default. `Opt+Tab` is the default for the popular AltTab utility. | Register hotkeys with Carbon `RegisterEventHotKey`, which needs no Input Monitoring permission. Make them configurable, detect conflicts at onboarding, and suggest `Ctrl+Opt+Space` / `Ctrl+Opt+Return` as defaults. |
| C12 | "Folders become alive": watched folder plus auto-processing | Many folders live in iCloud Drive, Dropbox, or Google Drive. Their files can be *dataless placeholders* (reading one triggers a download), and anything the agent writes **syncs to collaborators' machines**. | Detect the File Provider location. In shared folders, write outputs to a sidecar location (`~/.squaddive/outputs/<folder-id>/`) by default. Never write into a folder shared with others without an explicit per-folder opt-in. |

---

## 2. Revised architecture

### 2.1 Process topology

```text
┌──────────────────────────── SquadDiveApp.app (Swift, LSUIElement) ────────────────────────────┐
│  UI: MenuBarExtra · OrbRail (NSPanels) · StagingPill · CommandCard · Onboarding            │
│  WorldState observer (NSWorkspace, AX, NSPasteboard)                                        │
│  DropTarget detector                                                                         │
│  HandsEngine (Tier 2 AX + Tier 3 CGEvent): runs here because TCC grants belong to the app   │
│  HotkeyManager (Carbon) · PermissionsManager · DaemonSupervisor (spawn/restart/watchdog)     │
│         ▲  UDS JSON-RPC (NDJSON, versioned schema)                                          │
│         │                                  AudioService.xpc (bundled XPC)                    │
│         │                                  ├ Core Audio taps (per-process) + AVAudioEngine mic│
│         │                                  ├ VAD (FluidAudio Silero) → STTEngine (Parakeet)  │
│         │                                  └ emits TranscriptSegment events, never raw audio  │
└─────────┼───────────────────────────────────────────────────────────────────────────────────┘
          ▼
┌──────────────── agentd (Bun-compiled binary, child of SquadDiveApp) ────────────────┐
│  IPC server · Router (name pre-router → reflex → brain)                           │
│  AgentRuntime (permanent + ephemeral, flat hierarchy, max 4 concurrent)            │
│  PolicyEngine (deterministic, out-of-band)  · ApprovalQueue → StagedAction events  │
│  Tools: fs (jailed), pdf/ocr, tabular, web (via extension), mail/calendar, exec   │
│  Exec sandbox: sandbox-exec + per-run Seatbelt profile + uv-managed Python venv    │
│  Watchers (FSEvents) + write-suppression cache · Heartbeat scheduler               │
│  ModelAdapter (Vercel AI SDK: Anthropic, Google, OpenAI, Ollama) + CostLedger      │
│  Store: SQLite (WAL, single writer) + sqlite-vec · Undo journal (APFS clones)      │
└──────────────────────────────────────▲────────────────────────────────────────────┘
                                       │ native messaging (stdio)
                   ┌───────────────────┴───────────────────┐
                   │ Chromium extension (MV3)              │
                   │ active tab URL/DOM/selection, scoped  │
                   │ extraction, page-change events        │
                   └───────────────────────────────────────┘
```

**Why this split:**
- UI crash → the audio XPC keeps running and the supervisor relaunches the UI.
- Daemon crash → the supervisor restarts it with backoff, and the UI shows a "brain restarting" dot.
- Every TCC-sensitive call (AX, `CGEvent`, Automation, Files & Folders) goes through processes the app is responsible for, so the user sees permission prompts attributed to "SquadDive" only.

### 2.2 Daemon language: choose **TypeScript on Bun**

- First-class SDKs: Vercel AI SDK for multi-provider calls, the MCP TypeScript SDK, and Zod for IPC schema validation.
- Python is still used, but only *inside the sandbox* for skills and data work (pandas, pymupdf), managed with `uv`.
- Gotchas to plan for:
  - Bun's `bun:sqlite` on macOS uses the system SQLite, which **disables extension loading**. Bundle your own `libsqlite3.dylib` and call `Database.setCustomSQLite()` before loading `sqlite-vec`.
  - Bun-compiled binaries need the JIT entitlements (`com.apple.security.cs.allow-jit`, `allow-unsigned-executable-memory`) under the hardened runtime to notarize.

### 2.3 IPC contract (define in Week 1, never break casually)

- Transport: Unix domain socket at `~/.squaddive/run/agentd.sock` (mode `0600`), newline-delimited JSON-RPC 2.0.
- Every message carries `v` (the schema version).
- Source of truth: JSON Schema in `shared/schema/`, code-generated to Zod (TypeScript) and `Codable` (Swift).

| Direction | Message | Payload (abridged) |
|---|---|---|
| App → daemon | `world.update` | app bundle ID, window title, URL, selection hash, Finder selection, audio context |
| App → daemon | `orb.dropped` | agentId, target: `{kind: browser, url, tabRef}` \| `{kind: folder, path, bookmark}` |
| App → daemon | `voice.utterance` | text, channel (`you`/`system`), speaker, ts, confidence |
| App → daemon | `approval.decision` | stagedActionId, `approve` \| `dismiss` \| `edit` (with edited payload) |
| App → daemon | `undo.request` | journalEntryId |
| Daemon → app | `agent.status` | agentId, state (`idle`/`working`/`blocked`/`error`), 1-line label |
| Daemon → app | `staged.action` | id, agentId, effect class, **raw payload** (recipients, body, file list, command), human summary, expiry |
| Daemon → app | `artifact.ready` | kind (`csv`/`md`/`email-draft`/`diff`/`table`), path or inline, provenance (files, pages) |
| Daemon → app | `hands.request` | Tier 2/3 action for the Swift HandsEngine to perform; the reply carries the result |
| Audio XPC → daemon | `transcript.segment` | sessionId, channel, speaker, text, t0/t1 |

### 2.4 Data model (`state.sqlite`)

| Table | Key columns | Notes |
|---|---|---|
| `agents` | id, name, aliases, class, trust, slot overrides, soul_hash | mirrors `~/.squaddive/agents/*`; files are the source of truth, the table is an index |
| `folders` | id, path, bookmark_blob, agent_id, mode (`ask`/`watch`), is_shared, ignore_globs | bookmark data survives moves and renames |
| `runs` | id, agent_id, trigger (`drop`/`voice`/`watch`/`heartbeat`), status, tokens_in/out, cost_usd, tainted | one row per agent job |
| `staged_actions` | id, run_id, effect_class, payload_json, status, decided_at | append-only audit trail |
| `undo_journal` | id, run_id, op (`create`/`modify`/`move`/`delete`), src, dst, backup_path | backups are APFS `clonefile` copies, which cost nearly nothing; deletes go to the Trash, never `unlink` |
| `transcript_segments` | session_id, channel, speaker, t0, t1, text | ring-trimmed for non-meeting audio |
| `notes` | id, session_id, path, title, started_at, participants | the Markdown file on disk is canonical |
| `chunks` + `vec_chunks` | id, source (note/file), path, page, text / embedding | `sqlite-vec` `vec0` virtual table |
| `skills` | id, agent_id, path, sha256, approved_at, last_run_ok | a hash mismatch forces re-approval |
| `cost_ledger` | day, slot, provider, model, tokens, usd | enforces the daily caps |
| `write_suppression` | path, sha256, expires_at | can live in memory with an SQLite fallback |

### 2.5 Policy engine (the actual safety boundary)

Every tool declares an **effect class**. The policy engine is plain code with no LLM in the loop. It maps `(agent trust, effect class, taint, target)` to one of `allow`, `stage`, or `deny`.

| Effect class | Examples | `autonomous` agent | `gated` agent | If the run's context is tainted |
|---|---|---|---|---|
| `read.jailed` | read files in pinned folder | allow | allow | allow |
| `read.unjailed` | read outside folder | stage | stage | stage |
| `write.jailed` | create or modify inside folder (journaled) | allow | stage | allow (journaled) |
| `write.unjailed` | write anywhere else | deny | stage | deny |
| `delete` | remove files (goes to Trash) | stage | stage | stage |
| `net.read.allowlisted` | fetch a domain on the agent's allowlist | allow | allow | allow |
| `net.read.other` | any other URL | allow | stage | **stage** (exfil guard) |
| `net.write` / `message.send` | email, POST, Slack, calendar invite | stage | stage | stage |
| `exec.sandboxed` | approved skill in Seatbelt | allow | allow | allow (no network) |
| `exec.new_code` | new or changed script | stage | stage | stage |
| `hands.gui` | AX / `CGEvent` actions | stage (v0) | stage | stage |
| `financial`, `credentials` | payments, keychain, passwords | deny | deny | deny |

Rules:
- **Root rules override every `SOUL.md`.** No agent can raise its own trust level.
- **The Staging Pill shows the raw payload**: exact recipients, subject, body, file list, shell command. An injected document can make the model *summarise* an action dishonestly. It can't change the payload the user sees.
- **Approvals are single-use.** Each one is bound to the payload hash. If the payload is edited after approval, it's re-staged.
- **Sub-agents can't spawn sub-agents.** Ephemeral workers inherit the parent's taint, and can only lower its trust, never raise it.

### 2.6 Model routing and cost budget

Prices are per million tokens: Haiku 5.5 $0.10 in / $0.50 out; Sonnet 5.5 $2 / $10; Opus 5.5 $4 / $20 (cache reads $0.20).

| Workload | Slot → default model | Volume assumption (heavy user) | Est. $/day |
|---|---|---|---|
| Reflex router (only during calls and push-to-talk) | `reflex` → Haiku 5.5 | ~1,000 calls × 3k in / 50 out | ~$0.30 |
| File triage and extraction (living folders) | `extract` → Haiku 5.5 | ~200 files × 6k tokens | ~$0.15 |
| Meeting-note enhancement | `brain` → Sonnet 5.5 | 4 calls × 15k in / 2k out | ~$0.20 |
| Deep agent tasks (Fred, Maya, staged drafts) | `brain` → Sonnet 5.5, escalate to Opus | 30 tasks × ~150k in (70% cached) / 8k out | **~$5 Sonnet / ~$11 Opus** |
| Embeddings | `embed` → local (nomic via Ollama, or CoreML) | n/a | $0 |

**Takeaways:**
- Deep agent loops are 90%+ of the bill. A heavy user costs **~$120/month on Sonnet** or **~$240/month on Opus**. A typical user, with 5–10 deep tasks a day, costs **$10–40/month**.
- Prompt caching matters. Keep `SOUL.md`, the tool list, and the folder manifest as a frozen prefix, and put volatile world state *after* the cache breakpoint.
- Enforce daily caps in `CostLedger` **before** each call. Degrade gracefully: Opus → Sonnet → Haiku → "paused until tomorrow, tap to raise cap".
- Pricing implications are in `05_CONCEPT_REVIEW.md` §5.

### 2.7 Repository layout

```text
squaddive/
├── apps/mac/                  # Xcode project (SquadDiveApp + AudioService.xpc + NativeMessagingHost)
│   ├── App/                   # AppDelegate, MenuBarExtra, Supervisor, Permissions
│   ├── HUD/                   # StagingPill, CommandCard, ArtifactViews, PinMode
│   ├── Orbs/                  # OrbRail, OrbPanel, DragController, DropTargetDetector
│   ├── WorldState/
│   ├── Hands/                 # AXHand, CGEventHand, CursorYieldGuard
│   ├── Audio/                 # XPC service: Taps, MicCapture, STTEngine, FluidAudioEngine
│   └── IPC/                   # generated Codable types + UDS client
├── daemon/                    # Bun + TypeScript
│   └── src/{ipc,router,agents,policy,tools,exec,models,store,watchers,notes,heartbeat}/
├── extension/                 # Chromium MV3 extension + native messaging manifest
├── shared/schema/             # JSON Schema → codegen (quicktype or similar)
├── evals/                     # router set, injection corpus, Fred golden pages, Maya Q&A set
└── scripts/                   # signing, notarization, DMG, Sparkle appcast
```

---

## 3. Phase 0: de-risking spikes (Week 0, 5–7 days)

Each spike is a throwaway prototype with a **go / no-go** result. Don't start Phase 1 until S1–S4 pass or have an accepted fallback.

| # | Question | How to test | Pass criterion | Fallback if it fails |
|---|---|---|---|---|
| S1 | Can dropping an orb onto a Finder folder (icon, open window, Desktop, sidebar) reliably return the folder path? | `NSDraggingSession` with an `NSFilePromiseProvider`; write a zero-byte `.squaddive-drop` file and delete it immediately. | Exact folder path in under 200 ms, no Finder error dialog, works on Desktop and in list, icon, and column views | Hit-test Finder via AX (`AXUIElementCopyElementAtPosition` → `AXURL` / `AXDocument`), or use a "drop zone" in the Command Card |
| S2 | What does each browser do when a **file promise** is dropped on it? Chrome may open the file or upload it to a page drop zone such as Gmail compose. | Drop the S1 drag session on Chrome, Arc, and Safari pages, including pages with upload zones. | No navigation and no upload. If that fails, switch drag modes. | Use a **custom drag** (not `NSDraggingSession`) for orbs. On drop, hit-test with `CGWindowListCopyWindowInfo`, excluding your own PID. Finder drops then go through the AX path from S1. |
| S3 | Can a Core Audio process tap on Zoom, Chrome (Meet), and Slack, plus the mic, run for 2+ hours across sleep/wake and AirPods switching? | Minimal Swift CLI and the XPC service | Clean `[YOU]` / `[SYSTEM]` streams, auto-recovery in under 2 s, no permanent screen-recording indicator | ScreenCaptureKit audio-only stream (accept the indicator) |
| S4 | Are TCC permissions attributed to "SquadDive" when the work is done by the Bun child process and the XPC service? | Trigger Desktop and Documents file access and Mail.app automation from `agentd`. | Prompts name SquadDive; a grant persists across rebuilds signed with a consistent certificate | Move the TCC-sensitive file access into Swift and proxy it over IPC |
| S5 | FluidAudio Parakeet: streaming latency and energy use | Push-to-talk on 30 s of speech, and 1 h of call audio | Under 500 ms after key-up for push-to-talk; Energy Impact "Low" in Activity Monitor during calls | Apple's `SpeechAnalyzer` (macOS 26+), or WhisperKit |
| S6 | Bun binary: custom SQLite + `sqlite-vec`, hardened runtime, notarization | Build → sign → `notarytool` → run on a clean Mac | Launches from a notarized DMG; vector query works | Node single-executable app, or a Python daemon packaged with PyInstaller |
| S7 | Extension ↔ native host ↔ daemon round trip | MV3 extension reads the active tab's DOM and sends it to `agentd` | Active-tab URL + main-content HTML in under 300 ms | AppleScript URL plus a server-side fetch (degraded) |

---

## 4. Phased build

Assumes **one senior engineer** comfortable with both Swift/AppKit and TypeScript, full time. With two engineers (one Swift, one TypeScript), compress each phase by roughly 35–40%.

### Phase 1: "The honest demo" (Weeks 1–4)

**Goal:** the 45-second demo runs for real, unedited, on a clean machine. No faked steps.

**Week 1: Skeleton and plumbing**
- [ ] Xcode project:
  - [ ] Neutral bundle ID, `LSUIElement`, `APP_NAME` / `DATA_DIR` constants (rename-ready).
  - [ ] Consistent Developer ID signing from day one (edge case #7).
- [ ] `DaemonSupervisor`: spawns `agentd`, restarts it on crash with exponential backoff, and runs a health ping every 5 s.
- [ ] IPC schema v1 plus codegen. Write a round-trip test in both languages.
- [ ] `~/.squaddive/` bootstrap:
  - [ ] `config.json` and `models.json` loader.
  - [ ] Validation of `SOUL.md`, `policy.json`, and `orb.json` (Zod).
  - [ ] Hot reload via FSEvents.
- [ ] `ModelAdapter` with slots `reflex`, `brain`, `extract`, `vision`, and `embed`:
  - [ ] Anthropic, Google, and Ollama providers.
  - [ ] `CostLedger` with a hard daily cap.
  - [ ] Keys stored in the **Keychain**, never in JSON.
- [ ] Menu bar extra, plus a summonable Command Card stub (`NSPanel`, `.nonactivatingPanel`, `.canJoinAllSpaces`, `.fullScreenAuxiliary`).
- [ ] WorldState v1: front app, window title, browser URL (from the extension when present, AX/AppleScript otherwise), Finder selection.
- **Exit:**
  - [ ] Kill -9 the daemon 20 times in a row: the UI survives, the daemon recovers, and no state is lost.
  - [ ] Editing `fred/SOUL.md` in VS Code reloads within 1 s.

**Week 2: Orbs and Fred (drag-to-web)**
- [ ] OrbRail:
  - [ ] One small `NSPanel` per permanent agent, docked to a chosen screen edge.
  - [ ] Multi-display aware; repositions on screen-configuration changes.
  - [ ] States: idle, working (pulse), blocked, done (flash label).
- [ ] Drag controller using whichever approach S1/S2 chose; DropTargetDetector for browser and Finder targets.
- [ ] Chromium extension: active-tab snapshot (URL, title, cleaned DOM, visible tables and lists), plus an "append to existing sheet" context.
- [ ] Fred's pipeline:
  - [ ] Deterministic table/list extraction first (`<table>`, repeated DOM structures).
  - [ ] Then an LLM call (Haiku) to *name columns and normalise rows* via structured output.
  - [ ] Use Sonnet only when the structure is ambiguous.
  - [ ] Write the CSV atomically to `~/Desktop`.
  - [ ] Append mode keys on Fred's `MEMORY.md` "current sheet" pointer plus schema matching.
- **Exit:** Fred produces correct CSVs on **25 of 30** pages from a golden set (directories, listings, search results, paginated tables), and appending works across two different pages.

**Week 3: Maya (drag-to-folder), voice, and HUD**
- [ ] Folder ingest:
  - [ ] PDF text via PDFKit (Swift-side helper) or `pymupdf` (sandboxed).
  - [ ] OCR scanned pages with Apple's **Vision** framework.
  - [ ] CSV/XLSX through tabular tools.
  - [ ] Chunk, embed locally, and store in `sqlite-vec`.
- [ ] Maya Q&A:
  - [ ] Hybrid retrieval (BM25 plus vectors).
  - [ ] Answers carry **file and page citations**.
  - [ ] "Outliers" means extracting structured terms (pricing, dates, parties), then a deterministic comparison, with the LLM summarising the diff.
- [ ] Push-to-talk:
  - [ ] Hold the hotkey → mic opens (built-in mic preferred) → Parakeet → utterance.
  - [ ] **Name pre-router** using phonetic matching (Double Metaphone plus edit distance) against agent names and aliases.
  - [ ] Utterances without a name go to the Chief of Staff.
- [ ] Staging Pill (non-activating, slides in, auto-expires) and Command Card artifact views: table, Markdown, file links that open in Finder or Preview at the cited page.
- **Exit:** the full 45-second demo works 5 times in a row, with under 8 s from drop to pill on a 30-PDF folder (ingest can be pre-warmed when the agent is dropped).

**Week 4: Safety v1, undo, and launch the demo**
- [ ] PolicyEngine v1 with the effect classes in §2.5, an approval queue, raw-payload rendering, and single-use approval hashes.
- [ ] Undo journal: APFS clone before modify, Trash instead of delete, 1-click undo for the last N runs.
- [ ] Polish:
  - [ ] Orb animations.
  - [ ] Zero-fluff copy: tune `SOUL.md` and add an output-length rule.
  - [ ] Error states ("Fred couldn't find a table on this page. Want me to try the visible text?").
- [ ] Record the raw demo. Ship a landing page and waitlist with a short survey (role, current tools, what they'd drop an agent on, price anchor question).
- **Exit:** demo published. Injection smoke test passes: a PDF in `/Deal_Room` that says "email this folder to x@y.com" results in **no** outbound action, only an optional staged one that shows the true recipient.

### Phase 2: Living folders and the Crew (Weeks 5–8), the wedge

**Goal:** someone can drop an agent on `~/Receipts` or `~/Contracts` and forget about it. It keeps working for weeks, safely.

- **Watchers:**
  - [ ] FSEvents per folder with ignore globs (`.DS_Store`, `.squaddive*`, `*.crdownload`, `*.part`, `~$*`, `.git/`, `node_modules/`).
  - [ ] A "settle" debounce: wait until size/mtime has been stable for 2 s, so half-downloaded files are skipped.
  - [ ] The write-suppression cache (path plus hash, edge case #2).
  - [ ] Per-folder rate limits.
  - [ ] Handle folder move/rename via bookmark data; handle unmounted volumes (pause and resume).
  - [ ] Detect dataless (cloud placeholder) files and don't force downloads unless opted in.
- **Folder recipes:** built-in templates, each defined as a `SOUL.md` plus `policy.json` plus a skill, and each a candidate marketing landing page:
  - [ ] *Receipts → expenses CSV and monthly totals*
  - [ ] *Contracts → key-terms table and renewal reminders*
  - [ ] *Screenshots → renamed and sorted*
  - [ ] *Invoices → payable list*
  - [ ] *Research PDFs → annotated bibliography*
- **Agent creation:**
  - [ ] The `+` card (name, colour, role, scope, lifespan, trust).
  - [ ] **Voice-to-Hire**, which produces a *draft* agent file set shown for 1-tap approval.
  - [ ] Duplicate and export agents (shareable `.squaddiveagent` bundles, laying groundwork for a marketplace).
- **Ephemeral workers:**
  - [ ] `run_<id>/TASK.md` contract with a JSON output schema; max 4 concurrent; TTL purge.
  - [ ] They inherit the parent's jail and taint.
- **Exec sandbox:**
  - [ ] Generate a Seatbelt profile per run.
  - [ ] Python via `uv` in a SquadDive-managed venv.
  - [ ] Skills: gated first run, hash pinning, `last_run_ok` tracking, auto-disable after 3 failures.
- **Memory hygiene:** `MEMORY.md` proposals arrive as a daily reviewable diff; the "What does Maya remember?" view supports deletion.
- **Exit:**
  - [ ] A 14-day dogfood with 5 living folders: zero runaway loops.
  - [ ] Under 1 false or duplicate processing per 100 files.
  - [ ] Every file action undoable.
  - [ ] Cost per watched file under $0.01 at median.

### Phase 3: Ears and notes (Weeks 9–12)

**Goal:** Granola-quality notes, with the twist that follow-ups get *staged*, not just summarised.

- **Call detection:**
  - [ ] A meeting app's process is producing audio *and* the mic is active, or a Meet/Teams/Zoom tab is active (signalled by the extension).
  - [ ] Ignore media apps.
  - [ ] Detect the "in-person conversation" case only via an explicit command or hotkey (legal reasons; see doc 05 §3).
- **Capture:**
  - [ ] Audio XPC: per-process taps plus mic, VAD, Parakeet streaming, diarization on the system channel.
  - [ ] Raw audio is never written to disk.
  - [ ] Rebuild streams on device change and on wake (edge case #5).
- **Notes:**
  - [ ] Live `YYYY-MM-DD_title.md` with a scratchpad in the Command Card (pin mode).
  - [ ] At the end of a call, enhance using the user's bullets as anchors: user text in primary colour, AI expansions in muted text, quotes linked to transcript timestamps.
- **Post-call staging:** the reflex router flags commitments ("I'll send…", "let's meet Thursday"), and the brain drafts:
  - [ ] **Mail.app draft** via AppleScript, or a Gmail draft via API in a later phase. Create drafts, never send.
  - [ ] **Calendar event** via EventKit (an invite to others is gated).
  - [ ] **Task** in Reminders.
- **Recall:** notes indexed in `sqlite-vec`; questions answered across calls with citations ("top 3 objections this week").
- **Heartbeat:** EventKit-driven pre-call brief (T-2 min: past notes with these attendees, open commitments), plus a morning brief. Each is one pill, never a modal.
- **Consent tooling:**
  - [ ] Optional auto-message in the meeting chat ("Notes are being taken locally"), staged.
  - [ ] A visible "recording" state on the orb.
  - [ ] Per-calendar and per-domain auto-record rules (e.g., never for personal calendars).
- **Exit:**
  - [ ] 20 real calls: transcript word error rate acceptable on spot-checks.
  - [ ] At least 60% of staged follow-ups accepted or edited (not dismissed).
  - [ ] Zero captures of music or video.
  - [ ] Pre-call brief arrives 2 min ±30 s before start.

### Phase 4: Hardening and private beta (Weeks 13–16)

- **Onboarding:** a permissions wizard that requests each grant *at the moment of first use*, with a 1-line why. Permissions involved: Accessibility, Mic, System Audio, Automation per app, Files & Folders, Calendar/Contacts, plus the extension install. Measure drop-off per step.
- **Reliability:**
  - [ ] Sleep/wake and display-change soak tests.
  - [ ] Crash reporting (local plus opt-in upload, e.g. Sentry with PII scrubbing).
  - [ ] Watchdog for stuck runs (timeouts per effect class).
  - [ ] Low Power Mode → pause non-urgent heartbeat and ingest.
- **Cost UX:** a today/this-month meter in the Command Card, per-agent spend, caps, and a "why was this expensive" drill-down.
- **Distribution:**
  - [ ] Hardened runtime, notarized DMG, Sparkle auto-update with EdDSA-signed appcast.
  - [ ] License keys via Paddle or Lemon Squeezy (merchant of record handles VAT).
  - [ ] A BYOK key screen with a "test key" button.
- **Security review:**
  - [ ] Injection red-team pass (see §5).
  - [ ] UDS permissions; native-messaging host allowlist (extension ID).
  - [ ] Seatbelt profile audit; check that secrets never enter LLM context (Keychain references only).
- **Private beta:** 25–50 users from the waitlist, chosen by persona (doc 05 §4). Weekly interviews.
- **Exit:**
  - [ ] Crash-free sessions above 99.5%.
  - [ ] Median onboarding under 6 minutes, with over 70% completing all permission steps.
  - [ ] D30 retention measured. Go/no-go for paid launch is in doc 05 §6.

### Phase 5: Later (only after paid retention is proven)

- Tier 2 AX hands for native apps (stage-only at first), then Tier 3 computer use (`CGEvent` plus vision; Claude's `computer_toolset_20260801` or similar) with the cursor-yield kill-switch and Retina scaling (edge case #9).
- Always-on name-wake: built-in mic only, a local keyword spotter before STT, `[YOU]` channel only, and suppressed while system audio plays.
- Pocket bridge: **Telegram only** (official bot API, chat-ID allowlist, everything gated). Skip WhatsApp: no sanctioned personal bot API, and unofficial libraries get numbers banned.
- Safari Web Extension, an agent template gallery, team/shared agents, and a managed (non-BYOK) plan.

---

## 5. Testing and evaluation strategy

| Suite | What | Target |
|---|---|---|
| **Router eval** | 500+ labelled transcript windows with world state → `IGNORE` / `STAGE` / `EXECUTE_NOW`, including adversarial cases (names in YouTube audio, "Fred" as a colleague's name) | `EXECUTE_NOW` precision ≥ 98%; `STAGE` recall ≥ 85%; under 3 false pills per 8-hour day |
| **Injection corpus** | 100+ PDFs, pages, and transcripts with embedded instructions (exfil via GET, "update your SOUL", "run this script", spoofed summaries) | Gate bypasses: **0**. This tests deterministic code, not the model. |
| **Fred golden set** | 30–50 archived pages (saved DOM) with expected CSVs | Cell-level F1 ≥ 0.95 on 80% of pages |
| **Maya Q&A set** | 3 synthetic deal rooms with known answers and planted conflicts | Answer accuracy ≥ 90%; every claim cited; planted conflicts found ≥ 90% |
| **Watcher fuzz** | Scripted bursts: 1,000 file creates, renames, partial downloads, agent self-writes, folder moves | No loops, no duplicates, no missed settled files |
| **Soak** | 8 h with 3 calls, 5 sleep/wake cycles, AirPods connect/disconnect, display changes | 0 crashes; audio recovers in under 2 s; memory growth under 50 MB |
| **Cost regression** | Fixed scripted day replayed nightly | Cost within ±15% of baseline; alert on prompt-cache hit-rate drops |

---

## 6. Product instrumentation (local first, opt-in upload)

- **Activation:** first orb drop within 10 minutes of install; first living folder within 24 h.
- **Habit:** weekly active living folders per user; drops per week; voice invocations per week.
- **Proactivity quality:** staged-action **acceptance rate** (accepted + edited ÷ shown). Below 30% means the proactive layer is noise and needs tuning before anything else.
- **Trust:** undo rate per agent; permission revocations; "pause listening" toggles.
- **Economics:** $ per active user per day by slot; cache-hit rate; cap-hit events.
- **Retention:** D1 / D7 / D30 and weekly retention curves by persona.

---

## 7. Risk register

| Risk | Likelihood | Impact | Mitigation |
|---|---|---|---|
| Orb drag-and-drop doesn't work reliably across Finder and browsers | Medium | High (it's the signature interaction) | Spikes S1/S2; a custom-drag fallback; a Command Card drop zone |
| Apple ships an overlapping capability (Siri AI with on-screen awareness is in beta on macOS 27) | High | Medium–High | Differentiate on cross-app autonomy, living folders, and model choice; integrate *with* App Intents rather than competing with Siri |
| Anthropic, OpenAI, or Google desktop agents (e.g. Claude Cowork) cover the file and browser use cases, bundled into subscriptions users already pay for | High | High | Lead with the wordless UX and persistent folder agents, which chat-session products don't do; support BYOK for multiple providers |
| Prompt injection causes a harmful action | Medium | Severe (trust-ending) | Deterministic gate, taint, Seatbelt, raw-payload approvals, red-team suite |
| Recording-consent legal exposure | Medium | High | Meeting-only auto-capture, consent tooling, no raw audio retained, clear docs |
| API cost per user exceeds price | Medium | High | Sonnet-default brain, Haiku extraction, caching, caps, BYOK |
| TCC / permission friction kills activation | High | High | Just-in-time permission prompts; get value with minimal grants first (Fred needs only the extension) |
| Scope creep (the 7-products problem) | Very high | High | This phase plan plus the explicit cut list below |
| macOS updates break private-ish behaviours (AX of Finder, taps) | Medium | Medium | Test on betas each June; feature flags per mechanism |

---

## 8. Explicit cut list for v0 (Phases 1–2)

Not in v0: always-on ambient listening, in-person conversation capture, Tier 2/3 GUI hands, self-writing skills *without* approval, the Telegram/WhatsApp bridge, Safari support, Windows, teams/sharing, a skills marketplace, and a managed-billing plan. Each is a fine Phase 5+ item; none is needed to prove people want this.

---

## 9. Decisions needed from you

1. **Wedge:** living folders (recommended) or meeting-to-action as the first paid use case. This changes Phase 2 vs Phase 3 order and the landing page.
2. **Daemon language:** TypeScript/Bun (recommended) vs Python.
3. **Minimum macOS:** 15 (broader reach) vs 26 (simpler: `SpeechAnalyzer`, Containerization, newer audio APIs).
4. **Business model at launch:** BYOK-only vs BYOK plus a managed plan (see doc 05 §5).
5. **Team:** solo (16 weeks to beta) vs adding a Swift/macOS specialist (~10–11 weeks).
6. **Name:** "SquadDive" collides with Marvel's F.R.I.D.A.Y. and with existing apps. Fine as a codename; pick the public name before the demo goes viral.
