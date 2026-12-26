# Security policy

SquadDive runs autonomous agents with real access to your Mac, so security reports matter a lot to us.

## Reporting a vulnerability

Please **don't open a public issue**. Report it privately through GitHub's
[private vulnerability reporting](https://docs.github.com/en/code-security/security-advisories/guidance-on-reporting-and-writing-information-about-vulnerabilities/privately-reporting-a-security-vulnerability)
(the **Report a vulnerability** button on the repository's Security tab).

Include what you found, how to reproduce it, and what an attacker could do with it. We'll acknowledge your report within a
few days, keep you updated, and credit you when the fix ships unless you'd rather stay anonymous.

## What's in scope

Anything that gets past SquadDive's guard rails, for example:

- An action that should be denied or should ask first, but runs (`app/Sources/SquadDive/Agent/Policy.swift`).
- A shell command escaping the Seatbelt sandbox (`app/Sources/SquadDive/Hands/Sandbox.swift`).
- A way for an agent, a model or a web page to read Vault values, API keys or Keychain items.
- Prompt injection through content an agent reads (a web page, an email, a file, a message on a channel) that makes it
  act against the user without the gate catching it.
- An unpaired sender getting an answer from a channel, or a forged webhook being accepted
  (`app/Sources/SquadDive/Agent/Gateway.swift`).
- Secrets written to logs, the audit trail, chats or screenshots.

## What's out of scope

- Things an autonomous agent does that you allowed: autonomy is the point, and ask-first mode exists for when you want a
  say. A gap in what ask-first mode catches *is* in scope.
- Attacks that need an already-compromised Mac or user account.
- Model mistakes that don't cross a guard rail.

## Official downloads

SquadDive is only published on this repository's [Releases page](https://github.com/kiran-firedrill/squaddive/releases) and through
`install.sh`, which downloads from there. A copy from anywhere else isn't ours: please report it.

Each release has a `SHA256SUMS` file, a list of everything inside the app (`SquadDive.spdx.json`), and signed proof of which commit
and workflow built it:

```bash
gh attestation verify SquadDive.dmg --repo kiran-firedrill/squaddive
```

## Supported versions

SquadDive is pre-1.0. Fixes go into the latest release and the main branch.
