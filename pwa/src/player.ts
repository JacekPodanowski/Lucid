import { useEffect, useState } from 'react';
import { db } from './db';

// One shared audio element for the whole app, like the Android journal's shared player: starting another
// card stops the current one. Only the playing card follows the position.
type Meta = { id: number | null; playing: boolean; loading: boolean; failed: boolean };
let meta: Meta = { id: null, playing: false, loading: false, failed: false };
let pos = 0;
let url: string | null = null;
const audio = typeof Audio !== 'undefined' ? new Audio() : (null as unknown as HTMLAudioElement);
const metaSubs = new Set<() => void>();
const posSubs = new Set<() => void>();
const setMeta = (p: Partial<Meta>) => { meta = { ...meta, ...p }; metaSubs.forEach((f) => f()); };

if (audio) {
  audio.preload = 'metadata';
  audio.addEventListener('timeupdate', () => { pos = audio.currentTime * 1000; posSubs.forEach((f) => f()); });
  audio.addEventListener('play', () => setMeta({ playing: true, loading: false }));
  audio.addEventListener('pause', () => setMeta({ playing: false }));
  audio.addEventListener('ended', () => { pos = 0; posSubs.forEach((f) => f()); setMeta({ playing: false }); });
  audio.addEventListener('error', () => setMeta({ playing: false, loading: false, failed: true }));
}

export async function togglePlay(id: number, fileName: string) {
  if (meta.id === id && !meta.failed) {
    if (audio.paused) void audio.play().catch(() => {}); else audio.pause();
    return;
  }
  audio.pause();
  if (url) URL.revokeObjectURL(url);
  url = null; pos = 0;
  setMeta({ id, playing: false, loading: true, failed: false });
  const a = await db.audio.get(fileName);
  if (meta.id !== id) return;
  if (!a) { setMeta({ loading: false, failed: true }); return; }
  url = URL.createObjectURL(a.blob);
  audio.src = url;
  try { await audio.play(); } catch { setMeta({ loading: false, failed: true }); }
}

/** Seek to a point of the entry; if it is not the loaded one yet, load it and start there. */
export async function seek(id: number, fraction: number, durationMs: number, fileName: string) {
  if (meta.id !== id || meta.failed) await togglePlay(id, fileName);
  if (meta.id === id && !meta.failed) audio.currentTime = (fraction * durationMs) / 1000;
}

export function stopPlayer() { if (audio) audio.pause(); }

/** Playback state of one entry; the position only re-renders the card that is playing. */
export function usePlayback(id: number | undefined) {
  const [, tick] = useState(0);
  useEffect(() => {
    const f = () => tick((n) => n + 1);
    metaSubs.add(f);
    return () => { metaSubs.delete(f); };
  }, []);
  const active = id != null && meta.id === id;
  useEffect(() => {
    if (!active) return;
    const f = () => tick((n) => n + 1);
    posSubs.add(f);
    return () => { posSubs.delete(f); };
  }, [active]);
  return { active, playing: active && meta.playing, loading: active && meta.loading, failed: active && meta.failed, pos: active ? pos : 0 };
}
