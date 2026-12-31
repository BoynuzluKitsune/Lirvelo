# Contributing

Contributions, bug reports, and pull requests are welcome. For Windows x64 builds and Setup tests, see the [desktop guide](docs/windows.md).

## Local Setup

Follow the [build prerequisites](README.md#build-from-source) for the Flutter, Rust, Java, and Android toolchains.

```bash
git clone https://github.com/BoynuzluKitsune/Lirvelo.git
cd Lirvelo
flutter pub get
```

If you change Rust FFI signatures under `rust/src/api/`, regenerate bindings:

```bash
cargo install flutter_rust_bridge_codegen --version 2.11.1 --locked
flutter_rust_bridge_codegen generate
```

## Conventions

- Import `package:material_ui/material_ui.dart` in Flutter UI code (do not import `package:flutter/material.dart`).
- Put all user-facing strings in `lib/l10n/app_strings.dart` for both Turkish (`tr`) and English (`en`).
- Never expose `rusqlite::Row` or pooled SQLite connections in FRB-scanned `pub fn` signatures.
- Keep outbound network calls HTTPS-only (`rustls-tls`) and never commit signing keys or `android/key.properties`.

## Checks Before Opening a PR

```bash
cargo clippy --locked --manifest-path rust/Cargo.toml --all-targets -- -D warnings
cargo test --locked --manifest-path rust/Cargo.toml
flutter analyze --no-pub lib test integration_test test_driver
flutter test --no-pub --reporter compact
```

Keep PRs small and focused, add tests for bug fixes or new behavior, and include screenshots for UI changes.
