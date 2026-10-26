// Lucid PWA - diagnostics wizard (temporary, easy to remove).
//
// Plain script loaded by index.html with <script defer src="/diagnostics.js">. It does not touch the app's code.
// The app opens it from Ustawienia -> Diagnostyka (window.lucidDiag.open()); "?diag=1" in the address opens it too.
//
// It leads the user step by step: permission to write files, microphone, a 10 s test recording done the way the
// app does it (stop, decode, save), the speech model files, loading the model, and transcribing the test recording.
// Every step is timed, so a freeze shows up as "this stage took N ms / did not finish". After EACH step the whole
// report so far goes to POST /api/v1/lucid/diagnostics/ (BACKEND/api/views/lucid.py), so a hang in a later step
// does not lose the earlier results. Agents read it from the server:
//   GET /api/v1/lucid/diagnostics/list/            (admin login)  - latest report + file names
//   <MEDIA_ROOT>/.lucid_diagnostics/latest.json     (on vps1, in the media_vol volume)
// The user can also copy the report ("Kopiuj raport"). Errors of the app (window errors, rejections, console.error)
// are collected from page load on and attached to the report.
//
// Privacy: the report holds counts, sizes, states and timings - never the text of the user's dream entries. The
// recognised sentence of the test recording is sent (the user said it on purpose).
//
// Test data is written to its own IndexedDB "lucid-diag-test" and removed afterwards; the app's data is only read.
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
    var MODEL_CACHE = 'lucid-model-nemo-v1';
    var MODEL_FILES = ['tokens.txt', 'decoder.int8.onnx', 'joiner.int8.onnx', 'encoder.int8.onnx'];
    var TEST_DB = 'lucid-diag-test';
    var REC_SECONDS = 10;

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
            var timer = setTimeout(function () { reject(new Error('NIE ZAKONCZYL SIE w ' + Math.round(ms / 1000) + ' s: ' + label)); }, ms);
            promise.then(function (v) { clearTimeout(timer); resolve(v); }, function (e) { clearTimeout(timer); reject(e); });
        });
    }

    function fmtBytes(n) {
        if (n == null) return '?';
        if (n < 1024) return n + ' B';
        if (n < 1048576) return (n / 1024).toFixed(1) + ' KB';
        return (n / 1048576).toFixed(1) + ' MB';
    }

    function msg(e) { return String(e && e.message ? e.message : e); }

    // Longest time the page was blocked (timer late by this much) since the last reset: a frozen screen shows here.
    var stall = { last: performance.now(), max: 0 };
    setInterval(function () {
        var now = performance.now();
        var gap = now - stall.last - 100;
        if (gap > stall.max) stall.max = gap;
        stall.last = now;
    }, 100);
    function resetStall() { stall.max = 0; stall.last = performance.now(); }

    // ---- IndexedDB: the app's database (read only) and our own test database --------------------------

    function openLucidDb() {
        return new Promise(function (resolve, reject) {
            var req = indexedDB.open('lucid');
            req.onupgradeneeded = function (e) { e.target.transaction.abort(); }; // never create an empty one
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error || new Error('nie mozna otworzyc bazy lucid')); };
            req.onblocked = function () { reject(new Error('baza lucid zablokowana')); };
        });
    }

    function getAll(db, store) {
        return new Promise(function (resolve, reject) {
            var req = db.transaction(store, 'readonly').objectStore(store).getAll();
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error); };
        });
    }

    function openTestDb() {
        return new Promise(function (resolve, reject) {
            var req = indexedDB.open(TEST_DB, 1);
            req.onupgradeneeded = function () { req.result.createObjectStore('blobs'); };
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error || new Error('nie mozna otworzyc bazy testowej')); };
            req.onblocked = function () { reject(new Error('baza testowa zablokowana')); };
        });
    }

    function idbPut(db, key, value) {
        return new Promise(function (resolve, reject) {
            var tx = db.transaction('blobs', 'readwrite');
            tx.objectStore('blobs').put(value, key);
            tx.oncomplete = function () { resolve(); };
            tx.onerror = function () { reject(tx.error || new Error('zapis do IndexedDB nie powiodl sie')); };
            tx.onabort = function () { reject(tx.error || new Error('zapis do IndexedDB przerwany')); };
        });
    }

    function idbGet(db, key) {
        return new Promise(function (resolve, reject) {
            var req = db.transaction('blobs', 'readonly').objectStore('blobs').get(key);
            req.onsuccess = function () { resolve(req.result); };
            req.onerror = function () { reject(req.error); };
        });
    }

    function deleteTestDb() {
        return new Promise(function (resolve) {
            var req = indexedDB.deleteDatabase(TEST_DB);
            req.onsuccess = req.onerror = req.onblocked = function () { resolve(); };
        });
    }

    // ---- audio ---------------------------------------------------------------------------------------

    function pickMime() {
        if (!window.MediaRecorder) return '';
        var types = ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm'];
        for (var i = 0; i < types.length; i++) if (MediaRecorder.isTypeSupported(types[i])) return types[i];
        return '';
    }

    // Same as the app's toMono16k: decode, then resample to 16 kHz mono.
    function decodeTo16k(blob) {
        var AC = window.AudioContext || window.webkitAudioContext;
        if (!AC) return Promise.reject(new Error('AudioContext niedostepny'));
        return blob.arrayBuffer().then(function (buf) {
            var ctx = new AC();
            return new Promise(function (resolve, reject) {
                ctx.decodeAudioData(buf, resolve, reject);
            }).then(function (audio) {
                try { ctx.close(); } catch (e) { /* ignore */ }
                var frames = Math.max(1, Math.ceil(audio.duration * 16000));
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
                    return { samples: data, duration: audio.duration, peak: peak };
                });
            });
        });
    }

    function computePeaks(samples) {
        var n = 64, step = Math.max(1, Math.floor(samples.length / n)), out = [];
        for (var i = 0; i < n; i++) {
            var m = 0;
            for (var j = i * step; j < Math.min(samples.length, (i + 1) * step); j++) { var a = Math.abs(samples[j]); if (a > m) m = a; }
            out.push(m);
        }
        return out;
    }

    // Records REC_SECONDS from the microphone and then does what the app does with a recording. `order`:
    //   'app' - stop the tracks and close the audio context first, then MediaRecorder.stop() (what Recorder.tsx does)
    //   'nometer' - like 'app' but without the AudioContext level meter on the microphone (iOS Safari can record 0 B
    //               when an AudioContext reads the same stream)
    // Every stage is timed and has its own timeout, so the report names the stage that froze.
    function recordTest(order, h) {
        var st = { order: order, mime: '', stages: {}, chunks: 0 };
        var stream, rec, ctx, raf, chunks = [], t0;
        var AC = window.AudioContext || window.webkitAudioContext;

        function release() {
            if (raf) cancelAnimationFrame(raf);
            if (stream) stream.getTracks().forEach(function (t) { try { t.stop(); } catch (e) { /* ignore */ } });
            if (ctx) { try { ctx.close(); } catch (e) { /* ignore */ } }
        }

        function stage(name, fn, timeout) {
            var s0 = performance.now();
            h.note('etap: ' + name + '...');
            return withTimeout(Promise.resolve().then(fn), timeout || 20000, name).then(function (v) {
                st.stages[name] = Math.round(performance.now() - s0);
                return v;
            }, function (e) {
                st.stages[name] = Math.round(performance.now() - s0);
                st.failedStage = name;
                throw new Error(name + ': ' + msg(e));
            });
        }

        return stage('dostep do mikrofonu', function () {
            return navigator.mediaDevices.getUserMedia({ audio: true });
        }, 60000).then(function (s) {
            stream = s;
            st.mime = pickMime();
            rec = st.mime ? new MediaRecorder(stream, { mimeType: st.mime }) : new MediaRecorder(stream);
            rec.ondataavailable = function (e) { if (e.data && e.data.size) { chunks.push(e.data); st.chunks++; } };
            if (AC && order !== 'nometer') {
                // the app draws a level meter from an analyser while recording
                ctx = new AC();
                var an = ctx.createAnalyser();
                an.fftSize = 256;
                ctx.createMediaStreamSource(stream).connect(an);
                var buf = new Uint8Array(an.frequencyBinCount);
                var tick = function () { an.getByteTimeDomainData(buf); raf = requestAnimationFrame(tick); };
                tick();
            }
            var stopped = new Promise(function (resolve) {
                rec.onstop = function () { resolve(performance.now()); };
            });
            rec.start(1000);
            t0 = performance.now();
            return new Promise(function (resolve) {
                var timer = setInterval(function () {
                    var left = Math.max(0, REC_SECONDS - Math.round((performance.now() - t0) / 1000));
                    h.note('NAGRYWAM - mow teraz, zostalo ' + left + ' s');
                }, 250);
                setTimeout(function () { clearInterval(timer); resolve(); }, REC_SECONDS * 1000);
            }).then(function () {
                h.note('koncze nagranie...');
                resetStall();
                var tStop = performance.now();
                if (order !== 'alt') release();
                st.stateBeforeStop = rec.state;
                try { if (rec.state !== 'inactive') rec.stop(); } catch (e) { st.stopError = msg(e); }
                return withTimeout(stopped, 8000, 'MediaRecorder nie wywolal onstop').then(function (tDone) {
                    st.stopMs = Math.round(tDone - tStop);
                }, function (e) {
                    st.stopMs = null;
                    st.failedStage = 'zatrzymanie nagrania';
                    throw new Error('zatrzymanie nagrania: ' + msg(e) + (st.stopError ? ' (stop() rzucilo: ' + st.stopError + ')' : '') + ', stan nagrywarki: ' + rec.state);
                });
            });
        }).then(function () {
            if (order === 'alt') release();
            return stage('zlozenie pliku', function () {
                st.blob = new Blob(chunks, { type: st.mime || (chunks[0] && chunks[0].type) || '' });
                st.size = st.blob.size;
                st.type = st.blob.type;
                if (!st.size) throw new Error('nagranie ma 0 B (kawalkow: ' + st.chunks + ')');
            });
        }).then(function () {
            return stage('dekodowanie dzwieku', function () {
                return decodeTo16k(st.blob).then(function (d) {
                    st.samples = d.samples;
                    st.duration = Math.round(d.duration * 10) / 10;
                    st.peak = Math.round(d.peak * 1000) / 1000;
                });
            }, 30000);
        }).then(function () {
            return stage('obliczenie ksztaltu fali', function () { st.peaks = computePeaks(st.samples).length; });
        }).then(function () {
            return stage('zapis do bazy', function () {
                return openTestDb().then(function (db) {
                    return idbPut(db, 'rec-' + order, st.blob).then(function () { return idbGet(db, 'rec-' + order); }).then(function (back) {
                        db.close();
                        if (!back || back.size !== st.size) throw new Error('po odczycie rozmiar ' + (back ? back.size : 'brak') + ' zamiast ' + st.size);
                    });
                });
            }, 20000);
        }).then(function () {
            st.maxStallMs = Math.round(stall.max);
            return st;
        }, function (e) {
            release();
            st.maxStallMs = Math.round(stall.max);
            e.rec = st;
            throw e;
        });
    }

    // ---- speech worker (our own copy of the app's worker) --------------------------------------------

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
                    if (progressLog && d.p) progressLog.push({ loaded: d.p.loaded, total: d.p.total });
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

    function loadModel() {
        return startWorker().then(function (w) {
            return new Promise(function (resolve, reject) {
                pending.load = { resolve: resolve, reject: reject };
                w.postMessage({ type: 'load', model: 'nemo-fastconformer-transducer-multi-int8', device: 'wasm' });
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

    // ---- the steps ------------------------------------------------------------------------------------
    // Each step: { title, text (what to do), button, optional, auto, run(ctx, h) -> {status, detail, data} }

    function recDetail(st) {
        var stages = Object.keys(st.stages).map(function (k) { return k + ' ' + st.stages[k] + ' ms'; }).join(', ');
        return 'plik ' + fmtBytes(st.size) + ' ' + st.type + ', ' + st.duration + ' s, glosnosc ' + st.peak
            + '; zatrzymanie ' + st.stopMs + ' ms; najdluzsze zawieszenie ekranu ' + st.maxStallMs + ' ms; etapy: ' + stages;
    }

    function recData(st) {
        return { order: st.order, mime: st.mime, size: st.size, type: st.type, duration: st.duration, peak: st.peak, chunks: st.chunks,
            stages: st.stages, stopMs: st.stopMs, stateBeforeStop: st.stateBeforeStop, stopError: st.stopError || null, maxStallMs: st.maxStallMs, failedStage: st.failedStage || null };
    }

    function recStep(order, title, text, button, optional) {
        return {
            title: title, text: text, button: button, optional: optional,
            run: function (ctx, h) {
                return recordTest(order, h).then(function (st) {
                    if (order === 'app' || !ctx.rec || !ctx.rec.samples) ctx.rec = st;
                    var bad = st.maxStallMs > 3000 || st.peak < 0.001 || st.duration < REC_SECONDS - 3;
                    var why = [];
                    if (st.maxStallMs > 3000) why.push('ekran byl zamrozony ' + Math.round(st.maxStallMs / 1000) + ' s');
                    if (st.peak < 0.001) why.push('nagranie to cisza');
                    if (st.duration < REC_SECONDS - 3) why.push('nagranie krotsze niz ' + REC_SECONDS + ' s');
                    return { status: bad ? 'warn' : 'ok', detail: (why.length ? why.join(', ') + '. ' : '') + recDetail(st), data: recData(st) };
                }, function (e) {
                    var st = e.rec;
                    return { status: 'fail', detail: msg(e) + (st ? '. Do tej chwili: ' + recDetail({ stages: st.stages, size: st.size, type: st.type, duration: st.duration, peak: st.peak, stopMs: st.stopMs, maxStallMs: st.maxStallMs }) : ''), data: st ? recData(st) : null };
                });
            }
        };
    }

    var STEPS = [
        {
            title: 'Srodowisko', auto: true,
            run: function (ctx) {
                var standalone = navigator.standalone === true || (window.matchMedia && matchMedia('(display-mode: standalone)').matches);
                var data = {
                    userAgent: navigator.userAgent, standalone: standalone, language: navigator.language, online: navigator.onLine,
                    screen: screen.width + 'x' + screen.height + '@' + window.devicePixelRatio, secureContext: window.isSecureContext,
                    deviceMemoryGb: navigator.deviceMemory || null, hardwareConcurrency: navigator.hardwareConcurrency || null,
                    webAssembly: typeof WebAssembly === 'object', mediaRecorder: !!window.MediaRecorder, recordMime: pickMime() || null
                };
                ctx.standalone = standalone;
                var done = function (est) {
                    if (est) { data.storageUsage = est.usage; data.storageQuota = est.quota; }
                    var low = est && est.quota - est.usage < 400 * 1048576;
                    var bad = !standalone || low || !data.mediaRecorder;
                    return {
                        status: bad ? 'warn' : 'ok',
                        detail: (standalone ? 'uruchomione z ikony' : 'w karcie przegladarki (NIE z ikony)') + ', online=' + navigator.onLine
                            + ', nagrywanie: ' + (data.recordMime || 'brak MediaRecorder') + (est ? ', pamiec ' + fmtBytes(est.usage) + ' z ' + fmtBytes(est.quota) : ''),
                        data: data
                    };
                };
                if (!navigator.storage || !navigator.storage.estimate) return done(null);
                return navigator.storage.estimate().then(done, function () { return done(null); });
            }
        },
        {
            title: 'Zgoda na zapis plikow',
            text: 'Aplikacja musi moc zapisywac nagrania na telefonie. Dotknij przycisku: telefon moze zapytac o zgode na trwaly zapis. Potem sprawdze, czy zapis i odczyt dzialaja.',
            button: 'Zezwol i sprawdz zapis',
            run: function (ctx) {
                var data = {};
                var persist = navigator.storage && navigator.storage.persisted
                    ? navigator.storage.persisted().then(function (was) {
                        data.persistedBefore = was;
                        if (was) return true;
                        return navigator.storage.persist();
                    }) : Promise.resolve(null);
                return persist.then(function (granted) {
                    data.persisted = granted;
                    var t0 = performance.now();
                    var probe = new Blob([new Uint8Array(2 * 1048576)], { type: 'application/octet-stream' });
                    return withTimeout(openTestDb().then(function (db) {
                        return idbPut(db, 'probe', probe).then(function () { return idbGet(db, 'probe'); }).then(function (back) {
                            db.close();
                            if (!back || back.size !== probe.size) throw new Error('odczyt zwrocil ' + (back ? back.size : 'nic') + ' B zamiast ' + probe.size);
                            data.indexedDbMs = Math.round(performance.now() - t0);
                        });
                    }), 20000, 'zapis 2 MB do IndexedDB');
                }).then(function () {
                    if (!window.caches) { data.cache = 'niedostepne'; return null; }
                    var t0 = performance.now();
                    return caches.open('lucid-diag-test').then(function (c) {
                        return c.put('/__diag', new Response(new Uint8Array(1048576))).then(function () { return c.match('/__diag'); }).then(function (r) {
                            return r ? r.arrayBuffer() : null;
                        }).then(function (b) {
                            data.cache = b && b.byteLength === 1048576 ? 'ok' : 'blad odczytu';
                            data.cacheMs = Math.round(performance.now() - t0);
                            return caches.delete('lucid-diag-test');
                        });
                    });
                }).then(function () {
                    data.opfs = !!(navigator.storage && navigator.storage.getDirectory);
                    return deleteTestDb();
                }).then(function () {
                    var ok = data.cache === 'ok';
                    var notes = [];
                    if (data.persisted === false) notes.push('telefon NIE przyznal trwalego zapisu (Safari moze skasowac dane; dodaj aplikacje do ekranu poczatkowego)');
                    if (!ok) notes.push('pamiec podreczna: ' + data.cache);
                    return {
                        status: ok && data.persisted !== false ? 'ok' : 'warn',
                        detail: 'trwaly zapis: ' + (data.persisted == null ? 'nie do sprawdzenia' : data.persisted ? 'tak' : 'nie') + '; zapis i odczyt 2 MB w bazie ' + data.indexedDbMs + ' ms; pamiec podreczna ' + data.cache
                            + (notes.length ? '. ' + notes.join('; ') : ''),
                        data: data
                    };
                });
            }
        },
        {
            title: 'Mikrofon',
            text: 'Dotknij przycisku i zezwol na mikrofon, gdy telefon zapyta.',
            button: 'Zezwol na mikrofon',
            run: function () {
                if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) return { status: 'fail', detail: 'brak getUserMedia' };
                return withTimeout(navigator.mediaDevices.getUserMedia({ audio: true }), 60000, 'zgoda na mikrofon').then(function (s) {
                    var tracks = s.getAudioTracks().map(function (t) { return { label: t.label, state: t.readyState, settings: t.getSettings ? t.getSettings() : null }; });
                    s.getTracks().forEach(function (t) { t.stop(); });
                    return { detail: 'mikrofon dziala: ' + (tracks[0] ? tracks[0].label || 'bez nazwy' : '?'), data: { tracks: tracks } };
                });
            }
        },
        recStep('app', 'Nagranie ' + REC_SECONDS + ' s (tak jak w aplikacji)',
            'Dotknij przycisku i przez ' + REC_SECONDS + ' sekund mow cos po polsku, np. opowiedz co jadles dzis na sniadanie. Nie blokuj ekranu. Potem sprawdze, czy nagranie sie zapisalo i ile trwal kazdy etap.',
            'Nagraj ' + REC_SECONDS + ' s', false),
        recStep('nometer', 'Nagranie ' + REC_SECONDS + ' s (bez miernika poziomu)',
            'To samo jeszcze raz, ale bez paska poziomu dzwieku, ktory aplikacja rysuje podczas nagrywania. Pomaga ustalic, czy on psuje nagranie.',
            'Nagraj ' + REC_SECONDS + ' s', true),
        {
            title: 'Pliki modelu mowy',
            text: 'Sprawdze, czy model jest pobrany na telefon i czy pliki sa kompletne.',
            button: 'Sprawdz model',
            run: function (ctx) {
                if (!window.caches) return { status: 'fail', detail: 'Cache API niedostepne' };
                return caches.open(MODEL_CACHE).then(function (cache) {
                    var chain = Promise.resolve();
                    var files = [];
                    MODEL_FILES.forEach(function (name) {
                        chain = chain.then(function () {
                            return cache.match('/__model/nemo/' + name).then(function (res) {
                                if (!res) { files.push({ file: name, size: null }); return null; }
                                return res.arrayBuffer().then(function (b) { files.push({ file: name, size: b.byteLength }); });
                            });
                        });
                    });
                    return chain.then(function () { return files; });
                }).then(function (files) {
                    var missing = files.filter(function (f) { return !f.size; }).map(function (f) { return f.file; });
                    var enc = files.filter(function (f) { return f.file === 'encoder.int8.onnx'; })[0];
                    var small = enc && enc.size && enc.size < 50 * 1048576;
                    ctx.modelCached = missing.length === 0 && !small;
                    return openLucidDb().then(function (db) {
                        return getAll(db, 'kv').then(function (kv) {
                            var ready = null;
                            kv.forEach(function (r) { if (r.key === 'asrReadyModel') ready = r.value; });
                            return getAll(db, 'entries').then(function (entries) {
                                db.close();
                                return { ready: ready, entries: entries.length, queued: entries.filter(function (e) { return e.queued; }).length, withError: entries.filter(function (e) { return e.transcriptError; }).length };
                            });
                        });
                    }, function (e) { return { dbError: msg(e) }; }).then(function (app) {
                        var problems = [];
                        if (missing.length) problems.push('brak: ' + missing.join(', '));
                        if (small) problems.push('encoder za maly (' + fmtBytes(enc.size) + '), pobranie przerwane');
                        if (app.ready && !ctx.modelCached) problems.push('aplikacja mysli, ze model jest gotowy, ale pliki sa niekompletne');
                        return {
                            status: problems.length ? 'fail' : 'ok',
                            detail: files.map(function (f) { return f.file + ' ' + fmtBytes(f.size); }).join(', ') + '; wpisow w dzienniku ' + (app.entries == null ? '?' : app.entries) + ', w kolejce ' + (app.queued == null ? '?' : app.queued) + ', z bledem transkrypcji ' + (app.withError == null ? '?' : app.withError)
                                + (problems.length ? '. PROBLEMY: ' + problems.join('; ') : ''),
                            data: { files: files, app: app, problems: problems }
                        };
                    });
                });
            }
        },
        {
            title: 'Ladowanie modelu',
            text: 'Zaladuje model do pamieci. Jesli go nie ma na telefonie, zostanie pobrany (ok. 107 MB, zalecane Wi-Fi). To moze potrwac minute lub dwie.',
            button: 'Zaladuj model',
            run: function (ctx, h) {
                progressLog = [];
                var t0 = performance.now();
                var timer = setInterval(function () {
                    var last = progressLog[progressLog.length - 1];
                    h.note(last && last.total ? 'pobieranie ' + Math.round(last.loaded / last.total * 100) + '%' : 'laduje... ' + Math.round((performance.now() - t0) / 1000) + ' s');
                }, 500);
                return withTimeout(loadModel(), 300000, 'ladowanie modelu').then(function (d) {
                    clearInterval(timer);
                    ctx.modelLoaded = true;
                    var downloaded = progressLog.length > 0;
                    return {
                        status: downloaded && ctx.modelCached ? 'warn' : 'ok',
                        detail: 'zaladowany w ' + Math.round(performance.now() - t0) + ' ms' + (downloaded ? ', pobrano z sieci' + (ctx.modelCached ? ' mimo kompletnych plikow w pamieci' : '') : ', z pamieci telefonu'),
                        data: { ms: Math.round(performance.now() - t0), downloaded: downloaded }
                    };
                }, function (e) { clearInterval(timer); throw e; });
            }
        },
        {
            title: 'Przepisanie nagrania',
            text: 'Model przepisze Twoje 10-sekundowe nagranie na tekst. Wynik (tekst) zostanie wyslany razem z raportem.',
            button: 'Przepisz nagranie',
            run: function (ctx) {
                if (!ctx.modelLoaded) return { status: 'skip', detail: 'model nie zaladowany' };
                if (!ctx.rec || !ctx.rec.samples) return { status: 'skip', detail: 'brak nagrania z wczesniejszego kroku' };
                var t0 = performance.now();
                return withTimeout(transcribe(ctx.rec.samples), 180000, 'przepisywanie').then(function (d) {
                    var text = String(d.text || '').trim();
                    var ms = Math.round(performance.now() - t0);
                    return {
                        status: text ? 'ok' : 'warn',
                        detail: ms + ' ms dla nagrania ' + ctx.rec.duration + ' s; rozpoznano: ' + JSON.stringify(text) + (text ? '' : ' (pusty wynik)'),
                        data: { ms: ms, audioSeconds: ctx.rec.duration, text: text, words: text ? text.split(/\s+/).length : 0 }
                    };
                });
            }
        }
    ];

    // ---- running the wizard -----------------------------------------------------------------------------

    function summarize(report) {
        var s = { ok: 0, warn: 0, fail: 0, skip: 0 };
        report.steps.forEach(function (st) { if (s[st.status] != null) s[st.status]++; });
        return s;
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
        + '#lucid-diag{position:fixed;inset:0;z-index:2147482500;overflow-y:auto;-webkit-overflow-scrolling:touch;background:#000;color:#fff;'
        + 'font:14px/1.5 -apple-system,Helvetica,Arial,sans-serif;padding:max(16px,env(safe-area-inset-top)) 16px max(24px,env(safe-area-inset-bottom))}'
        + '#lucid-diag *{box-sizing:border-box}'
        + '#lucid-diag h1{font-size:22px;font-weight:300;margin:6px 0 4px}'
        + '#lucid-diag h2{font-size:17px;font-weight:500;margin:0 0 6px}'
        + '#lucid-diag .d-sub{color:rgba(255,255,255,.6);font-size:13px;margin:0 0 10px}'
        + '#lucid-diag .d-row{display:flex;flex-wrap:wrap;gap:8px;margin:12px 0}'
        + '#lucid-diag button{font:inherit;color:#fff;border:1px solid rgba(255,255,255,.4);background:rgba(255,255,255,.1);border-radius:999px;padding:11px 18px;min-height:44px}'
        + '#lucid-diag button.d-main{background:linear-gradient(135deg,#4A00E0,#8E2DE2);border-color:transparent}'
        + '#lucid-diag button:disabled{opacity:.4}'
        + '#lucid-diag .d-cur{border:1px solid #3b2470;border-radius:16px;padding:14px;margin:12px 0;background:rgba(142,45,226,.12)}'
        + '#lucid-diag .d-live{margin-top:8px;font-size:15px;color:#64d2ff}'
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
        panel.appendChild(el('p', 'd-sub', 'Przeprowadze Cie krok po kroku. Wynik kazdego kroku od razu idzie na serwer. Tresc wpisow nie jest wysylana.'));
        var sum = el('div', 'd-sum');
        var sendLine = el('div', 'd-sub');
        var cur = el('div', 'd-cur');
        var list = el('div');
        var row = el('div', 'd-row');
        var bCopy = el('button', null, 'Kopiuj raport');
        var bResend = el('button', null, 'Wyslij ponownie');
        var bClose = el('button', null, 'Zamknij');
        [bCopy, bResend, bClose].forEach(function (b) { b.type = 'button'; row.appendChild(b); });
        bCopy.disabled = true;
        bResend.disabled = true;
        [sum, cur, list, sendLine, row].forEach(function (n) { panel.appendChild(n); });
        document.body.appendChild(panel);
        var prevOverflow = document.documentElement.style.overflow;
        document.documentElement.style.overflow = 'hidden';

        var report = {
            app: 'lucid', version: 2, id: randomId(), startedAt: new Date().toISOString(),
            page: location.href, steps: [], errors: errors.slice(-30)
        };
        var ctx = {};
        var idx = 0;
        var closed = false;
        var sendChain = Promise.resolve();

        function renderList() {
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

        // One POST at a time, in order; the line shows the state of the latest one.
        function sendNow() {
            report.errors = errors.slice(-30);
            report.summary = summarize(report);
            var snapshot = JSON.parse(JSON.stringify(report));
            sendLine.textContent = 'Wysylam wynik na serwer...';
            sendChain = sendChain.then(function () { return send(snapshot); }).then(function (r) {
                sendLine.textContent = 'Wynik wyslany na serwer (' + report.id + ', plik ' + r.file + ').';
            }, function (e) {
                sendLine.textContent = 'NIE wyslano na serwer: ' + msg(e) + '. Uzyj "Kopiuj raport" i wklej do rozmowy.';
            });
            return sendChain;
        }

        function showStep() {
            if (closed) return;
            cur.textContent = '';
            if (idx >= STEPS.length) {
                report.finishedAt = new Date().toISOString();
                cur.appendChild(el('h2', null, 'Koniec diagnostyki'));
                cur.appendChild(el('p', 'd-sub', 'Wszystkie wyniki sa na serwerze. Mozesz tez skopiowac raport.'));
                sendNow();
                return;
            }
            var step = STEPS[idx];
            cur.appendChild(el('div', 'd-sub', 'Krok ' + (idx + 1) + ' z ' + STEPS.length));
            cur.appendChild(el('h2', null, step.title));
            if (step.text) cur.appendChild(el('p', null, step.text));
            var live = el('div', 'd-live');
            cur.appendChild(live);
            var btns = el('div', 'd-row');
            var bGo = el('button', 'd-main', step.button || 'Dalej');
            bGo.type = 'button';
            btns.appendChild(bGo);
            var bSkip = null;
            if (!step.auto) {
                bSkip = el('button', null, 'Pomin');
                bSkip.type = 'button';
                btns.appendChild(bSkip);
            }
            cur.appendChild(btns);

            var entry = null;
            function finish(status, detail, data, t0) {
                entry.status = status;
                entry.detail = detail == null ? '' : String(detail);
                if (data) entry.data = data;
                entry.ms = Math.round(performance.now() - t0);
                renderList();
                idx++;
                sendNow();
                bCopy.disabled = false;
                bResend.disabled = false;
                // Move on right away; the POST continues in the background.
                setTimeout(showStep, 300);
            }
            function go() {
                bGo.disabled = true;
                if (bSkip) bSkip.disabled = true;
                var t0 = performance.now();
                entry = { name: step.title, status: 'run', detail: '', ms: 0 };
                report.steps.push(entry);
                renderList();
                resetStall();
                var h = { note: function (t) { live.textContent = t; } };
                var res;
                try { res = Promise.resolve(step.run(ctx, h)); } catch (e) { res = Promise.reject(e); }
                withTimeout(res, 330000, step.title).then(function (r) {
                    r = r || {};
                    finish(r.status || 'ok', r.detail, r.data, t0);
                }, function (e) {
                    finish('fail', msg(e), null, t0);
                });
            }
            bGo.addEventListener('click', go);
            if (bSkip) bSkip.addEventListener('click', function () {
                entry = { name: step.title, status: 'skip', detail: 'pominiete przez uzytkownika', ms: 0 };
                report.steps.push(entry);
                renderList();
                idx++;
                sendNow();
                showStep();
            });
            if (step.auto) go();
        }

        bResend.addEventListener('click', sendNow);
        bCopy.addEventListener('click', function () {
            var text = JSON.stringify(report, null, 2);
            var ok = function () { bCopy.textContent = 'Skopiowano'; };
            var fallback = function () {
                var ta = el('textarea');
                ta.value = text;
                ta.style.cssText = 'position:fixed;left:0;top:0;width:100%;height:40%;z-index:1;background:#111;color:#fff';
                panel.appendChild(ta);
                ta.focus();
                ta.select();
                try { document.execCommand('copy'); ok(); } catch (e) { bCopy.textContent = 'Zaznacz tekst i skopiuj recznie'; }
            };
            if (navigator.clipboard && navigator.clipboard.writeText) navigator.clipboard.writeText(text).then(ok, fallback);
            else fallback();
        });
        bClose.addEventListener('click', function () {
            closed = true;
            stopWorker();
            deleteTestDb();
            document.documentElement.style.overflow = prevOverflow;
            if (panel.parentNode) panel.parentNode.removeChild(panel);
        });

        renderList();
        showStep();
    }

    window.lucidDiag = { open: openPanel };

    function autoOpen() {
        if (/[?&]diag=1(&|$)/.test(location.search)) openPanel();
    }
    if (document.body) autoOpen();
    else document.addEventListener('DOMContentLoaded', autoOpen);
})();
