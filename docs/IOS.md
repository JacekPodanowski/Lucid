# iOS

Status (2026-10-17): code is prepared, **never built or run on a Mac or iPhone**. Everything below that says "owner step" needs an Apple account; the first real compile happens in GitHub Actions (`.github/workflows/ios.yml`).

## Targets
- **iOS 15.0 minimum** (iPhone 6s / SE 1st gen and newer; about 98% of active iPhones). Set in `ios/Podfile`, the Xcode project and `AppFrameworkInfo.plist`. All pods (sherpa_onnx 13.0, record 12.0, workmanager 14.0) are below that.
- Portrait only on iPhone.

## What differs from Android
| Area | Android | iOS |
|---|---|---|
| Recordings | MediaStore `Music/Lucid` | `Documents/Lucid` (visible in the Files app: `UIFileSharingEnabled`) — `lib/core/ios_audio_storage.dart` |
| m4a to WAV for the ASR | Kotlin MediaCodec | Swift `AVAudioFile` + `AVAudioConverter` — `packages/lucid_native/ios/Classes/LucidNativePlugin.swift` (same channel `lucid/transcription`) |
| Backup export | SAF folder | share sheet ("Save to Files", iCloud, AirDrop) — `ios_backup_folder.dart` |
| Backup import / "Wskaż plik" | SAF picker | `file_picker` |
| Background jobs | WorkManager (fast job, quality job, auto-backup) | **none**: transcription runs while the app is open, backup on pause. `kBackgroundJobsSupported` in `background_jobs.dart` |
| Crash exit reason | `ApplicationExitInfo` | not available (skipped) |
| Old-backup WAV migration | yes | irrelevant (no legacy data) |

## Owner steps (needed so other people can install it)
1. **Apple Developer Program** (99 USD / year). Required for TestFlight and the App Store.
2. In App Store Connect create the app with bundle id `com.lucid.lucid` (change it in Xcode if taken).
3. Create an *Apple Distribution* certificate (export as `.p12`), an *App Store* provisioning profile for the bundle id, and an App Store Connect API key (`.p8`).
4. In the GitHub repo add secrets: `IOS_CERT_P12_BASE64`, `IOS_CERT_PASSWORD`, `IOS_PROVISIONING_PROFILE_BASE64`, `IOS_PROFILE_NAME`, `IOS_TEAM_ID`, `APPSTORE_API_KEY_ID`, `APPSTORE_API_ISSUER_ID`, `APPSTORE_API_KEY_P8`.
5. Run the workflow "iOS build" by hand with *upload* ticked. Testers install through **TestFlight** (up to 10 000 people by public link, no iPhone of yours needed).
6. For the public App Store: privacy policy URL, screenshots, age rating. Privacy answer: no data collected (all on device). The privacy manifest is `ios/Runner/PrivacyInfo.xcprivacy`; `ITSAppUsesNonExemptEncryption` is false.

## Risks to watch on the first real run
- sherpa_onnx on iOS: model download and unpack are shared Dart code, but the first iPhone run decides if speed is acceptable on older phones (iPhone 7/8 have 2 GB RAM; watch for memory kills).
- `record` plugin: AAC m4a at 44.1 kHz should work; check that recording continues when the screen locks (`UIBackgroundModes: audio`).
- The Swift decoder is untested. If the CI compile fails, the error is in `LucidNativePlugin.swift` or the Podfile.
- Fast transcription only runs in the foreground, so a long queue finishes only while the app is open.

## CI account (source stays private)
GitHub Actions minutes are charged to the repo owner. Agents use a **separate account** that owns a private copy of the repo (pushed by URL, no git remote); never push workflows to `origin`.
```
git -c credential.helper= -c 'credential.helper=!gh auth git-credential' push https://github.com/motylica2/Lucid.git main
gh auth switch -u <agent-account>      # or a fine-grained token in GH_TOKEN limited to that repo
gh workflow run ios.yml --repo <agent-account>/Lucid [-f upload=true]
```
Private repo + macOS runner = 10x minutes: the free 2000 minutes are about 15 iOS builds a month, so the workflow is manual only. Alternative with its own free tier: Codemagic.

## Install from a Windows PC (no Mac, no TestFlight)
1. Run the workflow without *upload*; download the artifact `Lucid-unsigned-ipa` (a zip with `Lucid-unsigned.ipa`).
2. PC: install iTunes or Apple Devices (Microsoft Store) plus **Sideloadly** or **AltStore**.
3. iPhone: cable, tap Trust; Settings > Privacy & Security > Developer Mode on (iOS 16+), restart.
4. Sideloadly: pick the IPA, enter an Apple ID, Start. Then Settings > General > VPN & Device Management > trust the developer.
Free Apple ID: app expires after 7 days (reinstall), 3 apps per phone. Paid account: 1 year.
