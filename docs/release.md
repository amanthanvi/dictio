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

1. Raise the version in `ios/project.yml` and `android/app/build.gradle.kts`.
2. Run `cargo test`, then the tests in Xcode, then `./gradlew connectedDebugAndroidTest`.
3. iOS: archive the Dictio scheme in Xcode and upload it.
4. Android: try the minified build on a device or emulator with `./gradlew installLocal`. Then run `./gradlew bundleRelease`, sign the bundle with the upload key and upload it. Never give anyone a `local` build, as it carries a throwaway key.

Review store disclosures when the app or dictionary changes. Dictio collects no data, tracks nobody and shows no ads. Dictionary entries occasionally reference profanity, mature or sexual topics, alcohol, tobacco, drugs and weapons.
