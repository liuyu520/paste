# Repository Guidelines

## Project Structure & Module Organization

Paste2 is a native SwiftUI/AppKit clipboard manager for macOS 14+.

- `Sources/Paste2Core/`: clipboard capture, payload models, classification, and GRDB persistence.
- `Sources/Paste2/`: application lifecycle, shared state, preferences, and SwiftUI `Views/`.
- `Tests/Paste2CoreTests/`: clipboard and database behavior tests.
- `Resources/`: application metadata, icon, and installation instructions.
- `scripts/`: build, packaging, icon generation, and application smoke tests.
- `skills/paste2-native-development/`: reusable development and verification workflows.
- `.build/`, `dist/`, and `artifacts/`: generated outputs; keep them untracked.

## Build, Test, and Development Commands

Use full Xcode and Swift 6.2. Run commands from the repository root.

- `make build` / `make debug`: build and sign Release/Debug `dist/Paste2.app`.
- `make run`: build Release and launch; `open dist/Paste2.app` launches an existing build.
- `swift test -j 8`: run core behavior tests.
- `make test`: run tests, package Debug, and execute a relocated application smoke test with screenshots.
- `make package`: build a universal DMG and SHA-256 checksum using temporary output; does not run application tests.

Build scripts refuse to replace a running target application. Use a separate output directory when needed: `bash scripts/build-app.sh release /tmp/paste2-build`.

## Coding Style & Naming Conventions

Use four-space indentation, UpperCamelCase types, and lowerCamelCase properties/functions. Match existing Swift formatting; no repository-wide formatter or linter is configured.

Reuse `ClipboardReader`, `ClipboardMonitor`, `AppModel`, and `HistoryStore` instead of duplicating timers, state, or storage logic. Keep UI coordination on `@MainActor` and database operations in the store actor. Add migrations rather than rewriting existing migrations. Preserve third-party attribution in `THIRD_PARTY_NOTICES.md`.

## Testing Guidelines

Use Swift Testing (`@Suite`, `@Test`, `#expect`) and descriptive behavior names such as `historyPinsStayAheadOfNewAndRepeatedCopies`. Cover changed behavior, especially format restoration, migrations, ordering, deduplication, and retention.

Use named pasteboards, temporary databases, and isolated preferences. Never overwrite the system clipboard or send test input to working applications. Inspect rendered screenshots for UI changes; distinguish smoke-test results from authorized cross-application paste verification.

## Commit & Pull Request Guidelines

History includes `feat: ...`, emoji-prefixed feature subjects, and imperative `Update ...` subjects. Prefer concise, descriptive imperative messages; emoji are optional.

PRs should explain the problem, resulting behavior, validation commands/results, and migration implications. Link relevant issues and include screenshots for visual changes. Report unverified behavior explicitly.

## Data & Agent Guidance

Never commit clipboard databases, personal preferences, or secrets. Consult [the project skill](skills/paste2-native-development/SKILL.md) for implementation and packaging details; treat current source as authoritative.
