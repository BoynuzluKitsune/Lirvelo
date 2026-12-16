# Third-Party Licenses and Notices

## Bundled fonts

Lirvelo ships 11 font families across 14 files in [assets/fonts](assets/fonts). All are licensed under the [SIL Open Font License 1.1](https://openfontlicense.org/open-font-license-official-text/). Copyright and reserved-name notices below follow the bundled font metadata. Each project link points to the corresponding upstream license.

| Font family | Bundled files | Copyright and reserved names | Upstream license |
| --- | --- | --- | --- |
| DM Sans | `DMSans-Regular.ttf` | © 2014 The DM Sans Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/dmsans/OFL.txt) |
| Fraunces | `Fraunces-Regular.ttf` | © 2020 The Fraunces Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/fraunces/OFL.txt) |
| IBM Plex Sans | `IBMPlexSans-Regular.ttf` | © 2019 IBM Corp. All rights reserved. | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/ibmplexsans/OFL.txt) |
| Inter | `Inter-Regular.ttf`, `Inter-Medium.ttf`, `Inter-SemiBold.ttf` | © 2016 The Inter Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/inter/OFL.txt) |
| Lora | `Lora-Regular.ttf` | © 2011 The Lora Project Authors. Reserved Font Name “Lora”. | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/lora/OFL.txt) |
| Manrope | `Manrope-Regular.ttf` | © 2019 The Manrope Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/manrope/OFL.txt) |
| Newsreader | `Newsreader-Regular.ttf` | © 2020 The Newsreader Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/newsreader/OFL.txt) |
| Outfit | `Outfit-Regular.ttf` | © 2021 The Outfit Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/outfit/OFL.txt) |
| Playfair Display | `PlayfairDisplay-Regular.ttf` | © 2017 The Playfair Display Project Authors. Reserved Font Name “Playfair Display”. | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/playfairdisplay/OFL.txt) |
| Plus Jakarta Sans | `PlusJakartaSans-SemiBold.ttf`, `PlusJakartaSans-Bold.ttf` | © 2020 The Plus Jakarta Sans Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/plusjakartasans/OFL.txt) |
| Space Grotesk | `SpaceGrotesk-Regular.ttf` | © 2020 The Space Grotesk Project Authors | [OFL-1.1](https://github.com/google/fonts/blob/main/ofl/spacegrotesk/OFL.txt) |

## Flutter and Dart

Direct dependencies are listed in [pubspec.yaml](pubspec.yaml). The local `rust_lib_lirvelo` package builds Lirvelo's own Rust library.

| Package | License |
| --- | --- |
| `flutter` and `flutter_test` (Flutter SDK) | BSD-3-Clause |
| `audio_service` | MIT |
| `audio_session` | MIT |
| `file_selector` | BSD-3-Clause |
| `flutter_lints` (development) | BSD-3-Clause |
| `flutter_riverpod` | MIT |
| `flutter_rust_bridge` | MIT |
| `google_fonts` | BSD-3-Clause |
| `just_audio` | MIT |
| `just_audio_media_kit` (vendored in `third_party/just_audio_media_kit`) | MIT |
| `material_color_utilities` | Apache-2.0 |
| `material_ui` | BSD-3-Clause |
| `media_kit` | MIT |
| `path` | BSD-3-Clause |
| `path_provider` | BSD-3-Clause |
| `shared_preferences` | BSD-3-Clause |

The vendored [Cargokit build tool includes its own license](rust_builder/cargokit/LICENSE).

## Rust

These are the direct crates from [rust/Cargo.toml](rust/Cargo.toml), including the Android-specific logger. See [rust/Cargo.lock](rust/Cargo.lock) for resolved versions and transitive dependencies.

| Crate | License |
| --- | --- |
| `android_logger` | MIT OR Apache-2.0 |
| `csv` | Unlicense OR MIT |
| `flutter_rust_bridge` | MIT |
| `image` | MIT OR Apache-2.0 |
| `lindera` | MIT |
| `lindera-ipadic` | MIT for the crate. The bundled dictionary carries the [IPADIC and ICOT notices](https://docs.rs/crate/lindera-ipadic/0.30.0/source/NOTICE.txt). |
| `lofty` | MIT OR Apache-2.0 |
| `log` | MIT OR Apache-2.0 |
| `pinyin` | MIT |
| `quick-xml` | MIT |
| `rapidfuzz` | MIT |
| `reqwest` | MIT OR Apache-2.0 |
| `rusqlite` | MIT. Bundled SQLite is in the public domain. |
| `serde` | MIT OR Apache-2.0 |
| `serde_json` | MIT OR Apache-2.0 |
| `sha2` | MIT OR Apache-2.0 |
| `unicode-normalization` | (MIT OR Apache-2.0) AND Unicode-3.0 |
| `wana_kana` | MIT |

## Windows Runtime

- `libmpv-2.dll`: Built from [`shinchiro/mpv-winbuild-cmake`](https://github.com/shinchiro/mpv-winbuild-cmake) (GPL-2.0+ / LGPL-2.1+, compatible with Lirvelo's GPL-3.0 license).
- Microsoft Visual C++ Redistributable runtime DLLs (`vcruntime140*.dll`, `msvcp140*.dll`, `concrt140.dll`, `vccorlib140.dll`): Bundled app-local from the Visual Studio MSVC x64 redistributable for clean Windows systems.
