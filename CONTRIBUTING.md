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
   make app && make selftest && make prompt-check
   ```
4. For UI changes, run `make screenshots` and include before and after images in the pull request.
5. Describe what changed and how you checked it. Say which end-to-end probes you ran, if any.

Never commit `.env`, keys, tokens, personal data, or screenshots that show your own files, names or screen.

## Releasing

GitHub builds the download. The [Release workflow](.github/workflows/release.yml) builds `SquadDive.dmg` and `SHA256SUMS` and
puts them on a **draft** release. Nobody sees a draft until a maintainer publishes it on GitHub.

1. Set `VERSION` in `app/scripts/build-app.sh` and write the notes in `docs/releases/v<version>.md`.
2. Merge to `main`, then push a matching tag:
   ```bash
   git tag v0.1.0 && git push origin v0.1.0
   ```
   You can also run the workflow by hand from the Actions tab (or `gh workflow run Release`) to rebuild the draft from `main`.
3. Check the draft on the Releases page and publish it.

The workflow refuses a tag that doesn't match `VERSION` and never touches a published release. Pull requests that change the
build scripts or the workflow build the DMG too, as a workflow artifact, without making a release.

**Signing.** Without secrets the app is signed ad hoc, which macOS treats as a new app after every update, so people grant
Accessibility and Screen Recording again. To keep those permissions across updates, add a code signing identity as two
repository secrets: `SQUADDIVE_SIGNING_P12` (the base64 of a `.p12` export of the certificate and its private key) and
`SQUADDIVE_SIGNING_PASSWORD` (its password). Always sign releases with the same identity. `make release-draft` does the same
job from your own Mac with your local identity.

## Reporting bugs

Use the bug report template. Include your macOS version, how you built the app, the steps, and what you expected. Logs are in
`~/.squaddive/audit` and Console.app (search for "SquadDive"); check them for personal information before attaching.

Security issues go through [SECURITY.md](SECURITY.md), not public issues.

## Code of conduct

Everyone taking part is expected to follow the [Code of Conduct](CODE_OF_CONDUCT.md).
