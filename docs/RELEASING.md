# Releasing

GitHub builds, checks and drafts every release. You write the notes and press Publish.

Every merge to `main` that changes the app builds a new `SquadDive.dmg` and puts it on the draft of the current `VERSION`, so the draft
is always the newest code. Nobody sees it until you publish it. The download buttons in the README and on the website, and
`install.sh`, all use `releases/latest/download/SquadDive.dmg`, which GitHub points at the newest published release. Publishing is all
it takes to update them.

## Make a release

1. **Bump.** Set `VERSION` in [`app/scripts/build-app.sh`](../app/scripts/build-app.sh). The build number rises by itself: it counts
   commits, so don't rewrite the history of `main` between releases.
2. **Write the notes** in `docs/releases/v<version>.md`. They become the text of the release.
3. **Merge to `main`**, pull, and check:
   ```bash
   make release-check
   ```
   It wants a clean copy of `origin/main`, a version that is new and has finished notes, no secrets or broken links, and passing tests.
4. **Watch** the [Release workflow](../.github/workflows/release.yml): `gh run watch`. It takes roughly 10 to 15 minutes, and
   longer with notarization. It tests the commit, builds the DMG, then installs it with `install.sh` on two clean Macs that didn't build it,
   where a damaged download must be refused and the app must start, stay up and quit. Only then does it make the draft.
5. **Publish.** Read the draft on the Releases page and press **Publish release**. That also makes the tag.
6. **Wait for green.** [Verify release](../.github/workflows/verify-release.yml) starts by itself, downloads the release as a user
   would, checks it and installs it. If it fails, GitHub emails you: take the release back.

To build a draft again, open Actions › Release › Run workflow and pick `main`. Pushing a tag (`git tag v0.2.0 && git push origin
v0.2.0`) works too. From then on merges leave that version alone, so its files stay the ones of the tagged commit. A published
release is never changed.

The files on a release:

| File | What it is |
|---|---|
| `SquadDive.dmg` | The app |
| `SquadDive.spdx.json` | What is inside it: every package and bundled library, with versions and licenses (SPDX) |
| `SHA256SUMS` | Checksums of both. `install.sh` checks the DMG against it |

**While the repository is private** GitHub doesn't offer attestations, the signed proof of which workflow and commit built a
file. That step is skipped with a notice. After making the repository public, run the Release workflow again before you publish, as
a new run: "Re-run jobs" on an old run still counts as private. Verify release fails on a release without attestations.

## Take a release back

1. Point the download link and the installer at the last good release:
   ```bash
   gh release edit v0.1.0 --latest
   ```
   If there is no earlier release, hide the broken one with `gh release edit v0.2.0 --draft`. Downloads then fail until the next one.
2. Say what is wrong at the top of the broken release's text, so nobody downloads it by hand.
3. Fix it and release a **new** version. Don't move a tag or replace files: people check them against their checksums.

SquadDive offers the fix to people who already installed it within a day, or when they choose **Check for Updates…**.

## Signing

What the app is signed with decides what people see. The workflow picks it from the repository secrets (Settings › Secrets and
variables › Actions).

| | First open of the DMG | After an update | Secrets |
|---|---|---|---|
| **Ad hoc** (no secrets) | Blocked until **Open Anyway** | macOS asks for Accessibility and Screen Recording again | None |
| **Self-signed** | Blocked until **Open Anyway** | Permissions stay | `SQUADDIVE_SIGNING_P12`, `SQUADDIVE_SIGNING_PASSWORD` |
| **Developer ID, notarized** | Opens after the usual question | Permissions stay | Those two and the three `SQUADDIVE_NOTARY` ones |

The one-line installer skips the first-open block in every case. Changing from one kind to another makes macOS ask for the
permissions once more, so choose early and keep the same certificate.

### Self-signed

Make a certificate as in [step 3 of the setup guide](SETUP.md), with a name of its own, such as `SquadDive Releases`. Turn on
**Let me override defaults** and make it valid for 3650 days, because a new certificate loses everyone's permissions. In Keychain Access, export it with its private key as a `.p12` with a password. Then:

```bash
base64 -i SquadDive.p12 | gh secret set SQUADDIVE_SIGNING_P12
gh secret set SQUADDIVE_SIGNING_PASSWORD
```

Keep the `.p12` and its password somewhere safe, never in the repository. If they are lost, everyone grants the permissions again.

### Developer ID and notarization

This needs a paid Apple Developer Program membership.

1. Create a **Developer ID Application** certificate, export it as a `.p12`, and set the two secrets above with it.
2. In App Store Connect, under Users and Access › Integrations, create a team API key with the Developer role and download its
   `.p8` file. Then:
   ```bash
   gh secret set SQUADDIVE_NOTARY_KEY < AuthKey_XXXXXXXXXX.p8
   gh secret set SQUADDIVE_NOTARY_KEY_ID
   gh secret set SQUADDIVE_NOTARY_ISSUER
   ```

The next release is notarized: the app is signed with the hardened runtime and
[its entitlements](../app/scripts/SquadDive.entitlements), Apple checks the app and then the DMG, and both get the ticket stapled on.
If Apple refuses, the workflow fails with Apple's log and there is no draft. Then remove the **Open Anyway** steps from the README and
the notes.

Before the first notarized release, try the hardened runtime on your own Mac: it can block things the normal build may do.
Build with `SQUADDIVE_HARDENED=1 make app`, then use your voice, let an agent control another app, and run `make selftest`.

## By hand

`make dmg` builds the same files into `app/build/dist`, and `make smoke` checks them. `make release-draft` does both and makes the draft
from your Mac, but files built there have no attestation, so Verify release will fail on them. Use it only if GitHub can't build.
