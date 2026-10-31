import { useEffect, useRef, useState } from 'react';
import { asrInstalled, enqueue, setRecording } from './asr';
import { pickMime, toMono16k } from './audio';
import { db } from './db';
import { computePeaks } from './logic';
import { Icon } from './Icons';

const clock = (ms: number) => { const s = Math.floor(ms / 1000); return `${String(Math.floor(s / 60)).padStart(2, '0')}:${String(s % 60).padStart(2, '0')}`; };

/** Full-screen recorder. Saves the audio + an entry, then queues it for transcription when a model is installed. */
export function Recorder({ onClose, onSaved }: { onClose: () => void; onSaved: (id: number) => void }) {
  const [phase, setPhase] = useState<'ready' | 'rec' | 'saving' | 'error'>('ready');
  const [ms, setMs] = useState(0);
  const [err, setErr] = useState('');
  const [levels, setLevels] = useState<number[]>(() => Array(32).fill(0));
  const mr = useRef<MediaRecorder | null>(null);
  const chunks = useRef<Blob[]>([]);
  const t0 = useRef(0);
  const stream = useRef<MediaStream | null>(null);
  const raf = useRef(0);
  const lock = useRef<{ release: () => Promise<void> } | null>(null);
  const ctx = useRef<AudioContext | null>(null);
  const cancelled = useRef(false);

  const cleanup = () => {
    cancelAnimationFrame(raf.current);
    stream.current?.getTracks().forEach((t) => t.stop());
    ctx.current?.close().catch(() => {});
    lock.current?.release().catch(() => {});
    setRecording(false);
  };
  useEffect(() => () => { cleanup(); }, []);

  const start = async () => {
    try {
      const s = await navigator.mediaDevices.getUserMedia({ audio: true });
      stream.current = s;
      const mime = pickMime();
      const rec = new MediaRecorder(s, mime ? { mimeType: mime } : undefined);
      chunks.current = [];
      rec.ondataavailable = (e) => e.data.size && chunks.current.push(e.data);
      rec.onstop = () => { if (!cancelled.current) void save(rec.mimeType); };
      rec.start(1000);
      mr.current = rec;
      t0.current = Date.now();
      setRecording(true);
      setPhase('rec');
      try { lock.current = await (navigator as any).wakeLock?.request('screen'); } catch { /* optional */ }

      const AC = window.AudioContext ?? (window as any).webkitAudioContext;
      const c = new AC();
      ctx.current = c;
      const an = c.createAnalyser();
      an.fftSize = 256;
      c.createMediaStreamSource(s).connect(an);
      const buf = new Uint8Array(an.frequencyBinCount);
      const tick = () => {
        an.getByteTimeDomainData(buf);
        let peak = 0;
        for (const v of buf) peak = Math.max(peak, Math.abs(v - 128));
        setLevels((l) => [...l.slice(1), Math.min(1, peak / 90)]);
        setMs(Date.now() - t0.current);
        raf.current = requestAnimationFrame(tick);
      };
      tick();
    } catch (e) {
      setErr(`Brak dostępu do mikrofonu: ${(e as Error).message}`);
      setPhase('error');
    }
  };

  const stop = () => {
    setPhase('saving');
    cleanup();
    mr.current?.stop();
  };

  const save = async (mime: string) => {
    try {
      const blob = new Blob(chunks.current, { type: mime });
      if (!blob.size) throw new Error('Telefon nie nagrał dźwięku (plik jest pusty). Zrestartuj iPhone\'a i spróbuj jeszcze raz.');
      const now = Date.now();
      const ext = mime.includes('mp4') ? 'm4a' : mime.includes('webm') ? 'webm' : 'm4a';
      const fileName = `lucid_${now}.${ext}`;
      await db.audio.put({ fileName, blob });
      const id = (await db.entries.add({
        title: '', text: '', audioFileName: fileName, durationMs: Math.max(0, now - (t0.current || now)), createdAt: t0.current || now,
        categoryId: null, peaks: null, transcriptState: 'none', transcriptError: null,
        isFavorite: false, isEdited: false, audioMissing: false,
      })) as number;
      // The recording is already safe. Exact length and waveform are nice to have: if decoding fails or hangs
      // (iOS decodeAudioData can), the entry keeps the timer length and no waveform instead of the dream being lost.
      try {
        const { samples, seconds } = await Promise.race([
          toMono16k(blob),
          new Promise<never>((_, rej) => setTimeout(() => rej(new Error('decode timeout')), 20000)),
        ]);
        await db.entries.update(id, { durationMs: Math.round(seconds * 1000), peaks: computePeaks(samples) });
      } catch { /* keep the timer length, no waveform */ }
      if (asrInstalled()) void enqueue(id);
      onSaved(id);
    } catch (e) {
      setErr(`Nie udało się zapisać nagrania: ${(e as Error).message}`);
      setPhase('error');
    }
  };

  const cancel = () => {
    cancelled.current = true;
    cleanup();
    try { mr.current?.state !== 'inactive' && mr.current?.stop(); } catch { /* already stopped */ }
    onClose();
  };

  return (
    <div className="overlay recorder">
      <button className="icon-btn close" onClick={cancel} aria-label="Wstecz"><Icon n="back" size={20} /></button>
      <div className="rec-center">
        <div className="status">{phase === 'rec' ? 'SŁUCHAM...' : phase === 'saving' ? 'ZAPISUJĘ...' : 'GOTOWY'}</div>
        <div className="timer">{clock(ms)}</div>
        <div className="wave">{levels.map((l, i) => <i key={i} style={{ height: `${6 + l * 94}%` }} />)}</div>
        {phase === 'ready' && <p className="sub">Dotknij i mów. Nagranie zostaje na tym telefonie.</p>}
        {phase === 'saving' && <p className="sub">Zapisuję…</p>}
        {phase === 'error' && <p className="sub err">{err}</p>}
        {phase === 'rec' && <p className="sub">Nie blokuj ekranu podczas nagrywania.</p>}
      </div>
      {phase === 'ready' && <button className="rec-btn" onClick={start} aria-label="Nagrywaj"><Icon n="mic" size={40} /></button>}
      {phase === 'rec' && <button className="rec-btn on" onClick={stop} aria-label="Zakończ"><Icon n="stop" size={40} /></button>}
    </div>
  );
}
