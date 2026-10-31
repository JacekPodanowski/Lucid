import type { Command } from './db';



/** Search folding: lower case + Polish letters to ASCII (port of search_fold.dart). */

const FOLD: Record<string, string> = { ą: 'a', ć: 'c', ę: 'e', ł: 'l', ń: 'n', ó: 'o', ś: 's', ź: 'z', ż: 'z' };

export const fold = (s: string) => s.toLowerCase().replace(/[ąćęłńóśźż]/g, (c) => FOLD[c] ?? c);



/** Text commands (port of text_commands.dart): trigger phrases -> replacement, `\n` and `\t` are escapes. */

export function applyTextCommands(text: string, commands: Command[]): string {

  let out = text;

  for (const c of commands) {

    if (!c.isEnabled) continue;

    let phrases: string[] = [];

    try {

      const raw = JSON.parse(c.inputs);

      if (Array.isArray(raw)) phrases = raw.filter((p) => typeof p === 'string' && p);

    } catch {

      continue;

    }

    if (!phrases.length) continue;

    phrases.sort((a, b) => b.length - a.length);

    const re = new RegExp(phrases.map((p) => p.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')).join('|'), c.isCaseSensitive ? 'g' : 'gi');

    const rep = c.output.replace(/\\n/g, '\n').replace(/\\t/g, '\t');

    out = out.replace(re, () => rep);

  }

  if (out.includes('\n')) out = out.replace(/ +\n/g, '\n').replace(/\n +/g, '\n');

  return out.trim();

}



/** Moon events (port of moon_phase.dart): a lunar day runs 12:00 to 12:00. */

export type MoonEvent = 'none' | 'newMoon' | 'firstQuarter' | 'fullMoon' | 'lastQuarter';

const REF_NEW_MOON = Date.UTC(2024, 0, 11, 11, 57);

const SYNODIC = 29.53058867;

const PHASES: [MoonEvent, number][] = [['newMoon', 0], ['firstQuarter', 0.25], ['fullMoon', 0.5], ['lastQuarter', 0.75]];



export function moonEvent(y: number, m: number, d: number): MoonEvent {

  const start = new Date(y, m, d, 12, 0).getTime();

  const end = start + 86400000;

  const cycle = Math.round((start - REF_NEW_MOON) / 86400000 / SYNODIC);

  for (const [ev, frac] of PHASES) {

    for (let off = -1; off <= 1; off++) {

      const t = REF_NEW_MOON + Math.round((cycle + off + frac) * SYNODIC * 86400000);

      if (t >= start && t < end) return ev;

    }

  }

  return 'none';

}

export const MOON_ICON: Record<MoonEvent, string> = { none: '', newMoon: '●', firstQuarter: '◐', fullMoon: '○', lastQuarter: '◑' };

export const MOON_LABEL: Record<MoonEvent, string> = { none: '', newMoon: 'Nów', firstQuarter: 'I kwadra', fullMoon: 'Pełnia', lastQuarter: 'III kwadra' };



export const MONTHS = ['styczeń', 'luty', 'marzec', 'kwiecień', 'maj', 'czerwiec', 'lipiec', 'sierpień', 'wrzesień', 'październik', 'listopad', 'grudzień'];

export const WEEKDAYS = ['niedziela', 'poniedziałek', 'wtorek', 'środa', 'czwartek', 'piątek', 'sobota'];



export const dayKey = (t: number) => {

  const d = new Date(t);

  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;

};

export const fmtTime = (t: number) => new Date(t).toLocaleTimeString('pl-PL', { hour: '2-digit', minute: '2-digit' });

export const fmtDayLong = (t: number) => {

  const d = new Date(t);

  return `${WEEKDAYS[d.getDay()]}, ${d.getDate()} ${MONTHS[d.getMonth()]} ${d.getFullYear()}`;

};

const MONTHS_GEN = ['stycznia', 'lutego', 'marca', 'kwietnia', 'maja', 'czerwca', 'lipca', 'sierpnia', 'września', 'października', 'listopada', 'grudnia'];
/** Day header as on Android: "DZISIAJ", "WCZORAJ", "PIĄTEK, 16 PAŹDZIERNIKA" (+ year when not the current one). */
export const fmtDayLabel = (t: number) => {
  const d = new Date(t);
  const now = new Date();
  const k = dayKey(t);
  if (k === dayKey(now.getTime())) return 'DZISIAJ';
  if (k === dayKey(new Date(now.getFullYear(), now.getMonth(), now.getDate() - 1).getTime())) return 'WCZORAJ';
  const s = `${WEEKDAYS[d.getDay()]}, ${d.getDate()} ${MONTHS_GEN[d.getMonth()]}${d.getFullYear() === now.getFullYear() ? '' : ' ' + d.getFullYear()}`;
  return s.toUpperCase();
};
export const fmtDur = (ms: number) => {

  const s = Math.round(ms / 1000);

  return `${Math.floor(s / 60)}:${String(s % 60).padStart(2, '0')}`;

};



/** 100 peaks 0..255 (mean absolute sample per bucket, normalised). */

export function computePeaks(samples: Float32Array, buckets = 100): Uint8Array {

  const out = new Float32Array(buckets);

  const size = Math.max(1, Math.floor(samples.length / buckets));

  let max = 1e-6;

  for (let b = 0; b < buckets; b++) {

    let sum = 0;

    const from = b * size;

    const to = Math.min(samples.length, from + size);

    for (let i = from; i < to; i++) sum += Math.abs(samples[i]);

    out[b] = to > from ? sum / (to - from) : 0;

    if (out[b] > max) max = out[b];

  }

  return Uint8Array.from(out, (v) => Math.round((v / max) * 255));

}



/** A speech model can loop on silence or noise ("że to jest to, że to jest to, ..."): cut a phrase repeated more than 3 times in a row. */

export function cutRepeats(text: string): string {

  const w = text.split(/(\s+)/);

  const words = w.filter((x) => x.trim());

  for (let n = 1; n <= 8; n++) {

    for (let i = 0; i + n * 4 <= words.length; i++) {

      let reps = 1;

      while (i + (reps + 1) * n <= words.length && words.slice(i, i + n).join(' ') === words.slice(i + reps * n, i + (reps + 1) * n).join(' ')) reps++;

      if (reps > 3) return cutRepeats([...words.slice(0, i + n), ...words.slice(i + reps * n)].join(' '));

    }

  }

  return text;

}

