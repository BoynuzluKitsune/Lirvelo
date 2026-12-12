# v1.4.0 performance baselines

All fixtures are synthetic. The Rust runner uses temporary SQLite databases and synthetic unchanged files. The device harness uses fake library, playlist bridge, search, and playback state, so it exercises widget work without reading a music library or starting audio. Run it in a separate Android user or on a dedicated test device when the regular Lirvelo installation contains data.

## Host commands

From the repository root in PowerShell, with the Rust and Flutter caches already populated:

```powershell
$env:CARGO_NET_OFFLINE = 'true'
flutter pub get --offline
cargo test --locked --manifest-path rust/Cargo.toml
cargo clippy --locked --manifest-path rust/Cargo.toml --all-targets -- -D warnings
cargo bench --locked --manifest-path rust/Cargo.toml --features bench-support --no-run
cargo bench --locked --manifest-path rust/Cargo.toml --features bench-support --bench perf_baseline -- --quick
flutter analyze --no-pub lib test integration_test test_driver
flutter test --no-pub --reporter compact
flutter test --no-pub --dart-define=LIRVELO_HOST_PERF=true test/ui/library_and_playlist_multiselect_test.dart --plain-name "backup refresh loads 100 playlist summaries in one batch with favorites" --reporter expanded
```

Quick Rust mode uses one warmup and three timed samples. Omit `--quick` for eleven samples. The runner reports median and range. The matcher case uses 25 exact references per library and includes indexing the local catalog. Search timings include loading DTOs from SQLite. The unchanged scan includes file metadata probes and reconciliation. The Rust statement counts come from SQLite tracing on the same fixture connection. The Flutter bridge counts come from mock call counters.

Criterion could not be resolved from the offline Cargo cache. The current runner uses `Instant` and `black_box` without adding dependencies. The existing Lindera IPADIC build script also needs its dictionary tarball in its Cargo output directory. For this run the same tarball was copied from the existing debug cache into the release output directory before rerunning Cargo. A fresh offline environment needs that dictionary preseeded before any cold build.

## Recorded host results

Windows x64 build 26300, Intel Core i5-13420H, Rust and Cargo 1.100.0, Flutter 3.50.0, Dart 3.14.0. Optimized Rust quick-run medians in milliseconds:

| Operation | 1,000 | 10,000 | 15,000 |
|---|---:|---:|---:|
| Unchanged rescan | 275.117 | 2,087.652 | 3,138.723 |
| Playlist matching | 36.418 | 355.537 | 513.962 |
| Deduplicate tracks | 10.601 | 95.745 | 136.973 |
| Normalize Turkish titles | 3.781 | 49.728 | 77.673 |
| List tracks by title | 4.232 | 30.100 | 27.556 |
| Substring search | 2.239 | 9.329 | 12.661 |
| Parse LRC lines | 0.949 | 9.772 | 11.213 |

For 100 playlists with ten entries each, the Rust summary query took 1.689 ms median. SQLite traced 102 statements for the per-playlist flow and two for the batched flow, including the favorites query. The Flutter widget mock observed one summary call, one favorites call, and zero detail calls.

The leading 3A-2 candidates are unchanged-rescan filesystem and reconciliation costs, then playlist matching index construction. Library filtering, dedupe, and folder grouping currently run in the library build path. Use the Xiaomi profile results to decide whether to cache that derived data by track list, filter, and query. Host Rust timings do not establish frame costs.

## Xiaomi 14T Pro profile session

Record the Android and HyperOS versions, refresh rate, power mode, temperature, and Flutter version. Use the same settings across repetitions. Disconnect networking once the Android, Flutter, and Rust dependencies are cached. Flutter Drive builds and installs a profile app on the selected test device.

```powershell
flutter devices
flutter drive --profile --no-pub -d <device-id> --driver=test_driver/perf_driver.dart --target=integration_test/perf_profile_test.dart --dart-define=PERF_TRACKS=10000
```

Repeat with `PERF_TRACKS=1000` and `PERF_TRACKS=15000`. The driver writes raw frame timings and Dart operation medians to `build/integration_response_data.json`. Copy the result after each run. The harness refuses to run the profile scenario in debug or release mode. Ordinary Flutter tests exercise the same operation fixtures without collecting elapsed timings.

| Tracks | Scenario | Frames | Build p50/p95/max (µs) | Raster p50/p95/max (µs) | Total p50/p95/max (µs) |
|---:|---|---:|---|---|---|
| | Library scroll | | | | |
| | Playlist overview with 100 playlists | | | | |
| | Mini-player expand/collapse | | | | |
| | Injected position updates | | | | |
| | Search in synthetic library | | | | |

For Dart operation baselines, copy the `dart_operations` medians for queue reads, index change, mutation with snapshot rebuild, library filtering, dedupe with display order, and folder grouping with and without a query. The frame search case measures the widget path with a fake search provider. Use the Rust host runner for actual SQLite search latency.

## Scan timing

On an isolated device profile with synthetic audio, run the regular app in profile mode with both opt-ins:

```powershell
$env:LIRVELO_SCAN_TIMING = '1'
flutter run --profile --no-pub -d <device-id> --dart-define=LIRVELO_SCAN_TIMING=true
```

Trigger a scan and capture `scan_timing` lines from logcat. Ensure Cargo rebuilds the native library with the environment flag. The native query covers enumeration and any fallback collection. Dart reports the platform-channel round trip and a residual estimate that includes dispatch, encoding, and decoding. Rust reports parse and SQLite write/reconciliation separately. Flutter refresh measures database reload through state publication.

| Fixture tracks | Native enumeration (µs) | Channel and dispatch estimate (µs) | Rust parse (ms) | SQLite write/reconcile (ms) | Flutter refresh (µs) |
|---:|---:|---:|---:|---:|---:|
| | | | | | |
