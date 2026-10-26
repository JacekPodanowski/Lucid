// Speech-to-text worker: Whisper through transformers.js (onnxruntime-web, WASM/WebGPU).
// The model is fetched once and kept in the browser Cache API by the library.
import { pipeline, env } from '@huggingface/transformers';

env.allowLocalModels = false;

type In =
  | { type: 'load'; model: string; device: 'wasm' | 'webgpu' }
  | { type: 'transcribe'; id: number; audio: Float32Array };

let asr: any = null;
let loadedKey = '';

const post = (m: unknown) => (self as unknown as Worker).postMessage(m);

self.onmessage = async (e: MessageEvent<In>) => {
  const msg = e.data;
  try {
    if (msg.type === 'load') {
      const key = `${msg.model}|${msg.device}`;
      if (asr && loadedKey === key) { post({ type: 'loaded', ms: 0 }); return; }
      asr = null;
      const t0 = performance.now();
      asr = await pipeline('automatic-speech-recognition', msg.model, {
        device: msg.device,
        progress_callback: (p: any) => post({ type: 'progress', p }),
      });
      loadedKey = key;
      post({ type: 'loaded', ms: performance.now() - t0 });
    } else if (msg.type === 'transcribe') {
      if (!asr) throw new Error('Model nie jest załadowany');
      const t0 = performance.now();
      const out = await asr(msg.audio, { language: 'polish', task: 'transcribe', chunk_length_s: 30, stride_length_s: 5, no_repeat_ngram_size: 6, repetition_penalty: 1.1 });
      const text = Array.isArray(out) ? out.map((o: any) => o.text).join(' ') : out.text;
      post({ type: 'done', id: msg.id, text, ms: performance.now() - t0 });
    }
  } catch (err) {
    post({ type: 'error', id: (msg as any).id, error: String((err as Error)?.message ?? err) });
  }
};
