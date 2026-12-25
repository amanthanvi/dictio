# Releasing

## Before the first release

These need the owner of the accounts.

- **Keep the dictionary public.** It is licensed under CC BY-SA 4.0 and has to be downloadable by anyone who has the app. The `data-<edition>` release in this repository does that, so it has to stay up for as long as an app that ships that edition does.
- **Privacy policy.** Both stores ask for a public address. `docs/privacy.md` in this repository is enough. Replace the contact line if issues are not the right place.
- **Check the name Dictio** in both stores. Other apps use it, mostly for dictation. If the App Store refuses the plain name, add a word to it, as in *Dictio Dictionary*. The name under the icon can stay *Dictio*.
- **App Store Connect.** Check that the record for `com.amanthanvi.Dictio` still exists, and that the App Group `group.com.amanthanvi.Dictio` is enabled for the app and for `com.amanthanvi.Dictio.ActionExtension`. The last uploaded build was 34, so this one is 35.
- **Google Play.** Create the app as `com.amanthanvi.dictio`. A personal account needs a closed test with 12 testers for 14 days before production.
- **Measure speed** against the targets in `SPEC.md` on an iPhone 13 and a Galaxy A16 5G.

## Each release

1. Raise the version in `ios/project.yml` and `android/app/build.gradle.kts`.
2. Run `cargo test`, then the tests in Xcode, then `./gradlew connectedDebugAndroidTest`.
3. iOS: archive the Dictio scheme in Xcode and upload it.
4. Android: try the minified build on a device or emulator with `./gradlew installLocal`. Then run `./gradlew bundleRelease`, sign the bundle with the upload key and upload it. Never give anyone a `local` build, as it carries a throwaway key.

Store answers: no data collected, no tracking, no ads. For the age rating, say that the dictionary contains infrequent references to profanity, sex and drugs, as any full dictionary does.
