# Kura reader lab

This standalone Flutter experiment opens local EPUB, PDF and MP3 fixtures. It has no accounts, API, signing secrets or paid content. Profiles 1 and 2 simulate separate local libraries. Use debug builds only. Do not distribute the lab or load customer data.

## Run on Android

From `app/`, use Flutter 3.50.3 with Dart 3.14.3, Android SDK 37 and a configured Android toolchain. The minimum Android API is 24. The generator uses Python 3.11+, ReportLab and ffmpeg. Use an explicit device serial from `adb devices`.

```bash
flutter pub get --enforce-lockfile
flutter analyze
flutter test
flutter build apk --debug
adb -s "$SERIAL" install -r build/app/outputs/flutter-apk/app-debug.apk
fixtures=$(mktemp -d)
uv run --no-project --with reportlab python tool/fixtures.py "$fixtures"
bash tool/load_android.sh "$SERIAL" "$fixtures" 1
adb -s "$SERIAL" shell am start -n za.co.kura.reader_lab/.MainActivity
```

The generator creates an original three-chapter Afrikaans EPUB, a 120-page vector PDF and an hour of quiet audio cues. These are repeatable functional samples. They cannot establish performance on a licensed Bible, image-heavy publication or spoken audiobook.

The loader streams each fixture and its SHA-256 sidecar to the debug app's private cache through `run-as`. It does not stage files in public storage. Leave profile 2 empty to check isolation, then load the same set there to check independent positions. For a corruption check, truncate a copy outside the repository, retain the original sidecar and reload it. Restore the intact set after the check.

## Run on iOS

Use Xcode on macOS with Swift Package Manager and an iOS 15+ target. Select a development team locally and run the Runner scheme. Install the generated fixtures and sidecars in the debug container at `Library/Caches/lab/1/` with the app stopped. For a simulator use `xcrun simctl get_app_container booted za.co.kura.readerLab data` to locate the container. Enable airplane mode before reopening. Physical device evidence is required separately.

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

Tested a debug x86-64 APK on the Android 16 API 36 medium phone emulator with 2 GB RAM and airplane mode enabled. The generator produced 2,586 EPUB bytes, 104,695 PDF bytes and 14,400,487 MP3 bytes. The emulator had no audio output. Player state and elapsed time establish playback progress, not sound quality.

| Sample | First open in a fresh process | Same-process reopen | Result after force-stop |
| --- | ---: | ---: | --- |
| EPUB | 1,671 ms | 477 ms | Restored chapter three |
| PDF | 633 ms | 139 ms | Restored page three |
| MP3 | 669 ms | 373 ms | Restored 32:11, paused |

Each number is one observation from a tap through hash verification to Readium ready or audio prepared. These are debug timings, not first-frame measurements or release percentiles. Sampled process PSS was 349,488 KiB with EPUB open, 531,475 KiB with PDF open and 416,545 KiB with audio open. These snapshots are not peaks.

Chapter navigation, larger EPUB text, night mode, PDF page turns, keyboard activation and the shelf at 150% text scaling worked. Android reported playback in the background at 1.5×, playback with the display off and pause via media key. The shell outside the app UID could not read the EPUB. An empty second profile reported a missing file. A truncated EPUB failed verification. Reloading intact bytes opened chapter one in profile 2 while profile 1 retained chapter three.

Physical Android and iOS builds and trials, actual lock-screen controls, audible playback, Bluetooth, interruptions, assistive technology, low storage, backup and transfer tests, peak memory and representative catalogue fixtures remain open.
