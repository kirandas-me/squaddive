# Setting up Friday

This guide takes you from a fresh clone to a running Friday, then covers the optional pieces. Only the first four steps are
required.

- [1. Install the toolchain](#1-install-the-toolchain)
- [2. Add your API key](#2-add-your-api-key)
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

## 2. Add your API key

Friday needs an [Anthropic API key](https://console.anthropic.com/). Usage is billed to that key, so set a spending limit in
the Anthropic console if you want a hard cap. Friday also has its own budgets on the Usage page.

Copy the example file and fill in the key:

```bash
cp .env.example .env
open -e .env
```

`.env` is git-ignored. Friday reads keys in this order, and the first one found wins:

1. The environment variables `FRIDAY_ANTHROPIC_KEY` or `ANTHROPIC_API_KEY`
2. `.env` in the project root, then `app/.env` (the build records where the project is)
3. `~/.friday/.env`
4. The macOS Keychain (Settings › General › Brain › paste a key › Save)

An OpenAI key (`OPENAI_API_KEY`) is optional. With both keys, every agent and chat can pick either provider's models.

## 3. (Recommended) Create a signing identity

macOS ties permissions like Accessibility and Screen Recording to an app's code signature. An unsigned (ad-hoc) build gets a
new signature every time you rebuild, so macOS forgets the permissions and asks again. A local signing identity fixes that.
It is free and stays on your Mac.

1. Open **Keychain Access** and choose **Keychain Access › Certificate Assistant › Create a Certificate…**
2. Name it exactly `Friday Local Dev`.
3. Set **Identity Type** to *Self-Signed Root* and **Certificate Type** to *Code Signing*.
4. Click **Create**, then **Done**.

Check it is there:

```bash
security find-identity -p codesigning | grep "Friday Local Dev"
```

The build script uses this identity automatically when it exists. To sign with a different identity, set `FRIDAY_SIGN_ID`:

```bash
FRIDAY_SIGN_ID="Apple Development: Your Name (TEAMID)" make app
```

## 4. Build and run

From the repository root:

```bash
make app    # → app/build/Friday.app
make run
```

The first build fetches dependencies and takes a few minutes; later builds are faster. You can also run the script directly
with `cd app && ./scripts/build-app.sh`.

Always launch with `open` (which is what `make run` does), not by running the binary inside the bundle. That way macOS
attributes permissions to Friday rather than to your terminal.

Friday has no Dock icon. Look for it in the menu bar and for the crew dock (a column of orbs) at the edge of the screen.

## 5. Grant permissions

macOS asks for each permission the first time a feature needs it. Settings › Access shows them all live, with a button to
open the right pane of System Settings.

| Permission | What it's for | Needed for |
|---|---|---|
| Accessibility | Reading app UI and sending clicks and keystrokes | Almost everything that works in apps |
| Screen Recording | Pictures of app windows when the UI can't be read as text | Vision fallback, background hands |
| Automation (per app) | AppleScript control of apps like Finder, Mail and your browser | Scripting apps |
| Microphone | Push-to-talk, wake word and Live mode | Voice |
| Speech Recognition | The wake word | "Hey Friday" |
| Full Disk Access (optional) | Reading Messages and other protected folders | iMessage channel, personal index |
| Contacts, Calendars, Reminders (optional) | Names, events and reminders | Personal features |

If a permission seems stuck after a rebuild, see [Troubleshooting](#troubleshooting).

## Optional integrations

All of these are off until you set them up, and each one is configured inside the app.

- **Google (Gmail, Calendar, Tasks, Contacts):** Settings › General › Google Account. Google requires you to create your own
  OAuth client once (about two minutes, free); the "How to set it up" section in the app walks through it.
- **Messaging channels (Telegram, iMessage/SMS, Slack, WhatsApp, phone calls):** the Channels page. Each channel lists the
  token it needs; tokens go into the Vault, never into a file. New contacts must pair with a code before an agent answers
  them.
- **MCP servers, skills and plugins:** the Extensions page. You can import the MCP servers you already use in Claude
  Desktop and Claude Code. Skills in `~/.claude/skills` are picked up too; switch that off on the Extensions page.
- **Claude Code and Codex as workers:** install the official `claude` and/or `codex` CLIs and sign in to them as usual.
  Friday runs them headless for big coding tasks and never reads their credentials.
- **Voice:** speech recognition (Parakeet) and the neural voice (Phonon) are downloaded on first use and run on-device.
- **The memory graph view:** prebuilt in `app/Resources/MemoryGraph`. Rebuild it only if you change
  `app/Web/memory-graph/main.js` (needs Node): `app/Web/memory-graph/build.sh`.

## Where things live

| What | Where |
|---|---|
| Agents, memory, chats, tasks, logs, undo history | `~/.friday/` (override with `FRIDAY_DATA_DIR`) |
| API keys (if saved in the app) and Vault items | macOS Keychain, service `com.agentos.shell` |
| Preferences | `defaults read com.agentos.shell` |
| Friday's own browser profile | `~/.friday/browser-profile` |

`FRIDAY_DATA_DIR` is handy for trying things out without touching your real data:

```bash
open -n --env FRIDAY_DATA_DIR=/tmp/friday-scratch app/build/Friday.app
```

## Troubleshooting

**"Friday would like to control this computer" keeps coming back, or a permission is on but doesn't work.**
The app was rebuilt with a different signature. Create the signing identity in [step 3](#3-recommended-create-a-signing-identity),
rebuild, then in System Settings › Privacy & Security remove Friday from the list and add it again.

**The build fails with `no such module 'Testing'` when running tests.**
Use `make test` (or `app/scripts/test.sh`). It adds the framework paths that the Command Line Tools need.

**It says there is no API key.**
Check the key name in `.env` is exactly `ANTHROPIC_API_KEY` and that the file is in the repository root. Settings › General
shows where the key was found.

**Hotkeys do nothing.**
Another app may own the same shortcut. ⌥Space and ⌃⌥Space both open the command bar; try the other one. The full list is
on the Features page (⌘/ in the main window).

**Something an agent did needs reversing.**
Press ⌃⌥Z, type `/undo`, or open the Files page and use Rewind.

**Check the machine without spending anything.**
`make selftest` measures each hand and checks the sandbox. It makes no model calls.

## Uninstall

1. Quit Friday from the menu bar.
2. Delete `app/build/Friday.app` (and the repository, if you like).
3. Delete your data: `~/.friday`.
4. Remove saved keys and Vault items: in Keychain Access, search for `com.agentos.shell` and delete the entries.
5. Remove preferences: `defaults delete com.agentos.shell`.
6. In System Settings › Privacy & Security, remove Friday from each list it appears in.
