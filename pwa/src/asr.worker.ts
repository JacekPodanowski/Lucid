// Speech-to-text worker: the same NeMo FastConformer transducer as the Android app (see nemo.ts),
// run with onnxruntime-web (WASM). The model files are downloaded once and kept in the Cache API.
import * as ort from 'onnxruntime-web/wasm';
// The package "exports" hide dist/, so the wasm file is imported by path. The bundled entry has the loader inside.
import wasmUrl from '../node_modules/onnxruntime-web/dist/ort-wasm-simd-threaded.wasm?url';
import { NemoRecognizer } from './nemo';

// Files live on the `models` branch of the public repo (raw.githubusercontent.com sends CORS `*`).
// GitHub rejects files over 100 MB, so the 131 MB encoder is stored in parts listed in manifest.json.
const MODEL_BASE = 'https://raw.githubusercontent.com/JacekPodanowski/Lucid-releases/models/nemo';
const CACHE = 'lucid-model-nemo-v1';

ort.env.wasm.numThreads = 1; // no cross-origin isolation on this host, so no SharedArrayBuffer
ort.env.wasm.wasmPaths = { wasm: wasmUrl };

type In =
  | { type: 'load'; model: string; device: 'wasm' | 'webgpu' }
  | { type: 'transcribe'; id: number; audio: Float32Array };

interface Manifest { files: { name: string; parts: { file: string; bytes: number }[] }[] }

let rec: NemoRecognizer | null = null;

const post = (m: unknown) => (self as unknown as Worker).postMessage(m);

async function fetchBytes(url: string, onBytes: (n: number) => void): Promise<Uint8Array> {
  const r = await fetch(url);
  if (!r.ok || !r.body) throw new Error(`Pobieranie nie powiodło się (${r.status}): ${url.split('/').pop()}`);
  const chunks: Uint8Array[] = [];
  let n = 0;
  const reader = r.body.getReader();
  for (;;) {
    const { done, value } = await reader.read();
    if (done) break;
    chunks.push(value);
    n += value.length;
    onBytes(value.length);
  }
  const out = new Uint8Array(n);
  let o = 0;
  for (const c of chunks) { out.set(c, o); o += c.length; }
  return out;
}

async function loadModel() {
  const cache = await caches.open(CACHE);
  const key = (name: string) => new Request(`/__model/nemo/${name}`);

  // Every file the cache already has needs no download and no manifest.
  const names = ['tokens.txt', 'decoder.int8.onnx', 'joiner.int8.onnx', 'encoder.int8.onnx'];
  const cached = await Promise.all(names.map((n) => cache.match(key(n))));
  let manifest: Manifest | null = null;
  const get = async (name: string): Promise<Uint8Array> => {
    const i = names.indexOf(name);
    const hit = cached[i];
    if (hit) return new Uint8Array(await hit.arrayBuffer());
    if (!manifest) {
      const r = await fetch(`${MODEL_BASE}/manifest.json`, { cache: 'no-cache' });
      if (!r.ok) throw new Error(`Brak listy plików modelu (${r.status})`);
      manifest = (await r.json()) as Manifest;
    }
    const f = manifest.files.find((x) => x.name === name);
    if (!f) throw new Error(`Brak pliku modelu: ${name}`);
    const total = manifest.files.reduce((a, x) => a + x.parts.reduce((b, p) => b + p.bytes, 0), 0);
    const bufs: Uint8Array[] = [];
    for (const p of f.parts) {
      bufs.push(await fetchBytes(`${MODEL_BASE}/${p.file}`, (n) => {
        loadedBytes += n;
        post({ type: 'progress', p: { status: 'progress', file: 'all', loaded: loadedBytes, total } });
      }));
    }
    const out = new Uint8Array(bufs.reduce((a, b) => a + b.length, 0));
    let o = 0;
    for (const b of bufs) { out.set(b, o); o += b.length; }
    await cache.put(key(name), new Response(out));
    return out;
  };
  let loadedBytes = 0;

  const tokens = new TextDecoder().decode(await get('tokens.txt'));
  const opts: ort.InferenceSession.SessionOptions = { executionProviders: ['wasm'], graphOptimizationLevel: 'all' };
  const dec = await ort.InferenceSession.create(await get('decoder.int8.onnx'), opts);
  const joi = await ort.InferenceSession.create(await get('joiner.int8.onnx'), opts);
  const enc = await ort.InferenceSession.create(await get('encoder.int8.onnx'), opts);
  rec = new NemoRecognizer(ort, enc, dec, joi, NemoRecognizer.parseTokens(tokens));
}

self.onmessage = async (e: MessageEvent<In>) => {
  const msg = e.data;
  try {
    if (msg.type === 'load') {
      if (rec) { post({ type: 'loaded', ms: 0 }); return; }
      const t0 = performance.now();
      await loadModel();
      post({ type: 'loaded', ms: performance.now() - t0 });
    } else if (msg.type === 'transcribe') {
      if (!rec) throw new Error('Model nie jest załadowany');
      const t0 = performance.now();
      const text = await rec.transcribe(msg.audio);
      post({ type: 'done', id: msg.id, text, ms: performance.now() - t0 });
    }
  } catch (err) {
    post({ type: 'error', id: (msg as { id?: number }).id, error: String((err as Error)?.message ?? err) });
  }
};
