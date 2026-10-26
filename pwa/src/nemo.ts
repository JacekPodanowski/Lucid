// NeMo FastConformer transducer (the same model the Android app runs through sherpa-onnx):
// log-mel features, encoder, greedy RNNT decode. Pure functions plus a recognizer that takes an ort namespace,
// so the worker (onnxruntime-web) and a Node check (onnxruntime-node) share one implementation.

const N_FFT = 512;
const WIN = 400;
const HOP = 160;
const N_MEL = 80;
const PREEMPH = 0.97;
const PRED_HIDDEN = 640;
const BLANK = 2560;
const MAX_SYMBOLS_PER_FRAME = 10;

export const SAMPLE_RATE = 16000;

// ── features ────────────────────────────────────────────────────────────────

const hz2mel = (f: number) => {
  const fsp = 200 / 3, minlog = 1000, mlr = Math.log(6.4) / 27;
  return f >= minlog ? minlog / fsp + Math.log(f / minlog) / mlr : f / fsp;
};
const mel2hz = (m: number) => {
  const fsp = 200 / 3, minlogm = 1000 / fsp, mlr = Math.log(6.4) / 27;
  return m >= minlogm ? 1000 * Math.exp(mlr * (m - minlogm)) : m * fsp;
};

let bank: Float32Array[] | null = null;
let window_: Float32Array | null = null;
let twiddle: { cos: Float64Array; sin: Float64Array } | null = null;

function tables() {
  if (!bank) {
    const nb = N_FFT / 2 + 1;
    bank = Array.from({ length: N_MEL }, () => new Float32Array(nb));
    const pts = Array.from({ length: N_MEL + 2 }, (_, i) => mel2hz(hz2mel(0) + ((hz2mel(8000) - hz2mel(0)) * i) / (N_MEL + 1)));
    for (let m = 0; m < N_MEL; m++) {
      const enorm = 2 / (pts[m + 2] - pts[m]);
      for (let k = 0; k < nb; k++) {
        const f = (k * SAMPLE_RATE) / N_FFT;
        const lo = (f - pts[m]) / (pts[m + 1] - pts[m]);
        const hi = (pts[m + 2] - f) / (pts[m + 2] - pts[m + 1]);
        bank[m][k] = Math.max(0, Math.min(lo, hi)) * enorm;
      }
    }
    window_ = new Float32Array(WIN);
    for (let i = 0; i < WIN; i++) window_[i] = 0.5 - 0.5 * Math.cos((2 * Math.PI * i) / (WIN - 1));
    twiddle = { cos: new Float64Array(N_FFT / 2), sin: new Float64Array(N_FFT / 2) };
    for (let i = 0; i < N_FFT / 2; i++) {
      twiddle.cos[i] = Math.cos((-2 * Math.PI * i) / N_FFT);
      twiddle.sin[i] = Math.sin((-2 * Math.PI * i) / N_FFT);
    }
  }
  return { bank: bank!, win: window_!, tw: twiddle! };
}

/** In-place radix-2 FFT of size N_FFT. */
function fft(re: Float64Array, im: Float64Array, tw: { cos: Float64Array; sin: Float64Array }) {
  const n = N_FFT;
  for (let i = 1, j = 0; i < n; i++) {
    let bit = n >> 1;
    for (; j & bit; bit >>= 1) j ^= bit;
    j ^= bit;
    if (i < j) { const a = re[i]; re[i] = re[j]; re[j] = a; const b = im[i]; im[i] = im[j]; im[j] = b; }
  }
  for (let len = 2; len <= n; len <<= 1) {
    const half = len >> 1, step = n / len;
    for (let i = 0; i < n; i += len) {
      for (let k = 0; k < half; k++) {
        const wr = tw.cos[k * step], wi = tw.sin[k * step];
        const a = i + k, b = a + half;
        const vr = re[b] * wr - im[b] * wi, vi = re[b] * wi + im[b] * wr;
        re[b] = re[a] - vr; im[b] = im[a] - vi;
        re[a] += vr; im[a] += vi;
      }
    }
  }
}

/** 16 kHz mono samples -> [80, T] per-feature normalised log-mel, row-major (NeMo "per_feature"). */
export function logMel(x0: Float32Array): { data: Float32Array; frames: number } {
  const { bank: fb, win, tw } = tables();
  const L = x0.length;
  const x = new Float32Array(L);
  x[0] = x0[0];
  for (let i = 1; i < L; i++) x[i] = x0[i] - PREEMPH * x0[i - 1];

  const pad = N_FFT / 2;
  const padded = new Float32Array(L + 2 * pad);
  for (let i = 0; i < padded.length; i++) {
    let j = i - pad;
    if (j < 0) j = -j;
    if (j >= L) j = 2 * (L - 1) - j;
    padded[i] = x[Math.max(0, Math.min(L - 1, j))];
  }

  const T = 1 + Math.floor(L / HOP);
  const nb = N_FFT / 2 + 1;
  const out = new Float32Array(N_MEL * T);
  const re = new Float64Array(N_FFT), im = new Float64Array(N_FFT), pw = new Float32Array(nb);
  const off = (N_FFT - WIN) / 2;
  for (let t = 0; t < T; t++) {
    re.fill(0); im.fill(0);
    for (let i = 0; i < WIN; i++) re[off + i] = padded[t * HOP + off + i] * win[i];
    fft(re, im, tw);
    for (let k = 0; k < nb; k++) pw[k] = re[k] * re[k] + im[k] * im[k];
    for (let m = 0; m < N_MEL; m++) {
      let s = 0;
      const w = fb[m];
      for (let k = 0; k < nb; k++) s += w[k] * pw[k];
      out[m * T + t] = Math.log(s + 2 ** -24);
    }
  }
  for (let m = 0; m < N_MEL; m++) {
    let mean = 0;
    for (let t = 0; t < T; t++) mean += out[m * T + t];
    mean /= T;
    let v = 0;
    for (let t = 0; t < T; t++) v += (out[m * T + t] - mean) ** 2;
    const sd = Math.sqrt(v / Math.max(1, T - 1)) + 1e-5;
    for (let t = 0; t < T; t++) out[m * T + t] = (out[m * T + t] - mean) / sd;
  }
  return { data: out, frames: T };
}

