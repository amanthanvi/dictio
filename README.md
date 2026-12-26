# Dictio

An English dictionary and thesaurus for iPhone, iPad and Android. All of it is on the phone: 786,000 words and phrases that you can search as you type, in airplane mode, from the first launch. It is free, with no ads, no account and no tracking.

<p>
  <img src="docs/screenshots/search.png" width="280" alt="Typing “seren” lists serene with its meaning, then serenity, serenade and serendipity, which is highlighted in yellow because it is saved.">
  <img src="docs/screenshots/entry.png" width="280" alt="The entry for serendipity in dark mode, with its meanings, related words and origin.">
</p>

| | |
| --- | --- |
| `core/` | The engine, in Rust. Reads the dictionary file and answers searches. Both apps use it. |
| `builder/` | Turns Wiktionary, WordNet and word frequencies into the dictionary file. |
| `ios/` | The iPhone and iPad app, in SwiftUI. |
| `android/` | The Android app, in Jetpack Compose. |
| `data/` | Which edition the apps ship, where it comes from, and its licences. |

[SPEC.md](SPEC.md) describes the behaviour, [PRODUCT.md](PRODUCT.md) the intent and [DESIGN.md](DESIGN.md) the look.

## Building

You need Rust. The regular tests use a small dictionary they build themselves. You can run them and Clippy without downloading the full dictionary.

```sh
cargo test --workspace --locked
cargo clippy --workspace --all-targets --locked -- -D warnings
```

For repeated runs on isolated copies, see [Checking Rust snapshots](docs/rust-checks.md).

Fetch the dictionary before building either app.

```sh
scripts/fetch-pack.sh   # the dictionary, 92 MB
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
