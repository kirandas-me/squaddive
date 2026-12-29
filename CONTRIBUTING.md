# Contributing to SquadDive

Thanks for helping. This guide covers how to get set up, the conventions the code follows, and how to send a change.

## Getting set up

Follow [docs/SETUP.md](docs/SETUP.md) to build and run the app. The short version:

```bash
cp .env.example .env     # add your ANTHROPIC_API_KEY
make app && make run
make test
```

Create the `SquadDive Local Dev` signing identity (setup step 3) before you start; otherwise macOS asks for permissions again
after every rebuild.

Use a scratch data folder when you experiment, so your real agents and memory stay untouched:

```bash
open -n --env SQUADDIVE_DATA_DIR=/tmp/squaddive-dev app/build/SquadDive.app
```

## Finding your way around

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) explains how the pieces fit and maps the code. Every source file starts with a
comment saying what it is for.

## Conventions

- **Swift 6, strict concurrency.** UI and shared state are `@MainActor`. Don't block the main thread with file, process or
  network work; use `Task.detached` or a background queue and hop back.
- **No new dependencies without discussion.** The app has one external package (FluidAudio). Prefer system frameworks.
- **Comments say why**, in plain sentences. Start a new file with a `///` comment that says what it is for.
- **Prompts and tool descriptions are capability-first.** Describe what a tool can do and its constraints, not a list of
  example uses. Run `make prompt-check` after changing them.
- **Safety rules are code.** New actions that send, delete, pay or write outside safe places must be classified in
  `Agent/Policy.swift`, with a test in `Tests/SquadDiveTests/SafetyTests.swift`.
- **UI follows the theme.** Use `Palette` in `UI/Theme.swift`: one accent for interaction and live work, amber only for
  "needs you", red only for failure, agent colors only as small marks, glow only for live states. Give icon-only buttons
  an accessibility label.
- **Names live in `App/Brand.swift`.** Don't hard-code the app name, bundle id or `~/.squaddive`.
- **Never log secrets.** Pass anything that might contain one through `Vault.shared.redact`.

## Sending a change

1. Open an issue first for anything larger than a fix, so we can agree on the approach.
2. Keep each pull request to one change, with tests where the logic can be tested.
3. Before you push:
   ```bash
   make test
   make lint
   make app && make selftest && make prompt-check
   ```
4. For UI changes, run `make screenshots` and include before and after images in the pull request.
5. Describe what changed and how you checked it. Say which end-to-end probes you ran, if any.

`main` only takes pull requests. Each one has to pass the `checks`, `test` and `app` jobs and be approved by a maintainer before it
merges, and a new push needs a new approval. The rules are in [.github/rulesets/main.json](.github/rulesets/main.json).

Never commit `.env`, keys, tokens, personal data, or screenshots that show your own files, names or screen.

## Releasing

Maintainers: [docs/RELEASING.md](docs/RELEASING.md) has the steps. GitHub builds the download, installs and checks it on clean Macs,
and puts it on a draft release that a maintainer publishes. Pull requests that change the release scripts build and check the
download too, without making a release.

## Reporting bugs

Use the bug report template. Include your macOS version, how you built the app, the steps, and what you expected. Logs are in
`~/.squaddive/audit` and Console.app (search for "SquadDive"); check them for personal information before attaching.

Security issues go through [SECURITY.md](SECURITY.md), not public issues.

## Code of conduct

Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
