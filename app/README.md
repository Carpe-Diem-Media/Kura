# Kura fixture library and reader lab

Use Flutter 3.50.3 with Dart 3.14.3 from this directory. Debug and profile builds of both entries use the lab identifiers and can replace each other. Use synthetic data on a separate test device.

## Fixture library

```bash
flutter pub get --enforce-lockfile
dart format --output=none --set-exit-if-changed lib test
flutter analyze --no-pub
flutter test --no-pub
flutter build apk --debug
flutter run
```

Open Profile to sign in with an emailed six-digit code, change your email, refresh the library, choose English or Afrikaans, or sign out. Home resumes reading and listening from local activity. Library searches all owned titles and authors. Open Kura storage from Library or Profile to manage offline copies, including locked ones. Public covers require an approved HTTPS origin in `--dart-define=KURA_COVER_ORIGIN=...`. Set the same public HTTPS origin (without a trailing slash) as the WordPress constant `KURA_COVER_ORIGIN`. Use public, versioned image URLs up to 2 MiB. The app caches up to 50 covers in temporary storage and shows a local icon if unavailable. Staff can select a Media Library image or override the URL. Adopting a product image requires mapping permission and a matching product and variation ID. Run `php wordpress/tests/covers.php` from the repository root to check these choices. The reserved HTTPS origins fail closed. For an authorized fixture, pass `--dart-define=KURA_API=...` (HTTPS origin) and `--dart-define=KURA_OFFLINE_PUBLIC_KEY=...` (base64 Ed25519 public key). Keep the signing seed on the [development server](../README.md#owned-library-and-private-downloads). The public vectors in `test/offline.json` use the RFC 8032 test 1 public key. Never use that test pair for runtime signing.

Use a synthetic address with the [isolated Kura mailbox](../README.md#native-reader-sign-in). A code expires after five minutes. Requesting another replaces the previous code. Select **Sign out other sessions** to recover access on a new device. Changing the login email requires a code at both addresses. If you have lost mailbox access, contact support. Matching a store email cannot recover an account.

Sign in to Kura with your email and six-digit code. Choose **Connect Voelgoed purchases** on Home or in Profile. Check both addresses in the system browser and confirm only if both accounts belong to you. Return to Kura within 90 seconds, enter the new code sent to your Kura mailbox and confirm. The addresses can differ. You can cancel in Kura. If the app restarts or the attempt expires, start again. An existing connection needs no further action.

The app saves credentials and a random installation ID in OS secure storage. The private SQLite library is separate from lab positions. The first frame after local verification precedes refresh. Sign out to switch accounts. Sign-in expires after 14 days, while a signed library lasts 30 days. A disconnected logout cannot revoke a remote session immediately. Check the device clock and reconnect if access locks.

Sign-out locks the library immediately. If the app reports incomplete sign-out, check device storage and retry before closing it. If neither secure storage nor SQLite can record the change, the app cannot guarantee it will survive a restart. Earlier fixture builds lack the local enrollment identifier and require a new sign-in and verified library refresh.

## Offline navigation

Expand a heading to see its children. Use its arrow to open the heading itself. PDF pages follow the outline. The book, chapter and verse picker appears only for a matching index. Audio without chapters keeps its seek bar.

The reader accepts an optional `navigation` object in signed file metadata. The current backend omits it. The standalone lab reads the same structure from generated `.json` sidecars. Match `file_id`, integer `version` and `sha256`. For EPUB, `references` maps book → chapter → verse labels to exact native contents links with fragments. For MP3, `chapters` maps labels to unique elapsed milliseconds within the track. The synthetic bundle indexes selected chapters and the short track has two cues. Neither fixture proves NNT compatibility.

For the [verified NNT edition](../docs/kura-04g/README.md), open the book icon and enter a reference such as `Joh 3:16` or `1 Kor 13`. Expand a book and chapter to choose a verse, or use the arrow to open the book or chapter. Dismiss the sheet to keep your place. Lookup works offline. An absent verse leaves the sheet open.

To verify the compiled metadata from an authorized local checkout of the legacy reference commit, run these commands in `app/` with `LEGACY` set to that checkout. The generator reads private files in place and emits only navigation metadata.

```sh
python3 tool/nnt_index.py "$LEGACY/tools/bible_toc/output/nnt.epub" "$LEGACY/assets/bible" | cmp - lib/nnt_index.dart
flutter test --no-pub test/navigation_test.dart test/reference_test.dart
```

## Protected downloads

Sign in and refresh online. Choose Download for an available format. Pause retains a partial copy and Retry requests a new 15-minute link. Remove download cancels the attempt and deletes its local bytes. Read and Listen work offline while the signed catalogue remains valid. The language preference stays on the device after sign-out.

The app runs one transfer at a time. SQLite records the state and byte count under a key derived from the account, enrollment, format and exact signed file metadata. The signed snapshot holds the metadata. The app sends the reader bearer only to the API. The separate object request accepts HTTPS without redirects and keeps its URL in memory.

| State | What happens next |
| --- | --- |
| Queued | Check the online session and ownership, then compare the API grant with the signed file before downloading. |
| Downloading | Stream to a private partial file. Resume only on a matching 206 range. A full 200 replaces the partial. A 416 discards it and requests a fresh grant. |
| Paused or failed | Retry after reconnecting or freeing space. Restart recovers interrupted attempts as paused and uses the actual partial length. |
| Verifying | Check length and SHA-256, apply protection, recheck access, rename and commit Ready. Discard an uncommitted final file on restart. |
| Ready | Recheck authorization and hash before opening. Save Readium locators or elapsed milliseconds under the same edition key. |
| Locked | Stop access on expiry or clock rollback. Renew online to reuse matching verified bytes. |
| Removed | Stop readers and transfers. Delete bytes on withdrawal, logout or removal. A later download starts a new attempt. |

Run `flutter test --no-pub test/downloads_test.dart` for signed synthetic catalogues, controlled HTTP responses, private temporary files and SQLite recovery. The backend suite exercises ownership and independent grants in DevCore TEST. Neither suite contacts R2.

Android excludes app data from cloud backup and device transfer. iOS excludes KuraLibrary from backup and sets protection until first unlock on the directory and each verified file. Physical-device backup, transfer, locked playback and iOS protection still require validation. The app checks active readers every second while Dart runs. A suspended process cannot guarantee immediate revocation.

## Standalone reader lab

This standalone Flutter experiment opens local EPUB, PDF and MP3 fixtures. It has no accounts, API, signing secrets or paid content. Profiles 1 and 2 simulate separate local libraries. Use debug builds only. Do not distribute the lab or load customer data.

## Run on Android

From `app/`, use Flutter 3.50.3 with Dart 3.14.3, Android SDK 37 and a configured Android toolchain. The minimum Android API is 24. The generator uses Python 3.11+, ReportLab, Pillow and ffmpeg. Use an explicit device serial from `adb devices`.

```bash
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build apk --debug -t lib/lab.dart
adb -s "$SERIAL" install -r build/app/outputs/flutter-apk/app-debug.apk
fixtures=$(mktemp -d)
uv run --no-project --with reportlab --with pillow python tool/fixtures.py "$fixtures"
bash tool/load_android.sh "$SERIAL" "$fixtures" 1
adb -s "$SERIAL" shell am start -n za.co.kura.reader_lab/.MainActivity
```

The generator creates six original samples outside Git. The illustrated EPUB has three chapters. The Bible-style EPUB has 66 books, 1,320 chapters and 39,600 numbered paragraphs with a nested table of contents. The PDFs contain 120 text and vector pages or 48 distinct 1500 × 2000 illustrations. Both 96 kbps MP3s play a quiet cue every five seconds.

The loader streams each fixture and its SHA-256 sidecar to the debug app's private cache through `run-as`. It does not stage files in public storage. Leave profile 2 empty to check isolation, then load the same set there to check independent positions. For a corruption check, truncate a copy outside the repository, retain the original sidecar and reload it. Restore the intact set after the check.

## Run on iOS

Use Xcode on macOS with Swift Package Manager and an iOS 15+ target. Select a development team locally and run `flutter run -t lib/lab.dart`. Install the generated fixtures and sidecars in the debug container at `Library/Caches/lab/1/` with the app stopped. For a simulator use `xcrun simctl get_app_container booted za.co.kura.readerLab data` to locate the container. Enable airplane mode before reopening. Physical device evidence is required separately.

## What to verify

- Open each sample offline. Change EPUB chapter, type size and colours. Navigate PDF pages. Check VoiceOver or TalkBack, large text and clear error recovery.
- Seek and change speed. Test lock-screen controls, interruptions and Bluetooth. Close the player before switching profiles. Force termination and check the restored position after relaunch.
- Confirm the database key changes with the profile, file name or digest. Hashing uses a stream. Sidecars detect accidental damage and provide no authenticity guarantee.
- The lab uses disposable app caches for fixtures and SQLite positions. The OS may evict them. Verify backup and transfer exclusions, access from another app, iOS protection after first unlock, low storage and cleanup on real devices. Additional encryption remains unevaluated.
- Record device, OS, fixture size, cold and warm times and peak memory. The debug logs distinguish preparation from the Readium ready signal. Confirm visible content separately. Sample memory with `adb -s "$SERIAL" shell dumpsys meminfo za.co.kura.reader_lab` or Instruments.

## Engine and compatibility questions

The first candidate is `flutter_readium` 0.10.2 for both visual formats. MP3 uses `just_audio` 0.10.6 with `just_audio_background` 0.0.1-beta.17. See [the lockfile](pubspec.lock) for transitive versions. Engine selection and minimum production OS versions await device results.

The previous reader has a separate Bible book, chapter and verse selector, reference aliases, indexed fragment destinations and per-book locator storage. Its catalogue bookmark action uses a wishlist. Confirm whether users also have in-book bookmarks, highlights or notes before planning migration. Validate those destinations against an authorized Bible edition and verify continuity across edition changes. No legacy publications or private indexes belong in this repository.

## Android lab observations, 13 December 2026

The debug APK opened all six samples on an Android 16 API 36 x86-64 emulator with 2 GB RAM in airplane mode and a Samsung SM-N770F running Android 13 API 33 on ARM64. The phone kept its existing network settings. The emulator restored all six positions after force-stop and relaunch while still offline.

| Sample | Emulator first open | Emulator after restart | Emulator restored position | Samsung first open |
| --- | ---: | ---: | --- | ---: |
| Illustrated EPUB | 1,248 ms | 1,388 ms | Chapter 3 | 3,140 ms |
| Nested EPUB | 1,374 ms | 1,636 ms | Book 2, chapter 6 | 3,617 ms |
| Text PDF | 261 ms | 281 ms | Page 3 | 796 ms |
| Illustrated PDF (35 MB) | 1,044 ms | 1,072 ms | Page 3 | 2,290 ms |
| 45-second MP3 | 216 ms | 359 ms | 00:22 | 898 ms |
| One-hour MP3 (43 MB) | 1,198 ms | 757 ms | 37:25 | 2,120 ms |

Each timing covers one tap through streamed hash verification to Readium ready or audio prepared. It excludes app startup. The Samsung took 4,945 ms to reopen the nested EPUB. The largest process PSS samples came from the illustrated PDF at 554 MiB on the emulator and 697 MiB on the Samsung. These snapshots cannot establish peak usage. Profile the PDF and nested EPUB in a release-like build before setting performance budgets.

Both devices supported chapter selection, PDF navigation, seeking and background playback at 1.5×. After a media-key pause, the emulator saved the same 2,245,729 ms that Android reported and retained it across force-stop. To repeat, seek into the long track, start playback, press Home, wait for progress and send `adb -s "$SERIAL" shell input keyevent KEYCODE_MEDIA_PAUSE`. Force-stop the lab, relaunch and reopen the track. The Samsung also restored 37:25, the short track at 00:22, book 2 chapter 6 and illustrated PDF page 2. The emulator had no audio output. Playback evidence covers player state and progress.

Earlier emulator checks covered larger EPUB text, night mode, keyboard activation and the shelf at 150% text scaling. The shell outside the app UID could not read the EPUB. An empty second profile reported a missing file. A truncated EPUB failed verification. Reloading intact bytes opened chapter one in profile 2 while profile 1 retained chapter three.

These results support continuing backend development. Release validation still requires physical Android trials offline, iOS runtime testing, representative licensed publications and spoken audio, audible playback and lock-screen controls, Bluetooth, interruptions, assistive technology, storage and backup checks, and peak memory measurements.

## Reading layout

EPUB and PDF open in vertical scrolling mode by default. In the reader, use **Reading layout** / **Leesrigting** to choose **Vertical scrolling** / **Blaai vertikaal** or **Horizontal pages** / **Blaai horisontaal**. Each entry remembers its own choice in local SQLite, separately from the reading position. PDF pages keep their original layout. Reflowable EPUBs use Readium’s scroll preference. Fixed layouts and transitions between chapters depend on the edition and native renderer.

On 19 December 2026 the debug lab ran offline on a fresh Android 16 API 36 x86-64 emulator. An upward swipe scrolled the synthetic EPUB text and moved the PDF from page 1 to page 2. Switching to horizontal pages retained page 2. A left swipe advanced to page 3 and a process restart restored both page 3 and horizontal mode. The EPUB switched back to vertical at 150% system text size. These observations cover the shared native renderer in the lab. Integrated release builds and physical devices still need verification.

For device acceptance, open a downloaded EPUB and a multipage PDF in each language. Switch modes mid-chapter and on a zoomed PDF. Check the next and previous controls, text size, night mode, contents, NNT reference navigation, VoiceOver or TalkBack and 150% text. Reopen offline after terminating the process and check the saved location and layout. Confirm another enrollment cannot read the saved position. Record each platform and edition separately.

## Release identities

Keep debug and profile builds on the lab IDs. Confirm the existing listings, signing control and upgrade path before choosing release IDs. The release display name is Kura.

- Android release builds require the Gradle property `kuraReleaseApplicationId` (or the environment variable `ORG_GRADLE_PROJECT_kuraReleaseApplicationId`). Supply ignored `android/key.properties` privately with `storeFile`, `storePassword`, `keyAlias` and `keyPassword`. Resolve relative paths from `android/`. Keep the keystore outside Git. Never use a debug key for distribution.
- On macOS, use the Runner **Release** build setting `KURA_RELEASE_BUNDLE_ID` from the approved signing environment and configure the matching team and provisioning profile. Keep the profile configuration available for unsigned compilation. Verify the archive’s identifier, entitlements and signature against App Store Connect.
- Supply the approved HTTPS origins `KURA_API`, `KURA_STORE_ORIGIN` and `KURA_COVER_ORIGIN` without trailing slashes, plus the base64 `KURA_OFFLINE_PUBLIC_KEY` at build time. Release builds reject the development store. Without an exact store origin, ownership confirmation stays unavailable. Keep the private signing seed on the server. Use `flutter build appbundle --release` and `flutter build ipa --release` with those public defines and approved version numbers. Inspect artifacts before any distribution. Avoid installing over an existing customer or lab app until continuity and backup behavior have been verified.
