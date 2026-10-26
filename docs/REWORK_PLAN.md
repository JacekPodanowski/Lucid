# Lucid rework plan

> **Status: DONE (2026-10-17).** The rework is finished and the old code is removed (T-19). Kept as the record of decisions D1-D9 and the owner's answers.

Goal: a dream journal that is **smooth, reliable and fun**. Priority order: (1) recordings always play and are easy to get at, (2) no crashes, (3) fast transcription of Polish, (4) fluid UI.

Decisions already made by the owner: rewrite properly rather than patch; store audio in standard, user-accessible files.

## Owner's answers (2026-10-16)

- **m4a is OK** (D1 confirmed). **Phone: Xiaomi Mi Note 10 Lite**, Android only for now, **no iOS version yet** (keep platform code behind small interfaces so iOS can come later).
- **Two transcription tiers:** a **fast** model that gives text right after recording, and a **quality** model (the best, possibly slow) that runs **later, while the phone is charging**, and replaces the fast text. Each recording tile shows an **icon for which tier produced its text** (fast = bolt, quality = sparkle/star; plus "queued for quality" state). Which models fill each tier is decided by the benchmark task, not on paper.
- "Transcribe later while charging" is accepted.
- **Recover old recordings and never lose access to a file (owner's request, important):** old recordings are extracted from the backup zips first (T-2, needs no Flutter) and imported (T-9) even when their audio is damaged. The list is designed to load smoothly: cards read only stored peaks and metadata, never touch audio files; the shared player opens a file only on tap, with a timeout, and never throws. Every recording has **"Otwórz plik"** (open in another app), **"Udostępnij"** and **"Wskaż plik"** (link a file), shown prominently when playback fails or the file is missing.
- **Fast tier must be really fast and light (owner, 2026-10-16):** much faster and lighter than the old Whisper small. Targets on the Mi Note 10 Lite: RTF <= 0.1, model files <= ~100 MB, peak RAM <= ~300 MB, load <= 2 s. Accuracy can be lower because the quality tier replaces the fast text later. Candidates are measured by the benchmark screen (T-10, T-23) before T-11 picks. **If no model meets the targets, there is no fast tier (owner's decision):** recordings wait for the quality run while charging and the tile shows the hourglass; the fast tier stays a single switch to turn on later.
- **Fast model chosen (owner, 2026-10-16): `nemo-fastconformer-transducer-multi-int8`** (NeMo FastConformer transducer multi, int8, 107 MB). Phone benchmark on two recordings of a known text, 3 runs each: RTF 0.078 mean / 0.094 worst, load 1.7 s, word error rate 11.5% (plain reading) and 11.3% (hesitations, content words only); the CTC sibling was close but worse (12.5% / 15.5%). Peak RAM was 794 MB (whole-app peak), above the 300 MB target; the owner accepted it. Whisper tiny was dropped (128% error rate). The quality model is still open: whisper base, small and parakeet are being measured.
- **Notifications (owner's request):** only the quality run shows a notification, with a real progress bar (segments done / total), silent, updated at most once per second, gone when the run ends or the charger is unplugged. The fast model shows none.
- **Strict battery rule (owner's request):** the quality model runs **only while charging** because it drains the battery fast, and background running was a problem before. Enforced by a WorkManager job with `requiresCharging` + `requiresBatteryNotLow`, a charging re-check before every audio segment, per-segment checkpoints, abort on unplug, pause when hot. The fast model runs in the foreground and, since 2026-10-17 (owner), also in the background through a plain one-off WorkManager job (`fast_job.dart`, not expedited: no foreground service, no notification, no new permission; 2 threads, 8 min budget with continuation, per-segment checkpoints, queued when the app goes to the background with entries waiting, cancelled when it returns). **Hard rule: no transcription while a recording is in progress** (in-process state of the recorder plus a heartbeat file `recording.flag` for background engines; checked before the model loads, before every segment and while a segment runs; a recording that starts unloads the model at once). No wake locks and no battery-optimisation exemption. The old watchdog/restart loop and startup permission requests are removed (T-11, T-17).

## Decisions I recommend (D1 and the Android-only scope are confirmed above)

| # | Decision | Why |
|---|---|---|
| D1 | **Audio format: AAC in `.m4a`, not MP3.** | Android has no built-in MP3 encoder; MP3 would need a bundled LAME/FFmpeg library (size, licensing, crash surface). AAC-LC m4a is the platform's native encoder, plays in every app, ~48 kbps mono is small for speech. If you truly need `.mp3`, add it as an export option later. |
| D2 | **Audio lives in a public folder via MediaStore (`Music/Lucid/` or `Recordings/Lucid/`)**, named `YYYY-MM-DD_HHMM_title.m4a`. | Visible in any file manager and music player, survives uninstall, no `MANAGE_EXTERNAL_STORAGE` needed on Android 10+. |
| D3 | **DB stores a relative file name / content URI, never an absolute path.** | Fixes restore and path drift. |
| D4 | **One recorder only** (`record`), waveform drawn from its amplitude stream. Drop `audio_waveforms`. | The dual-recorder setup is the prime suspect for unplayable files. |
| D5 | **Playback with `just_audio`**, one shared player, not one per card. | Mature, handles seek/codecs, light. |
| D6 | **Waveform peaks computed once (during recording) and stored in the DB** as a small int list. | No extraction at list time; cards draw a `CustomPainter`. |
| D7 | **Database: Drift (SQLite) with FTS5 search**, replacing Isar 3. | Isar 3 is unmaintained. One-time import from the app's own backup format. |
| D8 | **ASR models downloaded on first run to app storage, not bundled in assets.** | Removes ~357 MB from the APK and the copy-on-every-launch. |
| D9 | **Backups: stream a zip to a user-chosen folder (SAF picker), plus a human-readable `lucid-data.json` next to the audio files.** | No in-memory zipping; audio is already loose files so the backup is just metadata + optional zip. |

## Framework decision: stay on Flutter

The lag is architectural (see "Known problems" in CLAUDE.md), not caused by Flutter: dual recorders, a PlayerController and waveform extraction per list card, 60 fps whole-list rebuilds, 357 MB asset copy at every launch, fixed 30 s Whisper windows. ASR runs in native C++ (sherpa-onnx) in any framework, so a native rewrite would not make it faster. Flutter keeps iOS open with one codebase.

Alternatives considered: native Kotlin/Compose (Android only, would need a second Swift app), Kotlin Multiplatform (smaller ecosystem, no ready sherpa-onnx integration), React Native (weaker audio/ASR support). Android-specific pieces (MediaStore, m4a decode) go behind a small platform channel with a Swift counterpart later.

**Proof step in Phase 0:** a throwaway screen with a plain list, one `just_audio` player and the new recorder, profiled with `flutter run --profile` on the owner's phone. If frames stay under 16 ms, Flutter is confirmed; if not, revisit this decision before Phase 1.

## Transcription service as built (T-11, 2026-10-16)

- **Owner's decision (2026-10-16): fast model only.** The quality slot is kept but empty: `kQualityModelId = null`. Then a recording ends as `fast` after its fast run; nothing is queued for quality, no WorkManager quality job is scheduled (an old one is cancelled at start), no notification permission is asked, no charging requirement applies, and Settings shows only the fast model card. If the fast model is not downloaded (or fails transiently), waiting entries (`queuedQuality`, empty text, hourglass) are parked as `none` (no icon) so nothing shows an hourglass forever; the fast queue also takes `none` entries with an empty text and an audio file, so they get transcribed once the model is downloaded. Failed retry: empty entries go back to the fast queue, entries with text just keep their text (`none`). To bring the quality tier back, set the id (any `benchmarkCandidates` id; the candidate has to be re-added there, the removed ones are kept in comments) and everything below applies again.
- **Models are one config value each** in `lib/features/transcription/transcription_config.dart`: `kFastModelId = 'nemo-fastconformer-transducer-multi-int8'` (null switches the fast tier off), `kQualityModelId` (null = no quality tier, see above). Models are downloaded (resumable) into the benchmark's `AsrModelStore` folder, so a model downloaded for the benchmark is reused. No checksums: the release publishes none; the READY marker plus the file check guard against half-unpacked models.
- **Queue = `transcriptState`** (no schema change): `queuedQuality` + empty text waits for fast; `fast` (or `queuedQuality` with text) waits for quality; `failed` = missing or undecodable file (Settings: "PONÓW"). Fast never overwrites an edited text; quality replaces the text unless `isEdited`, then sets `quality` either way.
- **Silence detection is a small pure-Dart energy VAD** (`segmenter.dart`), not Silero: no extra model download, unit-tested. It drops leading/trailing silence and pauses over 1 s, packs phrases into segments up to 28 s (fewer Whisper windows), and cuts longer speech at the quietest frame.
- **Decoding** m4a → 16 kHz mono WAV in Kotlin (MediaExtractor + MediaCodec, resampled, streamed), kept only while an entry is being transcribed. The plan and finished segment texts are checkpointed per segment (`<support>/transcription/checkpoints`).
- **Quality job:** unique WorkManager job `lucid_quality_transcription` (requiresCharging + requiresBatteryNotLow), checks the charger before every segment and every 2 s during one, stops on unplug or battery > 40 °C, runs at most 8 minutes and queues its own continuation (appendOrReplace) because WorkManager stops a job after 10 minutes. On stop the segment in flight is abandoned; its native decode finishes on its own (it cannot be interrupted), then the model is freed. Progress notification: native, silent, low importance, at most 1 update/s, removed on every exit path.
- The quality job writes from another engine; it pings the UI through `IsolateNameServer` so the journal refreshes, and the DB has `busy_timeout = 5000`.

## Transcription model research

Facts I could verify:
- **Current**: Whisper *small* int8 via sherpa-onnx. Whisper always encodes a padded 30 s window, so short dreams cost the same as long ones, and small is already at the limit for phones.
- **NVIDIA Parakeet-TDT 0.6B v3** supports **Polish** (25 European languages, auto language detection). NVIDIA's model card reports **7.31 % WER on FLEURS-pl** (7.28 % on MLS). sherpa-onnx ships an int8 build (`sherpa-onnx-nemo-parakeet-tdt-0.6b-v3-int8`) with an encoder of about **622 MB**. It is a transducer, so cost scales with the real audio length instead of a fixed 30 s window, but it is a 600M-parameter model: download size and RAM (likely ~1 GB) are the risk on a phone.
- sherpa-onnx's own model page does not name Polish for most families; **Vosk** lists Polish with ~50 MB models, but it is a different runtime and typically less accurate.

**Light fast-tier candidates (T-23, researched 2026-10-16).** Targets (T-11): RTF <= 0.1, size <= 100 MB, peak RAM <= 300 MB; the benchmark CSV has a `meets_fast_targets` column that checks them. Sizes are from the GitHub `asr-models` release asset list (https://github.com/k2-fsa/sherpa-onnx/releases/tag/asr-models), the API listing was read, no model downloaded.
- **Added, Polish verified:** NVIDIA multilingual FastConformer Hybrid Transducer-CTC Large P&C, about 114M parameters, about 20,000 h, 10 languages: Belarusian, German, English, Spanish, French, Croatian, Italian, **Polish**, Russian, Ukrainian (only about 165 h of it Polish, so expect weaker Polish than Parakeet v3). Source: NVIDIA NGC model card https://catalog.ngc.nvidia.com/orgs/nvidia/teams/nemo/models/stt_multilingual_fastconformer_hybrid_large_pc ; the sherpa-onnx conversion is described in https://huggingface.co/csukuangfj/sherpa-onnx-apk/commit/a7cbab0dffda07785ab23d7db8ce45625985a0a6 . Two exports:
  - CTC int8, **102.3 MB** archive: `sherpa-onnx-nemo-fast-conformer-ctc-be-de-en-es-fr-hr-it-pl-ru-uk-20k-int8.tar.bz2` (the name in the task text was shortened; this is the real file). Offline NeMo CTC config (`model_type nemo_ctc`, one `model.int8.onnx` + `tokens.txt`). Just over the 100 MB size target, likely the fastest. The inner file name `model.int8.onnx` is the sherpa convention for NeMo CTC and was not seen directly (the archive was not downloaded); the resolver falls back to any non-encoder/decoder/joiner `.int8.onnx`.
  - Transducer int8, **106.5 MB** archive: `sherpa-onnx-nemo-fast-conformer-transducer-be-de-en-es-fr-hr-it-pl-ru-uk-20k-int8.tar.bz2`. Same config as Parakeet (`nemo_transducer`: encoder, decoder, joiner, tokens). Usually more accurate than the CTC head.
  Download URL base: `https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/`.
- **Looked at, not added:**
  - NVIDIA Nemotron 3.5 ASR Streaming 0.6B (release has 475 MB int8 archives): Polish is listed (pl-PL, https://huggingface.co/cstr/nemotron-3.5-asr-streaming-GGUF), but a third-party benchmark rates Polish among its weaker languages, it is 4-5 times over the size target and streaming (online recognizer API, a different code path).
  - Whisper tiny/base (already in the list); Whisper distil in the release are English-only (small.en, medium.en) or large (distil-large-v2/v3, 529-577 MB).
  - Moonshine (tiny/base quantized, 30-120 MB): release has en, es, uk, ar, ja, ko, vi, zh only, no Polish.
  - SenseVoice (zh, en, ja, ko, yue): no Polish. NeMo Canary 180M flash int8 (153.7 MB): en, es, de, fr only. Dolphin base CTC int8 (80.7 MB): Eastern-language model, Polish not confirmed, skipped. Kroko streaming zipformers (57 MB): fr, es, en, de only. No streaming zipformer with Polish exists in the release.

Not verified (do not assume): Polish WER of Whisper small/turbo on the same test, speed of any model on *your* phone, Moonshine/Canary Polish support (searches found nothing).

Recommendation: **do not pick on paper; run a benchmark spike (Phase 2a)** on your phone with 10 of your own real recordings, and compare:

1. Whisper small int8 (baseline, current)
2. Whisper base int8 (smaller, faster, worse)
3. Parakeet-TDT 0.6B v3 int8 (best expected Polish accuracy, biggest)
4. Vosk Polish small (fastest/smallest, worst expected accuracy)

Measure: real-time factor, peak RAM, battery/thermal, WER on your own speech (you correct a reference transcript). Pick the lightest model that gives acceptable text. Also keep the option **"transcribe only while charging / on demand"** since a dream journal does not need instant text.

Other speed levers regardless of model: model loaded once and kept in a long-lived isolate (not re-copied); feed real audio length, not padded windows; cut leading/trailing silence with sherpa's VAD (Silero) before decoding; use 2-3 threads, not 4, to avoid thermal throttling and UI starvation.

## Phases

### Phase 0: Toolchain and safety net (blocking, ~half a day)
- Reinstall Flutter stable; fix `android/local.properties`; set JDK 17; install Android cmdline-tools + the NDK; add `adb` to PATH. Run `flutter doctor -v`.
- Make the existing app build and run on the phone as-is.
- **Rescue the existing recordings first.** Write a small standalone script (Dart or Python) that opens the old backup zips, extracts `audio/*` to a normal folder, and reports for each file whether it is a valid WAV (header + size vs. data length). This tells us how many are truly corrupt vs. just unplayable in the app, and it gives you your audio back immediately.
- Tag the old code (`git tag legacy-v1`) and commit the generated files policy (ignore `*.g.dart` or commit them, pick one).
- Add `flutter analyze` and a minimal CI-less pre-commit habit.
- Add crash visibility: `FlutterError.onError`, `PlatformDispatcher.instance.onError`, and a local log file (no cloud).

### Phase 1: Reliable audio (the top priority)
- New `AudioStorage` service: record to a temp file, validate (non-empty, decodable, duration > 0), then publish into MediaStore with the D2 name; return a stable reference.
- New `RecorderService` on `record` only: AAC-LC m4a, 44.1 kHz mono 128 kbps (owner, 2026-10-16; was 16 kHz 48 kbps), amplitude stream -> peaks list. Handle interruptions (phone call, app backgrounded) by finalising the file; recover partial files on next start.
- New `PlayerService` on `just_audio`: single player, current-entry state only, position stream scoped to the playing card via a `ValueNotifier` (no whole-list rebuilds).
- Playback failure path: if a file is missing/corrupt show a clear state and a "locate file" action instead of silently doing nothing.
- Migration of existing entries: convert legacy WAV to m4a in the background, one file at a time, **keep the original until the converted file verifies**, then relocate. Never delete on failure.
- Tests: recorder/validator unit tests, a playback integration test on device.

### Phase 2: Fast transcription
- 2a: benchmark spike (above), decide the model. Add `ModelManager` (download with resume + checksum + progress, stored in app files dir, deleted/changed from Settings).
- 2b: new `TranscriptionService`: one long-lived isolate, model loaded lazily and unloaded after idle, queue persisted in the DB (survives restarts), cancel/retry, VAD segmenting, decode m4a -> 16 kHz PCM through a small Android `MediaCodec` channel (or via `just_audio`-independent decoder), progress + notification via a proper foreground service only while working.
- Remove the watchdog kill/restart loop; failures mark the entry "retry" and never block the queue.
- Keep text commands ("nowa linia") as a pure post-processing step with unit tests.

### Phase 3: Data layer
- Drift schema: `entries` (id, title, text, audio_ref, duration_ms, created_at, category_id FK, peaks blob, state, error, favorite, edited), `categories`, `commands`; FTS5 table for search.
- Importer from the legacy backup format v1-v3 and from the live Isar DB (read-only, once).
- Paged list queries (by day), not "load everything"; per-entry providers keyed by id.

### Phase 4: UI rebuild, smooth and fun
- Keep the identity from the spec ("Eternal Minimalism": black, purple gradient), rebuild screens on a clean structure: `lib/features/{journal,recorder,calendar,search,settings}/`, shared `lib/core/`.
- List: `SliverList` with day headers, `const` cards, `RepaintBoundary` on waveforms, no per-card controllers, no continuous shimmer; skeletons only while loading.
- Entry card waveform = `CustomPainter` from stored peaks.
- Recorder screen: live amplitude visual, big haptic-assisted record button, auto-title suggestion from first words, "record now" from a home-screen shortcut/quick tile (fun and low-friction).
- Calendar heatmap and moon phase kept; computed from SQL aggregates.
- Reminder: a single opt-in daily notification; ask for permissions when the feature is enabled, not at every launch.
- Profile every screen with Flutter DevTools in `--profile` on the real phone; budget 16 ms frames.

### Phase 5: Backup and export
- Settings: "Export everything" (SAF folder, streamed zip + `lucid-data.json`), "Import". Because audio is already loose m4a files, you can also just copy the folder.
- Optional auto-backup of metadata only (small, fast), audio left in its public folder.

### Phase 6: Hardening and release
- Real release signing key (currently release is signed with the debug key); keep ProGuard rules for sherpa/ONNX.
- Crash-free soak test: 100 recordings, rotate, background/foreground, kill during recording.
- Remove unused permissions (`MANAGE_EXTERNAL_STORAGE`, `INTERNET` except model download, battery optimisation).

## Execution notes for agents
- One phase = one branch; merge only when `flutter analyze` is clean and the phase's tests pass.
- Parallelisable after Phase 0: Phase 1 (audio) and Phase 2a (benchmark spike) are independent; Phase 3 depends on D7 being confirmed; Phase 4 depends on 1 and 3.
- The Phase 0 rescue script has no dependencies on the app and should be done first.
- Never touch a user's audio files destructively. Always verify, then move.

## Open questions for the owner
1. OK with **m4a (AAC)** instead of literal MP3 (D1)?
2. Public folder preference: `Music/Lucid` (shows in music apps) or `Recordings/Lucid`?
3. Which phone (model, RAM)? This decides whether Parakeet v3 is realistic.
4. Do you need iOS, or Android only? (Android-only simplifies MediaStore/ASR decoding a lot.)
5. Is "transcribe later while charging" acceptable if the best model is slow?

## Sources
- [NVIDIA parakeet-tdt-0.6b-v3 model card](https://huggingface.co/nvidia/parakeet-tdt-0.6b-v3) (Polish, 7.31 % FLEURS WER)
- [sherpa-onnx pretrained models](https://k2-fsa.github.io/sherpa/onnx/pretrained_models/index.html)
- [parakeet-tdt-0.6b-v3 int8 ONNX for sherpa (MynaLuna)](https://huggingface.co/CreativeSkipper/MynaLuna-ASR)
- [Vosk offline speech recognition](https://alphacephei.com/vosk/)
