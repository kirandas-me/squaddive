# Setting up SquadDive

**Most people don't need this page:** [download SquadDive](../README.md#install) and it walks you through setup. This guide is for
building it from source, and for the optional pieces. Only the first four steps are required.

- [1. Install the toolchain](#1-install-the-toolchain)
- [2. Choose a model](#2-choose-a-model)
- [3. (Recommended) Create a signing identity](#3-recommended-create-a-signing-identity)
- [4. Build and run](#4-build-and-run)
- [5. Grant permissions](#5-grant-permissions)
- [Optional integrations](#optional-integrations)
- [Where things live](#where-things-live)
- [Troubleshooting](#troubleshooting)
- [Uninstall](#uninstall)

## 1. Install the toolchain

You need macOS 14 or later on Apple Silicon and a Swift 6 toolchain. Either works:

- **Command Line Tools** (small, enough for everything here):
  ```bash
  xcode-select --install
  ```
- **Xcode** from the App Store.

Check it with `swift --version`; it should report Swift 6.0 or later.

## 2. Choose a model

The simplest way is an API key from [Anthropic](https://console.anthropic.com/settings/keys),
[OpenAI](https://platform.openai.com/api-keys) **or** [Google (Gemini)](https://aistudio.google.com/apikey). One is enough; with several, every agent and chat can pick any of
those providers' models. Google's free tier covers some Gemini models, and Google may use what is sent on it to improve its products. Usage is billed to that key, so set a spending limit with the provider if you want a hard cap. SquadDive also
has its own budgets in Settings › Usage.

The easiest way is to skip this step: SquadDive asks for the key when it first opens, checks it, and saves it in your Keychain. To
keep it in a file instead, copy the example and fill in the keys you have:

```bash
cp .env.example .env
open -e .env
```

`.env` is git-ignored. SquadDive reads keys in this order, and the first one found wins:

1. The environment variables `ANTHROPIC_API_KEY` (or `SQUADDIVE_ANTHROPIC_KEY`), `OPENAI_API_KEY` and `GEMINI_API_KEY`
2. `.env` in the project root, then `app/.env` (the build records where the project is)
3. `~/.squaddive/.env`
4. The macOS Keychain (the setup window, or Settings › General › Brain › paste a key › Save)

### Other models

All of these are in Settings › General › Brain, and in setup:

| | What you need |
|---|---|
| **OpenRouter** | A key from [openrouter.ai](https://openrouter.ai/settings/keys) (or `OPENROUTER_API_KEY`) |
| **ChatGPT plan** | The [Codex CLI](https://developers.openai.com/codex/cli). Run `codex login` in Terminal and choose ChatGPT. SquadDive starts Codex in the background with Codex's own tools switched off, and never reads its sign-in files |
| **Ollama** | [Ollama](https://ollama.com) running, with a model that can use tools |
| **LM Studio** | Its local server running, and a model loaded with a context of 32k or more |
| **Your own server** | The address of any OpenAI-compatible server, and its key if it has one |

Local models cost nothing and need no key. An agent's instructions and tools take about 15,000 tokens before you say anything, so
the context matters as much as the model.

## 3. (Recommended) Create a signing identity

macOS ties permissions like Accessibility and Screen Recording to an app's code signature. An unsigned (ad-hoc) build gets a
new signature every time you rebuild, so macOS forgets the permissions and asks again. A local signing identity fixes that.
It is free and stays on your Mac.

1. Open **Keychain Access** and choose **Keychain Access › Certificate Assistant › Create a Certificate…**
2. Name it exactly `SquadDive Local Dev`.
3. Set **Identity Type** to *Self-Signed Root* and **Certificate Type** to *Code Signing*.
4. Click **Create**, then **Done**.

Check it is there:

```bash
security find-identity -p codesigning | grep "SquadDive Local Dev"
```

The build script uses this identity automatically when it exists. To sign with a different identity, set `SQUADDIVE_SIGN_ID`:

```bash
SQUADDIVE_SIGN_ID="Apple Development: Your Name (TEAMID)" make app
```

## 4. Build and run

From the repository root:

```bash
make app    # → app/build/SquadDive.app
make run
```

The first build fetches dependencies and takes a few minutes; later builds are faster. You can also run the script directly
with `cd app && ./scripts/build-app.sh`.

Always launch with `open` (which is what `make run` does), not by running the binary inside the bundle. That way macOS
attributes permissions to SquadDive rather than to your terminal.

SquadDive sits in the Mac's Dock and the menu bar while it runs (Settings can hide the Dock icon). Look for the agent dock (a column of agent letters) at the edge of the screen.

## 5. Grant permissions

macOS asks for each permission the first time a feature needs it. Settings › Access shows them all live, with a button to
open the right pane of System Settings.

| Permission | What it's for | Needed for |
|---|---|---|
| Accessibility (called Device Control and Data Access on macOS 27.0 to 27.2, and System & App Protection Override from 27.3) | Reading app UI and sending clicks and keystrokes | Almost everything that works in apps |
| Screen Recording | Pictures of app windows when the UI can't be read as text | Vision fallback, background hands |
| Automation (per app) | AppleScript control of apps like Finder, Mail and your browser | Scripting apps |
| Microphone | Push-to-talk, "Hey" and an agent's name and Live mode. Speech is recognized on the Mac, so macOS Speech Recognition isn't needed | Voice |
| Full Disk Access (optional) | Reading Messages and other protected folders | iMessage channel, personal index |
| Contacts, Calendars, Reminders (optional) | Names, events and reminders | Personal features |

On macOS 27.3 and later there is no prompt for the first one: in **System Settings › Privacy & Security › System & App
Protection Override**, click **+**, choose SquadDive, then **Override System Protections**. **Choose Apps** also works, but
then agents can only work in the apps you picked.

If a permission seems stuck after a rebuild, see [Troubleshooting](#troubleshooting).

## Optional integrations

All of these are off until you set them up, and each one is configured inside the app.

- **Google (Gmail, Calendar, Tasks, Contacts):** Settings › Extensions › Google. Google requires you to create your own
  OAuth client once (about two minutes, free); that page shows the steps. After that, each account you add only needs a sign-in.
- **Messaging channels (Telegram, iMessage/SMS):** Settings › Channels. Each channel lists what it needs; tokens go into the Vault, never into a file. New contacts must pair with a code before an agent answers
  them.
- **Connectors, skills and plugins:** Settings › Extensions. You can import the MCP servers you already use in Claude
  Desktop and Claude Code. Skills in `~/.claude/skills` are picked up too; switch that off in the same place.
- **Claude Code and Codex as workers:** install the official `claude` and/or `codex` CLIs and sign in to them as usual.
  SquadDive runs them headless for big coding tasks and never reads their credentials.
- **Voice:** speech recognition (Parakeet) and the neural voice (Phonon) are downloaded on first use and run on-device. Settings ›
  General has others: Apple's recognizer (macOS 26, names), Qwen3 (about 1 GB, for Chinese, Japanese, Korean, Arabic, Hindi and
  more; Apple silicon), Kokoro voices (about 200 MB, macOS 15) and Google's cloud speech, which sends sound to Google. They are
  downloaded only when you press Download, and can be deleted there.
- **Gemma on your Mac:** install [Ollama](https://ollama.com/download), then Settings › General › Brain › Other models › Ollama offers the
  size that suits your Mac's memory and downloads it.
- **Your squad in other agents:** `SquadDive --mcp` is an MCP server that hands work to the SquadDive you have open. To add it to
  Claude Code:
  ```bash
  claude mcp add squaddive -- /Applications/SquadDive.app/Contents/MacOS/SquadDive --mcp
  ```
  Any other MCP client takes the same command.
- **The memory graph view:** prebuilt in `app/Resources/MemoryGraph`. Rebuild it only if you change
  `app/Web/memory-graph/main.js` (needs Node): `app/Web/memory-graph/build.sh`.

## Where things live

Fresh installs use `~/.squaddive/`. If only the previous workspace exists, SquadDive keeps using it in place so saved file paths, agents, chats and schedules still work. If both folders exist, SquadDive uses the new one. Set `SQUADDIVE_DATA_DIR` to select a specific workspace.

The macOS bundle identifier and Keychain service are unchanged. Reuse your existing signing identity to keep macOS permissions across builds. A new signing identity can trigger fresh permission prompts.

| What | Where |
|---|---|
| Agents, memory, chats, tasks, logs, undo history | `~/.squaddive/` (override with `SQUADDIVE_DATA_DIR`) |
| API keys (if saved in the app) and Vault items | macOS Keychain, service `com.agentos.shell` |
| Preferences | `defaults read com.agentos.shell` |
| SquadDive's own browser profile | `~/.squaddive/browser-profile` |

`SQUADDIVE_DATA_DIR` is handy for trying things out without touching your real data:

```bash
open -n --env SQUADDIVE_DATA_DIR=/tmp/squaddive-scratch app/build/SquadDive.app
```

## Troubleshooting

**Not sure what's wrong?** This checks permissions, the model, voice, connections and storage, and says what to do about each
problem. Settings › Access › Copy diagnostics gives the same report. It contains no keys or personal content.

```bash
/Applications/SquadDive.app/Contents/MacOS/SquadDive --doctor
```

**macOS says it can't check SquadDive, or that it's damaged.**
The download isn't signed with an Apple Developer ID yet. Open **System Settings › Privacy & Security** and click **Open Anyway**,
or use the [one-line installer](../README.md#install), which checks the download's SHA-256 instead.

**"SquadDive would like to control this computer" keeps coming back, or a permission is on but doesn't work.**
The app was rebuilt with a different signature. Create the signing identity in [step 3](#3-recommended-create-a-signing-identity),
rebuild, then in System Settings › Privacy & Security remove SquadDive from the list and add it again.

**The build fails with `no such module 'Testing'` when running tests.**
Use `make test` (or `app/scripts/test.sh`). It adds the framework paths that the Command Line Tools need.

**After an update macOS asks for the permissions again.**
Until SquadDive is signed with an Apple Developer ID, macOS treats each version as a new app. System Settings may still show
SquadDive as on, but that entry belongs to the old version. In SquadDive, open Settings › Access and click **Open Settings…** next to the
permission. That removes the old entry, and you can turn SquadDive on again. In 0.1.5 and earlier, remove SquadDive from the list
in System Settings yourself (select it and click **−**), then add it again.

**It says there is no API key.**
Check the key name in `.env` is exactly `ANTHROPIC_API_KEY` or `OPENAI_API_KEY` and that the file is in the repository root. Settings › General
shows where the key was found.

**Hotkeys do nothing.**
Another app may own the same shortcut. ⌥Space and ⌃⌥Space both open the command bar; try the other one. The full list is
in Settings › General.

**Something an agent did needs reversing.**
Press ⌃⌥Z, type `/undo`, or open Activity › Files and use Rewind.

**Check the machine without spending anything.**
`make selftest` measures each hand and checks the sandbox. It makes no model calls.

## Uninstall

1. Quit SquadDive (⌘Q, or its icon by the clock).
2. Delete SquadDive from Applications. If you built it, delete `app/build/SquadDive.app` and the repository.
3. Delete your data: `~/.squaddive`.
4. Remove saved keys and Vault items: in Keychain Access, search for `com.agentos.shell` and delete the entries.
5. Remove preferences: `defaults delete com.agentos.shell`.
6. In System Settings › Privacy & Security, remove SquadDive from each list it appears in.