// ── splitting long audio ────────────────────────────────────────────────────

/**
 * Cuts a long recording into pieces of at most `maxSec`, at the quietest 0.2 s window in the last
 * 6 s of each piece, so words are rarely cut. The encoder's attention grows with the square of the length.
 */
export function splitAudio(samples: Float32Array, maxSec = 30): Float32Array[] {
  const max = maxSec * SAMPLE_RATE;
  if (samples.length <= max) return [samples];
  const parts: Float32Array[] = [];
  const win = Math.floor(0.2 * SAMPLE_RATE);
  let start = 0;
  while (samples.length - start > max) {
    let cut = start + max;
    let best = Infinity;
    for (let p = start + max - 6 * SAMPLE_RATE; p <= start + max - win; p += win / 2) {
      let e = 0;
      for (let i = 0; i < win; i++) e += samples[p + i] * samples[p + i];
      if (e < best) { best = e; cut = p + win / 2; }
    }
    parts.push(samples.subarray(start, cut));
    start = cut;
  }
  parts.push(samples.subarray(start));
  return parts.filter((p) => p.length > 0.1 * SAMPLE_RATE);
}

// ── recognizer ──────────────────────────────────────────────────────────────

/* eslint-disable @typescript-eslint/no-explicit-any */
export class NemoRecognizer {
  constructor(
    private ort: any,
    private enc: any,
    private dec: any,
    private joi: any,
    private vocab: string[],
  ) {}

  static parseTokens(text: string): string[] {
    const vocab: string[] = [];
    for (const line of text.split('\n')) {
      if (!line) continue;
      const i = line.lastIndexOf(' ');
      vocab[+line.slice(i + 1)] = line.slice(0, i);
    }
    return vocab;
  }

  async transcribe(samples: Float32Array): Promise<string> {
    const texts: string[] = [];
    for (const part of splitAudio(samples)) {
      const t = await this.transcribePiece(part);
      if (t) texts.push(t);
    }
    return texts.join(' ');
  }

  private async transcribePiece(samples: Float32Array): Promise<string> {
    const { ort } = this;
    if (samples.length < 0.1 * SAMPLE_RATE) return '';
    const { data, frames } = logMel(samples);
    const eo = await this.enc.run({
      audio_signal: new ort.Tensor('float32', data, [1, N_MEL, frames]),
      length: new ort.Tensor('int64', BigInt64Array.from([BigInt(frames)]), [1]),
    });
    const [, D, TE] = eo.outputs.dims as number[];
    const E = eo.outputs.data as Float32Array;
    const len = Number(eo.encoded_lengths.data[0]);

    let s1 = new Float32Array(PRED_HIDDEN), s2 = new Float32Array(PRED_HIDDEN);
    const step = async (tok: number) => {
      const o = await this.dec.run({
        targets: new ort.Tensor('int32', Int32Array.from([tok]), [1, 1]),
        target_length: new ort.Tensor('int32', Int32Array.from([1]), [1]),
        'states.1': new ort.Tensor('float32', s1, [1, 1, PRED_HIDDEN]),
        'onnx::LSTM_3': new ort.Tensor('float32', s2, [1, 1, PRED_HIDDEN]),
      });
      return { out: o.outputs, s1: new Float32Array(o.states.data), s2: new Float32Array(o['74'].data) };
    };

    const ids: number[] = [];
    let d = await step(BLANK);
    const e = new Float32Array(D);
    for (let t = 0; t < len; t++) {
      for (let i = 0; i < D; i++) e[i] = E[i * TE + t];
      for (let sym = 0; sym < MAX_SYMBOLS_PER_FRAME; sym++) {
        const j = await this.joi.run({
          encoder_outputs: new ort.Tensor('float32', e, [1, D, 1]),
          decoder_outputs: d.out,
        });
        const lg = j.outputs.data as Float32Array;
        let best = 0;
        for (let k = 1; k < lg.length; k++) if (lg[k] > lg[best]) best = k;
        if (best === BLANK) break;
        ids.push(best);
        s1 = d.s1; s2 = d.s2;
        d = await step(best);
      }
    }
    return ids.map((i) => this.vocab[i] ?? '').join('').replace(/▁/g, ' ').trim();
  }
}
