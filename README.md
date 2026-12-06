# Friday

A native macOS agent that operates your Mac for you: faster than you can, without screenshots wherever possible.

- **Hands:** in-process AppleScript/JXA, the Accessibility tree, menu-bar navigation, shell, and vision (screenshot + mouse/keyboard) as the fallback.
- **Brain:** Claude, with Opus 5.5 by default.
- **Safety:** a deterministic gate. Irreversible actions wait for ⌥↩; a short hard-deny list holds in every mode.
- **Interface:** a Liquid Glass command bar (⌃⌥Space) and a HUD under the menu bar.

See [`docs/06_NATIVE_AGENT_ARCHITECTURE.md`](docs/06_NATIVE_AGENT_ARCHITECTURE.md) for the architecture, measured results and roadmap.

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
