# Lucid PWA (iPhone) — plan

Decided 2026-10-26. Android stays Flutter. iPhone gets a **React PWA** instead of the sideloaded IPA
(an unsigned IPA expires every 7 days and needs GitHub Actions macOS builds). The Flutter iOS code stays in
the repo but is no longer offered on the site; `docs/IOS.md` is historical.

## Rules
- **Everything runs on the phone.** No transcription, storage or sync on vps1. The VPS only serves static files
  (app, and later the model files). Nothing may call a server to process the user's dreams.
- UI text is Polish. Same design system as the app (`Readme.md` section 3: black, `#121212`, purple gradient, Outfit).
- Backup file = the same `lucid-data.json` format as the Android app, so the two can exchange data.

## Where it lives
- Source: `Lucid/pwa/` (Vite + React + TypeScript). Build: `cd pwa && npm run build`.
- Hosting: copy `pwa/dist/.` into `YES/YourEasySite/FRONTEND/public/lucid-app/`, then ship YES.
  nginx (`NGINX/conf.d/server_subdomains.conf`): `lucid.youreasysite.pl` serves the PWA at `/`; the showcase
  page (the YES Lucid site) is at `/home`. The PWA `sw.js` also answers `/sw.js` for the YES page, so the two
  never fight over the service worker scope. The showcase iOS button links to `https://lucid.youreasysite.pl/`.

## Phases
1. **Spike (done, live):** record or pick audio, download a Whisper model (tiny/base/small) into the browser cache,
   transcribe in a Web Worker, show load time, transcription time and real-time factor. Owner tests it on the
   iPhone and reports: which model is usable, how long 30 s of speech takes, whether install to the home screen works.
2. **Pick the model from the numbers.** Self-host the chosen model under `/models/` on YES (no third-party CDN),
   decide CPU/WASM vs WebGPU, and whether cross-origin isolation (COOP/COEP, multi-thread WASM) is worth it.
   If no model is usable: record + type/edit text by hand, transcription optional.
3. **v1 app:** storage (IndexedDB via Dexie, audio blobs in OPFS, `storage.persist()`), recorder, journal list grouped
   by day, entry detail with player, search with Polish letter folding (port `search_fold.dart`), calendar heatmap
   and moon, categories, text commands (port `text_commands.dart`), backup/restore, offline shell.
4. **Hardening:** screen-lock behaviour while recording, microphone re-prompt, eviction warning + export reminder.

## Status 2026-10-26
v1 is live (phase 3 done, tested headless with a fake microphone: record, list, search, calendar, backup round trip, model download and queue). Models still load from huggingface.co (cached in the browser); self-hosting them under `/models/` is open. Not yet verified on a real iPhone: speed per model, WebGPU, recording with the screen locked.

## Known iOS PWA limits
No background work (transcription runs only while the app is open, as a queue); Safari may evict storage under
pressure; recording stops when the screen locks; microphone permission can be asked again in standalone mode.
