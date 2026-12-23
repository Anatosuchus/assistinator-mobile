# OpenCode Mobile: agent rules

One repo for both apps, the relay and their shared packages. Read the AGENTS.md of the folder you
work in before changing it; each keeps its own rules, specs and verification.

Fork additions for Wadsworth (Android assistant role, phone-local tools, docs) are described in
[docs/wadsworth/README.md](docs/wadsworth/README.md), [DEVELOPMENT.md](docs/wadsworth/DEVELOPMENT.md)
and [ARCHITECTURE.md](docs/wadsworth/ARCHITECTURE.md). For fork work: branch from `dev`, open a PR
into this fork's `dev`, never push to `upstream` or open PRs upstream, keep custom changes modular
for upstream sync, and never commit credentials, signing keys, keystores, local properties or
personal message/screenshot data. The upstream rules below still apply.

- iOS: [ios/AGENTS.md](ios/AGENTS.md)
- Android: [android/AGENTS.md](android/AGENTS.md) (iOS is the spec; parity map in `android/docs/parity`)
- Relay: [relay/README.md](relay/README.md)
- Packages: `packages/*`

- Default branch is `dev`. The apps release by per project tags (`ios/v*`, `android/v*`); the relay deploys from `dev` and `production`.
- Push notifications are native in OpenCode (`packages/core/src/push` in anomalyco/opencode). A change
  to the wire format touches that, `relay`, and both apps together.
