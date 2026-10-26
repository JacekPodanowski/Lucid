// Lucid PWA - diagnostics (temporary, easy to remove).
//
// Plain script loaded by index.html with <script defer src="/diagnostics.js">. It does not touch the app's code:
// it only reads what the app leaves in the browser (IndexedDB "lucid", Cache "transformers-cache", settings in the
// kv table) and starts its OWN copy of the speech worker to prove that the model really loads and transcribes.
//
// A small "Diagnostyka" pill (bottom left) opens a panel. "Uruchom diagnostykę" runs every check, then sends the
// report to POST /api/v1/lucid/diagnostics/ (BACKEND/api/views/lucid.py). Agents read it from the server:
//   GET /api/v1/lucid/diagnostics/list/            (admin login)  - latest report + file names
//   <MEDIA_ROOT>/.lucid_diagnostics/latest.json     (on vps1, in the media_vol volume)
// Errors of the app (window errors, unhandled rejections, console.error) are collected from page load on, kept in
// localStorage between launches and attached to every report.
//
// Privacy: the report holds counts, sizes, states and timings - never the text of the user's dream entries. Only the
// microphone test (started on purpose) sends the recognised sentence.
//
// To hide it: set ENABLED to false below, or delete the <script> line from index.html.
// This file must live in Lucid\pwa\public\ too, otherwise the next build of the PWA removes it.
(function () {
    'use strict';

    var ENABLED = true;
    if (!ENABLED) return;

    var API = (location.hostname === 'localhost' || location.hostname === '127.0.0.1')
        ? location.protocol + '//' + location.hostname + ':8000/api/v1'
        : 'https://api.youreasysite.pl/api/v1';
    var ERR_KEY = 'lucidDiagErrors';
    var LAST_KEY = 'lucidDiagLast';
    var CACHE_NAME = 'transformers-cache';
    var STEP_TIMEOUT_MS = 180000;

    // ---- error collection (starts immediately) ----------------------------------------------------

    var errors = [];
    try { errors = JSON.parse(localStorage.getItem(ERR_KEY) || '[]'); } catch (e) { errors = []; }
    if (!Array.isArray(errors)) errors = [];

    function rememberError(kind, msg) {
        try {
            errors.push({ t: new Date().toISOString(), kind: kind, msg: String(msg).slice(0, 600) });
            if (errors.length > 60) errors = errors.slice(-60);
            localStorage.setItem(ERR_KEY, JSON.stringify(errors));
        } catch (e) { /* storage full or blocked */ }
    }

    window.addEventListener('error', function (e) {
        rememberError('error', (e.message || 'error') + (e.filename ? ' @' + e.filename + ':' + e.lineno : ''));
    });
    window.addEventListener('unhandledrejection', function (e) {
        var r = e.reason;
        rememberError('rejection', r && r.stack ? r.stack : String(r));
    });
    ['error', 'warn'].forEach(function (level) {
        var orig = console[level];
        console[level] = function () {
            try {
                rememberError('console.' + level, Array.prototype.map.call(arguments, function (a) {
                    return a instanceof Error ? (a.stack || a.message) : (typeof a === 'object' ? JSON.stringify(a) : String(a));
                }).join(' '));
            } catch (e) { /* ignore */ }
            return orig.apply(console, arguments);
        };
    });

    // ---- helpers ------------------------------------------------------------------------------------

    function randomId() {
        var chars = 'abcdefghijklmnopqrstuvwxyz0123456789';
        var out = '';
        for (var i = 0; i < 12; i++) out += chars.charAt(Math.floor(Math.random() * chars.length));
        return out;
    }

    function withTimeout(promise, ms, label) {
        return new Promise(function (resolve, reject) {
            var timer = setTimeout(function () { reject(new Error('timeout po ' + Math.round(ms / 1000) + ' s: ' + label)); }, ms);
            promise.then(function (v) { clearTimeout(timer); resolve(v); }, function (e) { clearTimeout(timer); reject(e); });
        });
    }

    function fmtBytes(n) {
        if (n == null) return '?';
        if (n < 1024) return n + ' B';
        if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
        return (n / 1048576).toFixed(1) + ' MB';
    }

    // ---- IndexedDB "lucid" (Dexie) ----------------------------------------------------------------

    function dbExists() {
        if (!indexedDB.databases) return Promise.resolve(null); // unknown
        return indexedDB.databases().then(function (list) {
            return list.some(function (d) { return d.name === 'lucid'; });
        });
    }

    // Opens the existing database WITHOUT creating it (an empty one would break Dexie's own upgrade).
    function openLucidDb() {
        return new Promise(function (resolve, reject) {
            var req = indexedDB.open('lucid');
            req.onupgradeneeded = function (e) { e.target.transaction.abort(); };
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error || new Error('nie mozna otworzyc bazy lucid')); };
            req.onblocked = function () { reject(new Error('baza lucid zablokowana')); };
        });
    }

    function getAll(db, store) {
        return new Promise(function (resolve, reject) {
            var tx = db.transaction(store, 'readonly');
            var req = tx.objectStore(store).getAll();
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error); };
        });
    }

    // Blobs are not loaded into the result: only the size and type of every audio record.
    function audioIndex(db) {
        return new Promise(function (resolve, reject) {
            var out = {};
            var tx = db.transaction('audio', 'readonly');
            var req = tx.objectStore('audio').openCursor();
            req.onsuccess = function () {
                var cur = req.result;
                if (!cur) { resolve(out); return; }
                var v = cur.value || {};
                out[cur.key] = { size: v.blob ? v.blob.size : null, type: v.blob ? v.blob.type : null };
                cur.continue();
            };
            req.onerror = function () { reject(req.error); };
        });
    }

    function getAudioBlob(db, fileName) {
        return new Promise(function (resolve, reject) {
            var req = db.transaction('audio', 'readonly').objectStore('audio').get(fileName);
            req.onsuccess = function () { resolve(req.result ? req.result.blob : null); };
            req.onerror = function () { reject(req.error); };
        });
    }

    // ---- model cache (Cache API "transformers-cache") ---------------------------------------------

    var HF_RE = /huggingface\.co\/([^/]+\/[^/]+)\/resolve\/[^/]+\/(.+?)(\?.*)?$/;

    function countBody(res) {
        if (!res.body || !res.body.getReader) return res.clone().arrayBuffer().then(function (b) { return b.byteLength; });
        var reader = res.clone().body.getReader();
        var total = 0;
        function pump() {
            return reader.read().then(function (r) {
                if (r.done) return total;
                total += r.value.byteLength;
                return pump();
            });
        }
        return pump();
    }

    // Returns { models: { id: [ {file, size, header, status, ok} ] } } for every model found in the cache.
    function scanModelCache() {
        if (!window.caches) return Promise.reject(new Error('Cache API niedostepne'));
        return caches.has(CACHE_NAME).then(function (has) {
            if (!has) return { exists: false, models: {}, other: 0 };
            return caches.open(CACHE_NAME).then(function (cache) {
                return cache.keys().then(function (reqs) {
                    var models = {};
                    var other = 0;
                    var chain = Promise.resolve();
                    reqs.forEach(function (req) {
                        var m = HF_RE.exec(req.url);
                        if (!m) { other++; return; }
                        chain = chain.then(function () {
                            return cache.match(req).then(function (res) {
                                if (!res) return null;
                                var header = res.headers.get('content-length');
                                return countBody(res).then(function (counted) {
                                    var list = models[m[1]] || (models[m[1]] = []);
                                    list.push({
                                        file: m[2],
                                        size: counted,
                                        header: header == null ? null : Number(header),
                                        status: res.status,
                                        ok: res.ok
                                    });
                                });
                            });
                        });
                    });
                    return chain.then(function () { return { exists: true, models: models, other: other }; });
                });
            });
        });
    }

    // What a Whisper ONNX model needs before it can load. Patterns, because quantised names differ.
    var REQUIRED = [
        { name: 'config.json', re: /^config\.json$/ },
        { name: 'preprocessor_config.json', re: /^preprocessor_config\.json$/ },
        { name: 'tokenizer.json', re: /^tokenizer\.json$/ },
        { name: 'onnx/encoder_model*.onnx', re: /^onnx\/encoder_model.*\.onnx$/, minSize: 1048576 },
        { name: 'onnx/decoder_model_merged*.onnx', re: /^onnx\/decoder_model_merged.*\.onnx$/, minSize: 1048576 }
    ];

    function checkModelFiles(files) {
        var problems = [];
        REQUIRED.forEach(function (req) {
            var hit = (files || []).filter(function (f) { return req.re.test(f.file); });
            if (!hit.length) { problems.push('brak ' + req.name); return; }
            var good = hit.some(function (f) {
                return f.ok && f.size >= (req.minSize || 2) && (f.header == null || f.header === f.size);
            });
            if (!good) {
                problems.push(req.name + ' uszkodzony (' + hit.map(function (f) {
                    return f.file + ' ' + fmtBytes(f.size) + (f.header != null && f.header !== f.size ? ' z ' + fmtBytes(f.header) : '') + ' HTTP ' + f.status;
                }).join('; ') + ')');
            }
        });
        (files || []).forEach(function (f) {
            if (/\.onnx$/.test(f.file) && f.header != null && f.header !== f.size) problems.push(f.file + ' obciety: ' + fmtBytes(f.size) + ' z ' + fmtBytes(f.header));
        });
        return problems;
    }

    // ---- audio ---------------------------------------------------------------------------------------

    function decodeTo16k(blob, maxSeconds) {
        var AC = window.AudioContext || window.webkitAudioContext;
        if (!AC) return Promise.reject(new Error('AudioContext niedostepny'));
        return blob.arrayBuffer().then(function (buf) {
            var ctx = new AC();
            return new Promise(function (resolve, reject) {
                ctx.decodeAudioData(buf, resolve, reject); // callback form: older Safari has no promise form
            }).then(function (audio) {
                try { ctx.close(); } catch (e) { /* ignore */ }
                var seconds = Math.min(audio.duration, maxSeconds || 30);
                var frames = Math.max(1, Math.ceil(seconds * 16000));
                var Off = window.OfflineAudioContext || window.webkitOfflineAudioContext;
                var off = new Off(1, frames, 16000);
                var src = off.createBufferSource();
                src.buffer = audio;
                src.connect(off.destination);
                src.start(0);
                return new Promise(function (resolve, reject) {
                    var p = off.startRendering(resolve, reject);
                    if (p && p.then) p.then(resolve, reject);
                }).then(function (rendered) {
                    var data = rendered.getChannelData(0).slice();
                    var peak = 0;
                    for (var i = 0; i < data.length; i += 16) { var a = Math.abs(data[i]); if (a > peak) peak = a; }
                    return { samples: data, duration: audio.duration, sampleRate: audio.sampleRate, channels: audio.numberOfChannels, peak: peak };
                });
            });
        });
    }

    // ---- speech worker (our own copy) ---------------------------------------------------------------

    var worker = null;
    var workerUrl = null;
    var pending = {};
    var progressLog = null;
    var seq = 1;

    function findWorkerUrl() {
        if (workerUrl) return Promise.resolve(workerUrl);
        var s = document.querySelector('script[type="module"][src]');
        if (!s) return Promise.reject(new Error('nie znaleziono skryptu aplikacji'));
        return fetch(s.src).then(function (r) { return r.text(); }).then(function (txt) {
            var m = /\/app\/asr\.worker-[A-Za-z0-9_-]+\.js/.exec(txt);
            if (!m) throw new Error('w pakiecie aplikacji nie ma adresu workera asr');
            workerUrl = m[0];
            return workerUrl;
        });
    }

    function startWorker() {
        if (worker) return Promise.resolve(worker);
        return findWorkerUrl().then(function (url) {
            worker = new Worker(url, { type: 'module' });
            worker.onmessage = function (e) {
                var d = e.data || {};
                if (d.type === 'progress') {
                    if (progressLog && d.p) progressLog.push(d.p.status + (d.p.file ? ':' + d.p.file : ''));
                    return;
                }
                var key = d.type === 'loaded' ? 'load' : (d.id != null ? d.id : (pending.load ? 'load' : null));
                var waiter = pending[key];
                if (!waiter) return;
                delete pending[key];
                if (d.type === 'error') waiter.reject(new Error(d.error || 'blad workera'));
                else waiter.resolve(d);
            };
            worker.onerror = function (e) {
                var err = new Error('worker: ' + (e.message || 'blad ladowania') + (e.filename ? ' @' + e.filename + ':' + e.lineno : ''));
                Object.keys(pending).forEach(function (k) { pending[k].reject(err); delete pending[k]; });
            };
            return worker;
        });
    }

    function stopWorker() {
        if (worker) { worker.terminate(); worker = null; }
        pending = {};
    }

    function loadModel(model, device) {
        return startWorker().then(function (w) {
            return new Promise(function (resolve, reject) {
                pending.load = { resolve: resolve, reject: reject };
                w.postMessage({ type: 'load', model: model, device: device });
            });
        });
    }

    function transcribe(samples) {
        return startWorker().then(function (w) {
            var id = seq++;
            return new Promise(function (resolve, reject) {
                pending[id] = { resolve: resolve, reject: reject };
                var copy = new Float32Array(samples); // the worker takes ownership of the buffer
                w.postMessage({ type: 'transcribe', id: id, audio: copy }, [copy.buffer]);
            });
        });
    }

    // ---- the checks ---------------------------------------------------------------------------------

    function run(ui, options) {
        var report = {
            app: 'lucid',
            version: 1,
            id: randomId(),
            startedAt: new Date().toISOString(),
            page: location.href,
            steps: [],
            errors: errors.slice(-30)
        };
        var ctx = {}; // values shared between steps

        function step(name, fn, opts) {
            var t0 = performance.now();
            var entry = { name: name, status: 'run', detail: '', ms: 0 };
            report.steps.push(entry);
            ui.update(report);
            var needs = opts && opts.needs;
            if (needs && !needs()) {
                entry.status = 'skip';
                entry.detail = (opts && opts.skipReason) || 'pominiete (poprzedni krok nie przeszedl)';
                ui.update(report);
                return Promise.resolve();
            }
            return withTimeout(Promise.resolve().then(fn), (opts && opts.timeout) || STEP_TIMEOUT_MS, name).then(function (r) {
                r = r || {};
                entry.status = r.status || 'ok';
                entry.detail = r.detail == null ? '' : (typeof r.detail === 'string' ? r.detail : JSON.stringify(r.detail));
                if (r.data) entry.data = r.data;
            }, function (e) {
                entry.status = 'fail';
                entry.detail = String(e && e.message ? e.message : e);
            }).then(function () {
                entry.ms = Math.round(performance.now() - t0);
                ui.update(report);
            });
        }

        var chain = Promise.resolve();
        function add(name, fn, opts) { chain = chain.then(function () { return step(name, fn, opts); }); }

        add('Srodowisko', function () {
            var standalone = navigator.standalone === true || (window.matchMedia && matchMedia('(display-mode: standalone)').matches);
            var data = {
                userAgent: navigator.userAgent,
                standalone: standalone,
                language: navigator.language,
                online: navigator.onLine,
                screen: screen.width + 'x' + screen.height + '@' + window.devicePixelRatio,
                secureContext: window.isSecureContext,
                deviceMemoryGb: navigator.deviceMemory || null,
                hardwareConcurrency: navigator.hardwareConcurrency || null,
                webAssembly: typeof WebAssembly === 'object',
                simd: null,
                module: 'type=module Worker: ' + (typeof Worker === 'function')
            };
            ctx.standalone = standalone;
            var detail = (standalone ? 'uruchomione z ikony (standalone)' : 'w karcie przegladarki (NIE z ikony)') + ', online=' + navigator.onLine;
            return { status: standalone ? 'ok' : 'warn', detail: detail, data: data };
        });

        add('Trwaly magazyn (persist)', function () {
            if (!navigator.storage || !navigator.storage.persisted) return { status: 'warn', detail: 'navigator.storage.persist niedostepne' };
            return navigator.storage.persisted().then(function (was) {
                if (was) return { detail: 'przyznany' };
                return navigator.storage.persist().then(function (now) {
                    return { status: now ? 'ok' : 'warn', detail: now ? 'przyznany po prosbie' : 'odmowa: iOS moze usunac dane (dodaj do ekranu poczatkowego)' };
                });
            });
        });

        add('Miejsce w magazynie', function () {
            if (!navigator.storage || !navigator.storage.estimate) return { status: 'warn', detail: 'estimate niedostepne' };
            return navigator.storage.estimate().then(function (e) {
                var free = e.quota - e.usage;
                return { status: free < 400 * 1048576 ? 'warn' : 'ok', detail: 'uzyte ' + fmtBytes(e.usage) + ' z ' + fmtBytes(e.quota), data: { usage: e.usage, quota: e.quota } };
            });
        });

        add('Service worker', function () {
            if (!navigator.serviceWorker) return { status: 'fail', detail: 'brak serviceWorker' };
            return navigator.serviceWorker.getRegistration('/').then(function (reg) {
                if (!reg) return { status: 'warn', detail: 'nie zarejestrowany' };
                var st = reg.active ? reg.active.state : (reg.installing ? 'installing' : (reg.waiting ? 'waiting' : '?'));
                return { status: reg.active ? 'ok' : 'warn', detail: 'scope ' + reg.scope + ', stan ' + st + ', kontroluje te karte: ' + !!navigator.serviceWorker.controller };
            });
        });

        add('Pliki aplikacji (siec)', function () {
            var urls = ['/manifest.webmanifest', '/icons/icon-192.png', document.querySelector('script[type="module"][src]').getAttribute('src')];
            return Promise.all(urls.map(function (u) {
                return fetch(u, { cache: 'no-store' }).then(function (r) { return u + ' ' + r.status + ' ' + (r.headers.get('content-type') || ''); }, function (e) { return u + ' BLAD ' + e.message; });
            })).then(function (res) {
                var bad = res.filter(function (s) { return !/ 200 /.test(s); });
                return { status: bad.length ? 'fail' : 'ok', detail: res.join(' | ') };
            });
        });

        add('Serwer API', function () {
            return fetch(API + '/health/', { cache: 'no-store' }).then(function (r) {
                return { status: r.ok ? 'ok' : 'warn', detail: 'health HTTP ' + r.status };
            });
        }, { timeout: 20000 });

        add('Baza lucid (IndexedDB)', function () {
            return dbExists().then(function (exists) {
                if (exists === false) return { status: 'warn', detail: 'baza "lucid" jeszcze nie istnieje (aplikacja nie zapisala nic)' };
                if (exists === null) return { status: 'warn', detail: 'indexedDB.databases niedostepne, pomijam' };
                return openLucidDb().then(function (db) {
                    ctx.db = db;
                    var stores = Array.prototype.slice.call(db.objectStoreNames);
                    return getAll(db, 'kv').then(function (kv) {
                        var settings = {};
                        kv.forEach(function (row) {
                            var v = row.value;
                            settings[row.key] = (typeof v === 'string' && v.length > 80) ? v.slice(0, 80) + '...' : v;
                        });
                        ctx.settings = settings;
                        return getAll(db, 'entries').then(function (entries) {
                            ctx.entries = entries;
                            var stat = { entries: entries.length, queued: 0, withError: 0, audioMissing: 0, withAudio: 0, noText: 0 };
                            entries.forEach(function (e) {
                                if (e.queued) stat.queued++;
                                if (e.transcriptError) stat.withError++;
                                if (e.audioMissing) stat.audioMissing++;
                                if (e.audioFileName) stat.withAudio++;
                                if (!e.text) stat.noText++;
                            });
                            return audioIndex(db).then(function (audio) {
                                ctx.audio = audio;
                                var names = Object.keys(audio);
                                var total = names.reduce(function (s, n) { return s + (audio[n].size || 0); }, 0);
                                var empty = names.filter(function (n) { return !audio[n].size; });
                                stat.audioFiles = names.length;
                                stat.audioBytes = total;
                                stat.audioEmpty = empty.length;
                                // entries pointing at an audio record that is not there
                                stat.audioRecordMissing = entries.filter(function (e) { return e.audioFileName && !audio[e.audioFileName]; }).length;
                                var bad = stat.audioEmpty || stat.audioRecordMissing;
                                return {
                                    status: bad ? 'warn' : 'ok',
                                    detail: 'tabele: ' + stores.join(', ') + '; wpisow ' + stat.entries + ', w kolejce ' + stat.queued + ', z bledem transkrypcji ' + stat.withError
                                        + ', nagran ' + stat.audioFiles + ' (' + fmtBytes(total) + ')' + (stat.audioEmpty ? ', PUSTYCH nagran ' + stat.audioEmpty : '')
                                        + (stat.audioRecordMissing ? ', wpisow bez pliku nagrania ' + stat.audioRecordMissing : ''),
                                    data: { stores: stores, settings: settings, stats: stat, transcriptErrors: entries.filter(function (e) { return e.transcriptError; }).slice(-5).map(function (e) { return { id: e.id, error: String(e.transcriptError).slice(0, 200) }; }) }
                                };
                            });
                        });
                    });
                });
            });
        });

        add('Model: pliki w pamieci', function () {
            var settings = ctx.settings || {};
            ctx.model = settings.asrModel || 'onnx-community/whisper-base';
            ctx.device = settings.asrDevice || 'wasm';
            return scanModelCache().then(function (scan) {
                ctx.scan = scan;
                var names = Object.keys(scan.models);
                var files = scan.models[ctx.model] || [];
                ctx.modelFiles = files;
                var problems = files.length ? checkModelFiles(files) : ['model ' + ctx.model + ' nie ma ani jednego pliku w pamieci podrecznej'];
                ctx.modelComplete = problems.length === 0;
                var summary = names.map(function (n) {
                    var sum = scan.models[n].reduce(function (s, f) { return s + f.size; }, 0);
                    return n + ' (' + scan.models[n].length + ' plikow, ' + fmtBytes(sum) + ')';
                }).join('; ') || 'pusto';
                var ready = settings.asrReadyModel;
                var expectedReady = ctx.model + '|' + ctx.device;
                var notes = [];
                if (ready === expectedReady && !ctx.modelComplete) notes.push('APLIKACJA MYSLI, ZE MODEL JEST GOTOWY (asrReadyModel), ale pliki sa niekompletne - blad wykrywania');
                if (ready !== expectedReady && ctx.modelComplete) notes.push('pliki modelu sa komplet, ale aplikacja nie oznaczyla go jako gotowy (asrReadyModel=' + JSON.stringify(ready || '') + ')');
                return {
                    status: ctx.modelComplete ? (notes.length ? 'warn' : 'ok') : 'fail',
                    detail: 'wybrany: ' + ctx.model + ' / ' + ctx.device + '; w pamieci: ' + summary
                        + (problems.length ? '; PROBLEMY: ' + problems.join(', ') : '') + (notes.length ? '; ' + notes.join('; ') : ''),
                    data: { selected: ctx.model, device: ctx.device, asrReadyModel: ready || null, files: files, problems: problems, notes: notes, models: Object.keys(scan.models) }
                };
            });
        });

        add('Model: ladowanie i rozpakowanie', function () {
            progressLog = [];
            var t0 = performance.now();
            return loadModel(ctx.model, ctx.device).then(function () {
                var downloaded = progressLog.filter(function (s) { return /^(download|progress)/.test(s); });
                ctx.modelLoaded = true;
                return {
                    status: downloaded.length ? 'warn' : 'ok',
                    detail: 'zaladowany w ' + Math.round(performance.now() - t0) + ' ms' + (downloaded.length ? ', ale POBRANO z sieci (' + downloaded.length + ' zdarzen): czegos brakowalo w pamieci' : ', z pamieci podrecznej'),
                    data: { events: progressLog.slice(0, 40) }
                };
            });
        }, {
            needs: function () { return ctx.modelComplete || options.allowDownload; },
            skipReason: 'model nie jest kompletny w pamieci; uzyj "Pobierz model i testuj", zeby go sciagnac (ok. 80 MB)'
        });

        add('Transkrypcja: ton testowy', function () {
            var n = 16000 * 3;
            var samples = new Float32Array(n);
            for (var i = 0; i < n; i++) samples[i] = 0.2 * Math.sin(2 * Math.PI * 440 * i / 16000);
            var t0 = performance.now();
            return transcribe(samples).then(function (d) {
                return { detail: 'worker odpowiedzial w ' + Math.round(performance.now() - t0) + ' ms (tekst: ' + JSON.stringify(String(d.text || '').slice(0, 60)) + ')' };
            });
        }, { needs: function () { return ctx.modelLoaded; }, skipReason: 'model nie zaladowany' });

        add('Nagrania w bazie: dekodowanie', function () {
            var entries = (ctx.entries || []).filter(function (e) { return e.audioFileName && ctx.audio && ctx.audio[e.audioFileName] && ctx.audio[e.audioFileName].size; });
            entries.sort(function (a, b) { return (b.createdAt || 0) - (a.createdAt || 0); });
            var recent = entries.slice(0, 3);
            if (!recent.length) return { status: 'skip', detail: 'brak nagran w bazie' };
            var results = [];
            var chain2 = Promise.resolve();
            recent.forEach(function (e) {
                chain2 = chain2.then(function () {
                    return getAudioBlob(ctx.db, e.audioFileName).then(function (blob) {
                        return decodeTo16k(blob, 30).then(function (d) {
                            var row = { entryId: e.id, file: e.audioFileName, type: blob.type, size: blob.size, duration: Math.round(d.duration * 10) / 10, channels: d.channels, peak: Math.round(d.peak * 1000) / 1000, textLength: (e.text || '').length, transcriptError: e.transcriptError ? String(e.transcriptError).slice(0, 120) : null };
                            if (!ctx.firstDecoded) ctx.firstDecoded = { samples: d.samples, row: row };
                            row.ok = d.duration > 0.3 && d.peak > 0.001;
                            results.push(row);
                        }, function (err) {
                            results.push({ entryId: e.id, file: e.audioFileName, size: blob.size, type: blob.type, ok: false, error: String(err && err.message ? err.message : err) });
                        });
                    });
                });
            });
            return chain2.then(function () {
                var bad = results.filter(function (r) { return !r.ok; });
                return {
                    status: bad.length ? 'fail' : 'ok',
                    detail: results.length + ' ostatnich nagran: ' + results.map(function (r) { return r.ok ? (r.duration + ' s ' + r.type) : ('BLAD ' + (r.error || 'cisza/zbyt krotkie')); }).join('; '),
                    data: { recordings: results }
                };
            });
        }, { needs: function () { return ctx.db; }, skipReason: 'brak bazy' });

        add('Transkrypcja: ostatnie nagranie', function () {
            if (!ctx.firstDecoded) return { status: 'skip', detail: 'brak zdekodowanego nagrania' };
            var t0 = performance.now();
            return transcribe(ctx.firstDecoded.samples).then(function (d) {
                var text = String(d.text || '').trim();
                return {
                    status: text ? 'ok' : 'warn',
                    detail: 'rozpoznano ' + text.length + ' znakow w ' + Math.round(performance.now() - t0) + ' ms dla nagrania ' + ctx.firstDecoded.row.duration + ' s' + (text ? '' : ' (pusty wynik: cisza albo zle dane)'),
                    data: { textLength: text.length, words: text ? text.split(/\s+/).length : 0, audioSeconds: ctx.firstDecoded.row.duration }
                };
            });
        }, { needs: function () { return ctx.modelLoaded && ctx.firstDecoded; }, skipReason: 'brak zaladowanego modelu albo nagrania' });

        return chain.then(function () {
            report.finishedAt = new Date().toISOString();
            report.summary = summarize(report);
            ui.update(report);
            return report;
        });
    }

    function summarize(report) {
        var s = { ok: 0, warn: 0, fail: 0, skip: 0 };
        report.steps.forEach(function (st) { if (s[st.status] != null) s[st.status]++; });
        return s;
    }

    // Optional step: record 4 s from the microphone and push it through the whole path.
    function runMicTest(ui, report) {
        var entry = { name: 'Test mikrofonu (4 s)', status: 'run', detail: 'powiedz zdanie po polsku...', ms: 0 };
        var t0 = performance.now();
        report.steps.push(entry);
        ui.update(report);
        var chunks = [];
        var mime = '';
        return withTimeout(navigator.mediaDevices.getUserMedia({ audio: true }).then(function (stream) {
            var types = ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm'];
            for (var i = 0; i < types.length; i++) { if (window.MediaRecorder && MediaRecorder.isTypeSupported(types[i])) { mime = types[i]; break; } }
            var rec = mime ? new MediaRecorder(stream, { mimeType: mime }) : new MediaRecorder(stream);
            rec.ondataavailable = function (e) { if (e.data && e.data.size) chunks.push(e.data); };
            return new Promise(function (resolve) {
                rec.onstop = function () { stream.getTracks().forEach(function (t) { t.stop(); }); resolve(); };
                rec.start(1000);
                setTimeout(function () { rec.stop(); }, 4000);
            });
        }).then(function () {
            var blob = new Blob(chunks, { type: mime || (chunks[0] && chunks[0].type) || '' });
            if (!blob.size) throw new Error('nagranie ma 0 B');
            return decodeTo16k(blob, 30).then(function (d) {
                return loadModel(report.modelUsed || 'onnx-community/whisper-base', report.deviceUsed || 'wasm').then(function () {
                    return transcribe(d.samples).then(function (res) {
                        entry.status = String(res.text || '').trim() ? 'ok' : 'warn';
                        entry.detail = 'nagranie ' + fmtBytes(blob.size) + ' ' + blob.type + ', ' + (Math.round(d.duration * 10) / 10) + ' s, peak ' + (Math.round(d.peak * 1000) / 1000) + '; rozpoznano: ' + JSON.stringify(String(res.text || '').trim());
                        entry.data = { mime: blob.type, size: blob.size, duration: d.duration, peak: d.peak, text: String(res.text || '').trim() };
                    });
                });
            });
        }), 150000, 'test mikrofonu').catch(function (e) {
            entry.status = 'fail';
            entry.detail = String(e && e.message ? e.message : e);
        }).then(function () {
            entry.ms = Math.round(performance.now() - t0);
            report.summary = summarize(report);
            ui.update(report);
        });
    }

    function send(report) {
        return fetch(API + '/lucid/diagnostics/', {
            method: 'POST',
            headers: { 'Content-Type': 'application/json' },
            body: JSON.stringify(report)
        }).then(function (r) {
            if (!r.ok) throw new Error('serwer odpowiedzial HTTP ' + r.status);
            return r.json();
        });
    }

    // ---- UI ------------------------------------------------------------------------------------------

    var CSS = ''
        + '#lucid-diag-pill{position:fixed;left:10px;bottom:max(10px,env(safe-area-inset-bottom));z-index:2147482000;border:1px solid rgba(255,255,255,.25);'
        + 'background:rgba(0,0,0,.55);color:rgba(255,255,255,.7);font:11px -apple-system,Helvetica,Arial,sans-serif;border-radius:999px;padding:6px 11px;opacity:.7}'
        + '#lucid-diag{position:fixed;inset:0;z-index:2147482500;overflow-y:auto;-webkit-overflow-scrolling:touch;background:#000;color:#fff;'
        + 'font:14px/1.5 -apple-system,Helvetica,Arial,sans-serif;padding:max(16px,env(safe-area-inset-top)) 16px max(24px,env(safe-area-inset-bottom))}'
        + '#lucid-diag *{box-sizing:border-box}'
        + '#lucid-diag h1{font-size:22px;font-weight:300;margin:6px 0 4px}'
        + '#lucid-diag .d-sub{color:rgba(255,255,255,.6);font-size:13px;margin:0 0 14px}'
        + '#lucid-diag .d-row{display:flex;flex-wrap:wrap;gap:8px;margin:12px 0}'
        + '#lucid-diag button{font:inherit;color:#fff;border:1px solid rgba(255,255,255,.4);background:rgba(255,255,255,.1);border-radius:999px;padding:10px 16px}'
        + '#lucid-diag button.d-main{background:linear-gradient(135deg,#4A00E0,#8E2DE2);border-color:transparent}'
        + '#lucid-diag button:disabled{opacity:.4}'
        + '#lucid-diag .d-step{border:1px solid rgba(255,255,255,.14);border-radius:14px;padding:10px 12px;margin:8px 0;background:rgba(255,255,255,.04)}'
        + '#lucid-diag .d-name{display:flex;justify-content:space-between;gap:8px;font-weight:500}'
        + '#lucid-diag .d-detail{margin-top:4px;font-size:12px;color:rgba(255,255,255,.68);word-break:break-word;font-family:ui-monospace,Menlo,monospace}'
        + '#lucid-diag .s-ok{color:#34c759}#lucid-diag .s-warn{color:#ff9f0a}#lucid-diag .s-fail{color:#ff453a}#lucid-diag .s-skip{color:#8e8e93}#lucid-diag .s-run{color:#64d2ff}'
        + '#lucid-diag .d-sum{margin:10px 0;font-size:15px}';

    var STATUS = { ok: 'OK', warn: 'UWAGA', fail: 'BLAD', skip: 'POMINIETO', run: '...' };

    function el(tag, cls, text) {
        var n = document.createElement(tag);
        if (cls) n.className = cls;
        if (text != null) n.textContent = text;
        return n;
    }

    function openPanel() {
        if (document.getElementById('lucid-diag')) return;
        var style = el('style');
        style.textContent = CSS;
        var panel = el('div');
        panel.id = 'lucid-diag';
        panel.setAttribute('role', 'dialog');
        panel.setAttribute('aria-label', 'Diagnostyka Lucid');
        panel.appendChild(style);
        panel.appendChild(el('h1', null, 'Diagnostyka Lucid'));
        panel.appendChild(el('p', 'd-sub', 'Sprawdza przegladarke, magazyn, model mowy i nagrania, potem wysyla wynik na serwer. Tresc wpisow nie jest wysylana.'));
        var row = el('div', 'd-row');
        var bRun = el('button', 'd-main', 'Uruchom diagnostyke');
        var bDl = el('button', null, 'Pobierz model i testuj');
        var bMic = el('button', null, 'Test mikrofonu (4 s)');
        var bCopy = el('button', null, 'Kopiuj raport');
        var bClose = el('button', null, 'Zamknij');
        [bRun, bDl, bMic, bCopy, bClose].forEach(function (b) { b.type = 'button'; row.appendChild(b); });
        bMic.disabled = true;
        bCopy.disabled = true;
        var sum = el('div', 'd-sum');
        var sendLine = el('div', 'd-sub');
        var list = el('div');
        panel.appendChild(row);
        panel.appendChild(sum);
        panel.appendChild(sendLine);
        panel.appendChild(list);
        document.body.appendChild(panel);
        var prevOverflow = document.documentElement.style.overflow;
        document.documentElement.style.overflow = 'hidden';

        var current = null;
        var busy = false;

        var ui = {
            update: function (report) {
                list.textContent = '';
                report.steps.forEach(function (st) {
                    var box = el('div', 'd-step');
                    var name = el('div', 'd-name');
                    name.appendChild(el('span', null, st.name));
                    name.appendChild(el('span', 's-' + st.status, STATUS[st.status] + (st.ms ? ' ' + st.ms + ' ms' : '')));
                    box.appendChild(name);
                    if (st.detail) box.appendChild(el('div', 'd-detail', st.detail));
                    list.appendChild(box);
                });
                var s = summarize(report);
                sum.textContent = 'OK ' + s.ok + '  UWAGA ' + s.warn + '  BLAD ' + s.fail + '  POMINIETO ' + s.skip;
            }
        };

        function sendNow(report) {
            sendLine.textContent = 'Wysylam raport na serwer...';
            return send(report).then(function (r) {
                sendLine.textContent = 'Wyslano na serwer (' + report.id + ', plik ' + r.file + '). Agent moze go juz czytac.';
            }, function (e) {
                sendLine.textContent = 'NIE wyslano: ' + e.message + '. Uzyj "Kopiuj raport" i wklej do rozmowy.';
            });
        }

        function start(allowDownload) {
            if (busy) return;
            busy = true;
            [bRun, bDl, bMic].forEach(function (b) { b.disabled = true; });
            sendLine.textContent = '';
            run(ui, { allowDownload: allowDownload }).then(function (report) {
                current = report;
                var model = report.steps.filter(function (s) { return s.name === 'Model: pliki w pamieci'; })[0];
                if (model && model.data) { report.modelUsed = model.data.selected; report.deviceUsed = model.data.device; }
                try { localStorage.setItem(LAST_KEY, JSON.stringify({ id: report.id, at: report.finishedAt, summary: report.summary })); } catch (e) { /* ignore */ }
                bCopy.disabled = false;
                return sendNow(report);
            }).then(function () {
                busy = false;
                bRun.disabled = false;
                bDl.disabled = false;
                bMic.disabled = false;
            });
        }

        bRun.addEventListener('click', function () { start(false); });
        bDl.addEventListener('click', function () { start(true); });
        bMic.addEventListener('click', function () {
            if (busy || !current) return;
            busy = true;
            [bRun, bDl, bMic].forEach(function (b) { b.disabled = true; });
            runMicTest(ui, current).then(function () { return sendNow(current); }).then(function () {
                busy = false;
                [bRun, bDl, bMic].forEach(function (b) { b.disabled = false; });
            });
        });
        bCopy.addEventListener('click', function () {
            if (!current) return;
            var text = JSON.stringify(current, null, 2);
            if (navigator.clipboard && navigator.clipboard.writeText) {
                navigator.clipboard.writeText(text).then(function () { bCopy.textContent = 'Skopiowano'; }, function () { bCopy.textContent = 'Nie udalo sie'; });
            }
        });
        bClose.addEventListener('click', function () {
            stopWorker();
            document.documentElement.style.overflow = prevOverflow;
            if (panel.parentNode) panel.parentNode.removeChild(panel);
        });
    }

    function mountPill() {
        if (document.getElementById('lucid-diag-pill')) return;
        var style = el('style');
        style.textContent = CSS;
        document.head.appendChild(style);
        var pill = el('button', null, 'Diagnostyka');
        pill.id = 'lucid-diag-pill';
        pill.type = 'button';
        pill.addEventListener('click', openPanel);
        document.body.appendChild(pill);
        if (/[?&]diag=1(&|$)/.test(location.search)) openPanel();
    }

    if (document.body) mountPill();
    else document.addEventListener('DOMContentLoaded', mountPill);
})();
