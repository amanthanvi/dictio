# Dictio

An English dictionary and thesaurus for iPhone, iPad and Android. All of it is on the phone: 786,000 words and phrases that you can search as you type, in airplane mode, from the first launch. It is free, with no ads, no account and no tracking.

<p>
  <img src="docs/screenshots/search.png" width="280" alt="Typing “seren” shows the pronunciation and meaning of serene, with a highlighter beside it. The saved word serendipity is marked in yellow below.">
  <img src="docs/screenshots/entry.png" width="280" alt="The entry for serenity in dark mode. Tapping serene shows its definition beneath the sentence, with a chevron to collapse it.">
</p>

| | |
| --- | --- |
| `core/` | The engine, in Rust. Reads the dictionary file and answers searches. Both apps use it. |
| `builder/` | Turns Wiktionary, WordNet and word frequencies into the dictionary file. |
| `ios/` | The iPhone and iPad app, in SwiftUI. |
| `android/` | The Android app, in Jetpack Compose. |
| `data/` | Which edition the apps ship, where it comes from, and its licences. |

[SPEC.md](SPEC.md) describes the behaviour, [PRODUCT.md](PRODUCT.md) the intent and [DESIGN.md](DESIGN.md) the look.

## Looking up words

Try *went* to see how it relates to *go*, or search for a phrase such as *break the ice*. Tap a word inside a definition to look it up in place. A long press on a search result lets you copy or save it.

Open **Saved** and use its menu to import a UTF-8 word list or a Dictio CSV, or export your collection. See [privacy and backups](docs/privacy.md) and [how we check each edition](data/quality/README.md).

## Building

You need Rust. The script downloads the [published dictionary](https://github.com/amanthanvi/dictio/releases/tag/data-2026-10-30.1) and verifies its SHA-256. To rebuild the dictionary from its sources, see [the build instructions](data/README.md).

```sh
scripts/fetch-pack.sh   # the dictionary, 96.4 MB
cargo test
```

**iOS.** Needs Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
cd ios && xcodegen && open Dictio.xcodeproj
```

**Android.** Needs the Android SDK, NDK 30.0.14904198 and [cargo-ndk](https://github.com/bbqsrc/cargo-ndk).

```sh
rustup target add aarch64-linux-android
cd android && ./gradlew installDebug
```

Xcode and Gradle both build the engine themselves.

## Licence

The code is under the [MIT licence](LICENSE). The dictionary file is not: it is adapted from Wiktionary, so it is under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/), like the dictionary text in the screenshots. The headword typeface is under the [SIL Open Font License](licenses/AtkinsonHyperlegibleNext-OFL.txt). [NOTICES.txt](licenses/NOTICES.txt) has the full credits.
