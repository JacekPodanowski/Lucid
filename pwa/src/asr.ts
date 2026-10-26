import { useSyncExternalStore } from 'react';
import { toMono16k } from './audio';
import { db, getKv, setKv } from './db';
import { cutRepeats } from './logic';

// On-device speech-to-text. The worker holds the model; this module owns the settings, the
// download state and the queue. The queue only runs while the app is open (iOS has no background work).

// The same model as the Android app (nemo-fastconformer-transducer-multi-int8), run with onnxruntime-web.
export const MODELS = [
  { id: 'nemo-fastconformer-transducer-multi-int8', label: 'Lucid', hint: 'ok. 107 MB, ten sam model co w aplikacji na Androida' },
];

export interface AsrState {
  model: string;
  device: 'wasm' | 'webgpu';
  status: 'none' | 'downloading' | 'loading' | 'ready' | 'error';
  progress: number | null; // 0..1
  error: string | null;
  running: boolean; // queue is processing
  pending: number; // entries waiting
  current: number | null; // entry id being transcribed
}

let state: AsrState = { model: MODELS[0].id, device: 'wasm', status: 'none', progress: null, error: null, running: false, pending: 0, current: null };
const subs = new Set<() => void>();
const set = (p: Partial<AsrState>) => { state = { ...state, ...p }; subs.forEach((f) => f()); };
export const useAsr = () => useSyncExternalStore((f) => { subs.add(f); return () => subs.delete(f); }, () => state);

let worker: Worker | null = null;
let recording = false;
const jobs = new Map<number, { res: (t: string) => void; rej: (e: Error) => void }>();
let nextJob = 1;
let loadWaiters: { res: () => void; rej: (e: Error) => void }[] = [];
const files = new Map<string, { loaded: number; total: number }>();

function getWorker(): Worker {
  if (worker) return worker;
  const w = new Worker(new URL('./asr.worker.ts', import.meta.url), { type: 'module' });
  w.onmessage = (e) => {
    const m = e.data;
    if (m.type === 'progress') {
      const p = m.p;
      if (p.status === 'progress' && p.file) {
        files.set(p.file, { loaded: p.loaded, total: p.total });
        const t = [...files.values()].reduce((a, f) => a + f.total, 0);
        const l = [...files.values()].reduce((a, f) => a + f.loaded, 0);
        set({ status: 'downloading', progress: t ? l / t : null });
      }
    } else if (m.type === 'loaded') {
      set({ status: 'ready', progress: null, error: null });
      setKv('asrReadyModel', state.model + '|' + state.device);
      loadWaiters.forEach((x) => x.res());
      loadWaiters = [];
    } else if (m.type === 'done') {
      jobs.get(m.id)?.res(m.text);
      jobs.delete(m.id);
    } else if (m.type === 'error') {
      if (m.id && jobs.has(m.id)) { jobs.get(m.id)!.rej(new Error(m.error)); jobs.delete(m.id); }
      else { set({ status: 'error', error: m.error, progress: null }); loadWaiters.forEach((x) => x.rej(new Error(m.error))); loadWaiters = []; }
    }
  };
  worker = w;
  return w;
}

export async function initAsr() {
  // Older builds stored a Whisper id here; anything unknown means the single current model.
  const model = MODELS[0].id;
  const device = 'wasm' as const;
  set({ model, device });
  await refreshPending();
  // The model counts as installed when it was loaded here before; the library re-reads it from its cache.
  if ((await getKv('asrReadyModel', '')) === `${model}|${device}`) set({ status: 'loading' });
  if (state.pending) void runQueue();
}

export async function setAsrModel(model: string, device: 'wasm' | 'webgpu') {
  await setKv('asrModel', model);
  await setKv('asrDevice', device);
  await setKv('asrReadyModel', '');
  worker?.terminate();
  worker = null;
  set({ model, device, status: 'none', progress: null, error: null });
}

export function ensureLoaded(): Promise<void> {
  if (state.status === 'ready') return Promise.resolve();
  files.clear();
  set({ status: state.status === 'loading' ? 'loading' : 'downloading', progress: null, error: null });
  return new Promise((res, rej) => {
    loadWaiters.push({ res, rej });
    if (loadWaiters.length === 1) getWorker().postMessage({ type: 'load', model: state.model, device: state.device });
  });
}

export function setRecording(on: boolean) {
  recording = on;
  if (!on && state.pending) void runQueue();
}

export async function refreshPending() {
  set({ pending: await db.entries.where('queued').equals(1).count() });
}

let queueBusy = false;
export async function runQueue() {
  if (queueBusy || recording) return;
  queueBusy = true;
  set({ running: true });
  try {
    for (;;) {
      if (recording) break;
      const next = (await db.entries.where('queued').equals(1).sortBy('createdAt'))[0];
      if (!next) break;
      set({ current: next.id! });
      try {
        await ensureLoaded();
        const a = next.audioFileName ? await db.audio.get(next.audioFileName) : undefined;
        if (!a) throw new Error('Brak pliku nagrania');
        const { samples } = await toMono16k(a.blob);
        const raw = await transcribe(samples);
        const text = cutRepeats(raw).trim();
        const cur = await db.entries.get(next.id!);
        await db.entries.update(next.id!, { text: cur?.isEdited ? cur.text : text, transcriptState: 'fast', transcriptError: null, queued: 0 });
      } catch (e) {
        await db.entries.update(next.id!, { transcriptState: 'failed', transcriptError: (e as Error).message, queued: 0 });
        if (state.status === 'error') break; // model cannot load: stop the queue instead of failing every entry
      }
      await refreshPending();
    }
  } finally {
    queueBusy = false;
    set({ running: false, current: null });
    await refreshPending();
  }
}

function transcribe(samples: Float32Array): Promise<string> {
  const id = nextJob++;
  return new Promise((res, rej) => {
    jobs.set(id, { res, rej });
    getWorker().postMessage({ type: 'transcribe', id, audio: samples }, [samples.buffer]);
  });
}

/** Queue an entry for transcription (and start the queue). */
export async function enqueue(id: number) {
  await db.entries.update(id, { queued: 1, transcriptError: null });
  await refreshPending();
  void runQueue();
}

/** True when a model was downloaded here before (so saving a recording may queue it without a new download). */
export const asrInstalled = () => state.status === 'ready' || state.status === 'loading';
