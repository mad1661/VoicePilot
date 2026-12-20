# Contributing to VoicePilot

Thanks for your interest in VoicePilot. This project is a native macOS menu-bar agent plus an optional local MLX training pipeline. We welcome bug reports, documentation improvements, and focused code changes.

## Getting started

1. Fork and clone the repository.
2. Install **Xcode Command Line Tools** on an Apple Silicon Mac (macOS 15+).
3. Build the app: `./scripts/build-app.sh`
4. Run core tests (macOS or Linux CI): `swift test --filter VoicePilotCoreTests`
5. Run training utilities tests: `PYTHONPATH=. python3 -m unittest discover -s training/tests`

## What to work on

- Accessibility coverage and action executor reliability
- On-device speech and speaker verification accuracy
- Vision fallback (ScreenCaptureKit) quality and coordinate mapping
- Router / planner accuracy and safety gates
- Docs, samples, and test coverage

Open an issue before large refactors or new subsystems so we can align on design.

## Pull request guidelines

- Keep changes **focused** and explain the problem and fix in the PR description.
- Match existing Swift style and module boundaries (`VoicePilotCore` = portable logic, `VoicePilotMac` = AppKit / system APIs).
- Add or update tests for core logic in `Tests/VoicePilotCoreTests` when behavior changes.
- Do **not** commit personal data, API keys, voiceprints, live traces, or downloaded model weights.
- Use generic examples in docs and fixtures (see `training/fixtures/`).

## Code of conduct

Be respectful and constructive. We want contributors of all experience levels to participate comfortably.

## Security

VoicePilot can control the desktop and may send screenshots to a planner you configure. Report sensitive issues privately to the repository maintainers rather than in a public issue if exposure could harm users.

## License

By contributing, you agree that your contributions will be licensed under the [MIT License](LICENSE).