# v1.4.0 3A-2 performance results

The measurements use the synthetic temporary SQLite and audio-file fixtures from [3A-1](perf-baseline-3a-1.md). The host was Windows x64 on an Intel Core i5-13420H with Rust and Cargo 1.100.0, Flutter 3.50.0 and Dart 3.14.0. The workspace base revision was `cfaf944`.

## Rust before and after

Quick-run medians in milliseconds. Each median uses three measured iterations and one warmup. The comparison uses the recorded 3A-1 baselines and a fresh 3A-2 run. Filesystem cache and machine load varied between sessions.

| Operation | 1,000 before → after | 10,000 before → after | 15,000 before → after |
|---|---:|---:|---:|
| Unchanged rescan | 275.117 → 127.235 | 2,087.652 → 2,118.825 | 3,138.723 → 3,966.378 |
| Playlist matching | 36.418 → 9.228 | 355.537 → 113.388 | 513.962 → 259.506 |
| Deduplicate tracks | 10.601 → 8.392 | 95.745 → 47.030 | 136.973 → 111.831 |
| Normalize Turkish titles | 3.781 → 5.273 | 49.728 → 33.013 | 77.673 → 62.882 |
| List tracks by title | 4.232 → 4.048 | 30.100 → 24.022 | 27.556 → 39.240 |
| Substring search | 2.239 → 1.826 | 9.329 → 7.471 | 12.661 → 12.130 |
| Parse LRC lines | 0.949 → 0.438 | 9.772 → 9.551 | 11.213 → 13.753 |

The 100-playlist summary median was 2.040 ms (3A-1 measured 1.689 ms), with the same 102 versus 2 statement counts for per-playlist versus batched loading. The 15k unchanged rescan sample range was 3,803.827–4,663.964 ms. Treat the table as a cross-session comparison. It shows clear matcher and dedupe wins on these fixtures and a mixed result for end-to-end rescan.

The rescan streams current SQLite paths and allocates owned paths only for reconciliation candidates. The matching, completion, mount, metadata-error, and empty-snapshot conditions are the existing ones. The matcher reuses UTF-8 slices for trigram lookups, deduplicates posting lists as they are built, and avoids assembling intermediate token lists. Track dedupe reuses normalized artists while preserving the existing representative, duration, and ordering rules.

A second uninstrumented run used the same optimized executable after builds and tests had finished. Its medians, in milliseconds, were:

| Operation | 1,000 | 10,000 | 15,000 |
|---|---:|---:|---:|
| Unchanged rescan | 79.690 | 1,634.112 | 2,698.424 |
| Playlist matching | 18.010 | 104.176 | 222.240 |
| Deduplicate tracks | 7.882 | 75.759 | 81.800 |

The 15k rescan was 14% faster than 3A-1 in this repeat and 26% slower in the first run. That spread limits the confidence of any end-to-end rescan speedup claim. Matching and dedupe improved at every size in both uninstrumented runs.

## Rust phase measurements

The separate timing run reported these three-sample medians in milliseconds, with the warmup excluded.

| Phase | 1,000 | 10,000 | 15,000 |
|---|---:|---:|---:|
| Filesystem metadata checks and incremental filtering | 151.825 | 1,175.250 | 1,821.878 |
| SQLite reconciliation of current paths | 0.407 | 2.906 | 14.372 |
| Playlist matcher index construction | 14.725 | 170.585 | 162.314 |
| Match the 25 playlist entries against the index | 0.211 | 0.315 | 0.170 |

The instrumented 15k rescan took 1,860.749 ms overall. That and the slower uninstrumented run show substantial host variation. The filesystem checks and incremental filter dominated the timed rescan. SQLite reconciliation accounted for under 1% at all three sizes. The matching phase excludes index teardown, which is included in the overall matcher benchmark.

## Flutter rebuilds

The full Flutter suite ran the original synthetic operation fixture and verified the new library cache at every fixture size. The table counts filter predicate calls. The 3A-1 column follows from the unconditional per-track filter in the previous build path. The 3A-2 columns were asserted in widget tests.

| Source tracks | Unrelated rebuild before | Unrelated rebuild after | Hidden filter update after | First visible build with changed filter |
|---:|---:|---:|---:|---:|
| 1,000 | 1,000 | 0 | 0 | 1,000 |
| 10,000 | 10,000 | 0 | 0 | 10,000 |
| 15,000 | 15,000 | 0 | 0 | 15,000 |

The library caches filtered and deduplicated lists, folder groups, and album and artist groups and their ordering. It reuses that data on unrelated visible rebuilds and defers refresh while the library is hidden. The original operation harness reports elapsed times only in profile mode. No Android device was connected, so Dart profile timings and Xiaomi frame results remain unverified.

## Commands and verification

From the repository root in PowerShell with dependencies cached:

```powershell
$env:CARGO_NET_OFFLINE = 'true'
cargo test --locked --manifest-path rust/Cargo.toml
cargo clippy --locked --manifest-path rust/Cargo.toml --all-targets -- -D warnings
cargo clippy --locked --manifest-path rust/Cargo.toml --features bench-support --all-targets -- -D warnings
cargo bench --locked --manifest-path rust/Cargo.toml --features bench-support --bench perf_baseline -- --quick
$env:LIRVELO_SCAN_TIMING = '1'
$env:LIRVELO_MATCH_TIMING = '1'
cargo bench --locked --manifest-path rust/Cargo.toml --features bench-support --bench perf_baseline -- --quick
Remove-Item Env:LIRVELO_SCAN_TIMING, Env:LIRVELO_MATCH_TIMING
# For a quiet repeat, run the uninstrumented executable printed by Cargo:
# & <path-to-uninstrumented-perf_baseline.exe> --quick
flutter analyze --no-pub lib test
flutter test --no-pub --reporter compact
adb devices -l
```

Rust reported 110 passed, zero failed, and one ignored opt-in bulk-lyrics benchmark. Both Clippy runs passed. Flutter analysis reported zero issues and all 237 Flutter tests passed. ADB listed no attached devices.

For the Xiaomi 14T Pro check, repeat the [3A-1 profile procedure](perf-baseline-3a-1.md#xiaomi-14t-pro-profile-session) for both revisions at each fixture size. Compare library scrolling, search and transitions back into the library after changing a filter while it is hidden. Record the operation medians and build/raster frame distributions in the same device configuration.
