# Releasing

## Before the first release

These need the owner of the accounts.

- **Keep the dictionary public.** It is licensed under CC BY-SA 4.0 and has to be downloadable by anyone who has the app. The `data-<edition>` release in this repository does that, so it has to stay up for as long as an app that ships that edition does.
- **Privacy and support.** Keep the [privacy policy](https://github.com/amanthanvi/dictio/blob/main/docs/privacy.md) and [support page](https://github.com/amanthanvi/dictio/issues) available without signing in. Keep the URLs in About Dictio and the store listing in sync.
- **Check the name Dictio** in Google Play before publishing. The iOS listing already uses Dictio.
- **App Store Connect.** Use the [existing Dictio record](https://appstoreconnect.apple.com/apps/6748324957/distribution) for `com.amanthanvi.Dictio`. Both the app and `com.amanthanvi.Dictio.ActionExtension` must use the registered App Group `group.com.amanthanvi.dictio` (lowercase `d`). Check the latest build number in TestFlight before uploading.
- **Google Play.** Create the app as `com.amanthanvi.dictio`. A personal account needs a closed test with 12 testers for 14 days before production.
- **Measure speed** against the targets in `SPEC.md` on an iPhone 13 and a Galaxy A16 5G.

## Each release

Before packaging, run `scripts/fetch-pack.sh` to verify the published dictionary against `PACK_SHA256`. Reproduce [the indexed app copy](../data/README.md#the-app-copy) and use `cmp` to compare it with `en.dictio` from the built iOS app and `assets/en.dictio` from the Android APK. Confirm the Android asset is uncompressed. The checksum in `edition.env` covers the downloaded file only. An edition marked `PACK_PUBLISHED=no` is for local testing. Run the [edition comparison](../data/README.md) and review changes to usage warnings with the article open. Save a copy of the results with the release notes.

1. Raise the version in `ios/project.yml` and `android/app/build.gradle.kts`.
2. Run `cargo test --workspace --locked` and `cargo test --locked -p dictio-core --example mobile_pack`. Run `DICTIO_EXPECT_INDEX=1 DICTIO_PACK="$PWD/build/mobile/en.dictio" cargo test --release --locked -p dictio-core --test engine -- --ignored` from the repository root. Test the app in Xcode on both phone and tablet, then run `./gradlew connectedDebugAndroidTest` on Android.
3. iOS: archive the Dictio scheme in Xcode and upload it.
4. Android: try the minified build on a device or emulator with `./gradlew installLocal`. Then run `./gradlew bundleRelease`, sign the bundle with the upload key and upload it. Never give anyone a `local` build, as it carries a throwaway key.

Review store disclosures when the app or dictionary changes. Dictio collects no data, tracks nobody and shows no ads. Dictionary entries occasionally reference profanity, mature or sexual topics, alcohol, tobacco, drugs and weapons.

## Acceptance on phones

- On an iPhone 13 and Galaxy A16 5G, install a fresh build with airplane mode enabled before first launch. Search for a word, an inflection and an idiom. Confirm that Saved, history controls and an installed English voice work. Repeat without a suitable voice and check the fallback. Keep network capture and app-permission evidence with the build.
- Measure launch, typing and opening a definition against the [p95 targets](../SPEC.md). Repeat with 10,000 saved words. Submit a broad pattern, type a regular prefix immediately and confirm that only the latest request can open. Record extension footprint and check idle CPU after dismissing it.
- At the largest text size, use VoiceOver and TalkBack to save from search, open a word in a definition, collapse the preview, go back, remove a word and undo. Repeat with reduced motion and increased contrast. Check the hardware keyboard and run the iOS shortcut from Shortcuts.
- Share a misspelling from a reading app. Open a suggestion, tap a second word, save it and return to the same passage. Confirm the highlight in the main app and that the original typo is absent from Recent. Repeat with history paused.
- Upgrade over the previous build with Saved populated. Export and reimport through the system file picker, including an unavailable word. Verify order, counts and recovery after an interrupted write. Check that only Saved participates in device backup.

## Draft store listing

**Dictio — English Dictionary**

*Definitions as you type*

Start typing to see a word’s meaning. Tap a word inside a definition to look it up without losing your place. Find synonyms, check a phrase or highlight a word to keep it.

The English dictionary and thesaurus work offline from the first launch. Your saved words stay on your device, and you can export them at any time. Free, with no ads, accounts or tracking.

Capture the current build separately on each platform. Lead with the definition visible while typing *seren*. Follow with *went* and its connection to *go*, a definition opened inside another entry, and a saved highlight. Show an actual selected-text lookup in a neutral test document. Use only fixture data and keep the dictionary attribution accessible. Recheck every screenshot after editorial updates.
