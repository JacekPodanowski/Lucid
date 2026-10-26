# releases

The newest deployable builds, refreshed with every new version (the binaries are git-ignored).

- `android/` signed release APKs (`Lucid-<version>-<abi>.apk`; `Lucid-latest.apk` = arm64-v8a, the phone's build). Filled by `tools\publish_release.ps1` after `flutter build apk --release --split-per-abi`.
- `ios/` unsigned IPA (`Lucid-<version>.ipa`, `Lucid-latest.ipa`). Filled by `tools\ios_build.ps1`.

Rule for every agent: after building a new version, update this folder (replace the old files).
