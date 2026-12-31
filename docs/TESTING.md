# Testing

SquadDive has three layers of checks. The first two cost nothing; only the end-to-end probes call a model.

| Layer | Command | Needs | Cost |
|---|---|---|---|
| Unit tests | `make test` | Nothing: no permissions, network or keys | Free |
| On-device checks | `make selftest`, `make prompt-check`, `make hands-probe`, `make cursors-probe`, `make windows-probe`, `make drops-probe` | A built app and its permissions | Free |
| End-to-end probes | `app/scripts/probe.sh --scratch --<name>-probe` | A built app, permissions and an API key | Model calls, billed to your key |

## Unit tests

```bash
make test                       # all suites
cd app && ./scripts/test.sh --filter Safety     # one suite
```

The tests use [Swift Testing](https://developer.apple.com/documentation/testing) and live in `app/Tests/SquadDiveTests/`:

| File | What it covers |
|---|---|
| `SafetyTests.swift` | The policy gate: hard-deny rules, read-only shell detection (including writes hidden in substitutions, pipes and wrappers), approval rules for scripts, clicks and MCP tools, secret detection |
| `ParsingTests.swift` | Intervals and times for loops, alarms and tasks; CSV/TSV tables; Markdown blocks; HTTP query strings; skill names |
| `CursorTests.swift` | When an agent's cursor counts as covered or off screen, and that its label never shows typed text |
| `AgentTests.swift` | The default crew, routing by name, page names, widget refresh defaults, old channel settings, each agent's tool set, prompts free of secrets, CrewLink, Live mode's instant commands, step streaming, sentence chunking for speech |
| `ConnectorTests.swift` | Connecting a service, against a small OAuth and MCP server the tests run themselves: sign-in, a second account, renewing a sign-in once for many calls, cancelling, keys, rules for tools, and finding a skill in a repository |
| `WindowTests.swift` | Each agent keeps to its own window, page and tab |
| `SetupTests.swift` | First-run setup: telling an Anthropic key from an OpenAI one, and never sending text that can't be a key |
| `UndoTests.swift` | Undoing what a shell command changed, however it names the file, and recording nothing when nothing changed |
| `BrandTests.swift` | The name as speech recognition writes it, and where the workspace lives |

Agent tests run against a temporary data folder (`SQUADDIVE_DATA_DIR`), never `~/.squaddive`, and keep secrets in memory
(`SQUADDIVE_KEYCHAIN=memory`), never in your Keychain.

`scripts/test.sh` is a thin wrapper around `swift test`. With only the Command Line Tools installed, it adds the framework
paths Swift Testing needs; with Xcode, it is the same as `swift test`. It also gives the tests a made-up home folder
(`SQUADDIVE_TEST_HOME`, debug builds only), so they never look at your SSH keys.

**Writing a test.** Put pure logic (parsing, policy decisions, routing) in a unit test. Anything that touches the UI,
permissions or other apps belongs in a probe instead. Use `@MainActor` on suites that touch main-actor types, and
`.serialized` when tests share the data folder.

## On-device checks

These run the real app (launched with `open`, so it has SquadDive's own permissions) and print a report. They make no model
calls.

| Command | What it checks |
|---|---|
| `make selftest` | Times each hand on this machine (AppleScript, AX, shell, screenshots) and verifies the sandbox blocks what it should |
| `make prompt-check` | Builds every agent's system prompt and tool set and checks for duplicates, unknown tool mentions, size limits and anything that looks like a secret. Uses the free token-counting endpoint for a size report |
| `make hands-probe` | Drives TextEdit and Calculator in the background and checks the front app and pointer don't change; checks Live mode's turn-ending rules |
| `app/scripts/probe.sh --scratch --aside-probe` | An agent's real clicks on a spot where its own pill lies reach the app behind it, and the user's own click still opens the pill. Takes the pointer for a few seconds once nobody is using the Mac. Free |
| `make cursors-probe` | Three agents work in Calculator, Dictionary and Font Book at once: each has its own cursor in the right window, your pointer and front app don't change, and the dashboard shows all three live |
| `make windows-probe` | Two agents share Chrome in windows that cover each other while the probe plays a user who moves, resizes, closes and browses away in them: clicks and keys land in the right window or not at all. Opens scratch pages in your Chrome and closes them again |
| `make drops-probe` | Drags agents from the dock onto a real Finder folder, file and window, gathers a group in the basket and drops it, then checks what an agent is told about the screen ("this"). Opens and closes its own sample windows |
| `app/scripts/probe.sh --scratch --caret-probe` | Clicks inside text in a TextEdit window behind yours and checks that what is typed next goes to the place clicked. Free, on a scratch document of its own |
| `app/scripts/probe.sh --scratch --squad-voice-probe` | Recorded speech goes through Live mode: fill the basket, drop agents on "this folder" and on a named one, split a sentence between three agents, "do the same for the other one". A stand-in model on this Mac answers; nothing is played and the microphone stays off. Opens and closes one Finder window |
| `app/scripts/probe.sh --scratch --parallel-probe` | Starts four agents in the same moment against the stand-in model and times when each one's first request leaves and how long the main thread is held. It measures scheduling, not models |
| `app/scripts/probe.sh --scratch --steps-probe` | Drives small test windows of its own: dry run leaves no trace, sends happen once, and presses that change nothing are stopped. `SQUADDIVE_PROBE_FOREGROUND=1` adds stolen focus and the pointing marks, once you've been idle for a few seconds |
| `app/scripts/probe.sh --key-probe` | The key check in setup: both providers refuse a made-up key and accept the stored one. Free, but uses the network |
| `SquadDive --doctor` | Permissions, models, voice, connections and storage, with a next step for each problem. `--json` for scripts |

With `SQUADDIVE_DROP_LIVE=1` and a scratch data folder, `--drops-probe` also lets the agents answer: three short requests on
Sonnet, about 60 cents.

`app/scripts/probe.sh` runs any flag the app understands. Pass `--scratch` to use a fresh, empty data folder:

```bash
app/scripts/probe.sh --scratch --vault-probe
app/scripts/probe.sh --scratch --gateway-probe
```

## End-to-end probes

The other `--*-probe` flags in `app/Sources/SquadDive/App/main.swift` exercise real features end to end: real agents doing real
work in real apps. They **call the model and cost money**, so run only the one you need, with `--scratch`:

```bash
app/scripts/probe.sh --scratch --team-probe       # group chats with real agents
app/scripts/probe.sh --scratch --routine-probe    # watch-and-learn against Calculator
```

`--showcase-probe` films the README's demos: `SQUADDIVE_SCENE` names a JSON file with the agents, windows and spoken lines,
`SQUADDIVE_FILM` the video, and `SQUADDIVE_BROWSER_PORT` a free port for the agents' browser. Real agents do the work, billed to your key.

`--tour film:board`, `film:agent` and `film:pages` go through the Board, adding an agent, and the README's pictures with real models.
`--drops-probe` with `SQUADDIVE_FILM=<file.mp4>` and `SQUADDIVE_DROP_FOLDER=<folder>` films one agent and a group on a copy of that folder.
`--learn-film` films Watch and learn with a real model: one expense is typed into a sample spreadsheet in a copy of Numbers the film opens for itself, the task is named, and an agent dropped on a folder of sample receipts logs them with what was learned. `SQUADDIVE_FILM_TRY=1` replays the routine twice with no model.
`--web-film` films an agent dropped on a page in the agents' own Chrome (`SQUADDIVE_BROWSER_PORT`), asked to save what the page lists as a spreadsheet.
`--this-run` says one sentence with “this” in it while the pointer is on a page in the agents' own Chrome, and prints what “this” was and the agent's answer. `SQUADDIVE_THIS_LOOK=light` only saves the page's picture.
`--same-tab` puts two agents in one tab of the agents' own Chrome. `SQUADDIVE_SAME=check` has both type at once and reads back every field, without a model;
`invoice` and `chess` are real runs, and `SQUADDIVE_FILM` records them. It needs a scratch `SQUADDIVE_DATA_DIR` and a free `SQUADDIVE_BROWSER_PORT`.
`--clipboard` has two agents copy and paste at the same moment in TextEdit and on a page, without a model, and compares a fingerprint of your clipboard
before and after. It needs the same two, and TextEdit closed.
`--learn-film`, `--web-film` and `--this-run` move the real pointer and type on the real keyboard, need a scratch `SQUADDIVE_DATA_DIR`, and stop if another app comes to the front.
The films in `docs/media` are animated WebP at the size they were recorded: full color, and sharp where a GIF isn't.

`--press-probe <pages>` presses every button on those pages, one by one, and says what each did. `--press-probe menus` uses every item of
the menu bar, of the icon by the clock and of the Dock icon. Run them in a copy with its own data (`SQUADDIVE_DATA_DIR`) and no key.
`--tour` can teach an agent your voice without a microphone: `SQUADDIVE_LESSON_FEED` names a folder with the three spoken lines (`0.aiff` to
`2.aiff`), and `SQUADDIVE_TOUR_AGENT` the agent's name.
`--press-probe sweep` with `MallocScribble=1` asks every page what is under the pointer while the pages change, to find what was let go too early.

`make bench` gives a model nine real jobs and three agents a shared one, and checks the results with code. It opens small test
apps of its own, works in the background, and costs from a few cents to about a dollar a model. See [BENCHMARKS](../BENCHMARKS.md).
`--bench-instant` times the commands that need no model.

To see how a lost connection is handled, set `SQUADDIVE_TEST_DROP=1`: the first answer that uses a tool is cut off once.

`app/scripts/probe.sh --scratch --demo-faces` films the agents' faces turning into the orb and back, into `ui-shots/faces-light`. `--demo-pour` films the glass flowing out of
the dock and back, into `ui-shots/pour-light`. Neither runs a model.

Each probe's comment at the top of its `App/Probes*.swift` file says what it does and what it needs.

## Screenshots

`make screenshots` puts every surface on screen in each state with sample data, saves crisp PNGs to `docs/ui-shots/`, and
uses a scratch data folder. Only SquadDive's own windows are captured, over a plain backdrop, so nothing else on your screen
ends up in the images. Look at the results before committing them.

## Before sending a change

```bash
make test
make app && make selftest && make prompt-check
```

If you changed the UI, run `make screenshots` and look at the affected images.
