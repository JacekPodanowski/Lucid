import { strFromU8, strToU8, unzipSync, zipSync } from 'fflate';
import { db, type Entry, type TranscriptState } from './db';

// Backup = a zip with `lucid-data.json` (same format as the Android app: "lucid-backup" v4)
// and `audio/<file>` next to it. A bare lucid-data.json (Android metadata-only) imports too:
// entries without audio are marked audioMissing.

export const FORMAT = 'lucid-backup';
export const VERSION = 4;

const b64 = (u: Uint8Array) => {
  let s = '';
  for (let i = 0; i < u.length; i += 0x8000) s += String.fromCharCode(...u.subarray(i, i + 0x8000));
  return btoa(s);
};
const unb64 = (s: string) => Uint8Array.from(atob(s), (c) => c.charCodeAt(0));

export async function exportBackup(withAudio = true): Promise<Blob> {
  const cats = await db.categories.toArray();
  const catName = new Map(cats.map((c) => [c.id!, c.name]));
  const entries = await db.entries.orderBy('createdAt').toArray();
  const json = {
    format: FORMAT,
    version: VERSION,
    createdAt: Date.now(),
    categories: cats.map((c) => ({ name: c.name, colorHex: c.colorHex })),
    commands: (await db.commands.toArray()).map(({ title, inputs, output, isEnabled, isCaseSensitive }) => ({ title, inputs, output, isEnabled, isCaseSensitive })),
    entries: entries.map((e) => ({
      title: e.title,
      text: e.text,
      audioFileName: e.audioFileName,
      durationMs: e.durationMs,
      createdAt: e.createdAt,
      category: e.categoryId ? catName.get(e.categoryId) ?? null : null,
      peaks: e.peaks ? b64(e.peaks) : null,
      transcriptState: e.transcriptState,
      transcriptError: e.transcriptError,
      isFavorite: e.isFavorite,
      isEdited: e.isEdited,
      audioMissing: e.audioMissing,
    })),
  };
  const files: Record<string, Uint8Array> = { 'lucid-data.json': strToU8(JSON.stringify(json)) };
  if (withAudio) {
    for (const e of entries) {
      if (!e.audioFileName) continue;
      const a = await db.audio.get(e.audioFileName);
      if (a) files[`audio/${e.audioFileName}`] = new Uint8Array(await a.blob.arrayBuffer());
    }
  }
  // Audio is already compressed: store, don't deflate.
  return new Blob([zipSync(files, { level: 0 }) as BlobPart], { type: 'application/zip' });
}

export interface ImportReport { imported: number; skipped: number; failed: number; audioMissing: number }

export async function importBackup(file: File): Promise<ImportReport> {
  const buf = new Uint8Array(await file.arrayBuffer());
  let jsonText: string;
  let audio: Record<string, Uint8Array> = {};
  if (buf[0] === 0x50 && buf[1] === 0x4b) {
    const files = unzipSync(buf);
    const j = files['lucid-data.json'];
    if (!j) throw new Error('W archiwum nie ma lucid-data.json');
    jsonText = strFromU8(j);
    audio = Object.fromEntries(Object.entries(files).filter(([k]) => k.startsWith('audio/')).map(([k, v]) => [k.slice(6), v]));
  } else {
    jsonText = strFromU8(buf);
  }
  const root = JSON.parse(jsonText);
  if (root.format !== FORMAT || !Array.isArray(root.entries)) throw new Error('To nie jest kopia zapasowa Lucid');
  if ((root.version ?? 0) > VERSION) throw new Error('Kopia z nowszej wersji Lucid');

  const rep: ImportReport = { imported: 0, skipped: 0, failed: 0, audioMissing: 0 };
  const catId = new Map((await db.categories.toArray()).map((c) => [c.name, c.id!]));
  for (const c of root.categories ?? []) {
    if (typeof c?.name === 'string' && !catId.has(c.name)) catId.set(c.name, (await db.categories.add({ name: c.name, colorHex: c.colorHex ?? '#8E2DE2' })) as number);
  }
  const haveCmd = new Set((await db.commands.toArray()).map((c) => `${c.title}\u0000${c.output}`));
  for (const c of root.commands ?? []) {
    if (typeof c?.title !== 'string' || !haveCmd.add(`${c.title}\u0000${c.output ?? ''}`)) continue;
    await db.commands.add({ title: c.title, inputs: c.inputs ?? '[]', output: c.output ?? '', isEnabled: c.isEnabled ?? true, isCaseSensitive: c.isCaseSensitive ?? false });
  }
  const have = new Set((await db.entries.toArray()).map((e) => `${e.createdAt}\u0000${e.title}`));
  for (const r of root.entries) {
    try {
      const createdAt = Number(r.createdAt);
      const title = r.title ?? '';
      if (!have.add(`${createdAt}\u0000${title}`)) { rep.skipped++; continue; }
      const name: string | null = r.audioFileName ?? null;
      let missing = false;
      if (name) {
        if (audio[name]) await db.audio.put({ fileName: name, blob: new Blob([audio[name] as BlobPart], { type: name.endsWith('.m4a') || name.endsWith('.mp4') ? 'audio/mp4' : 'audio/webm' }) });
        else if (!(await db.audio.get(name))) missing = true;
      }
      if (name && missing) rep.audioMissing++;
      const e: Entry = {
        title,
        text: r.text ?? '',
        audioFileName: name,
        durationMs: Number(r.durationMs ?? 0),
        createdAt,
        categoryId: r.category ? catId.get(r.category) ?? null : null,
        peaks: r.peaks ? unb64(r.peaks) : null,
        transcriptState: (r.transcriptState ?? 'none') as TranscriptState,
        transcriptError: r.transcriptError ?? null,
        isFavorite: !!r.isFavorite,
        isEdited: !!r.isEdited,
        audioMissing: missing || !!r.audioMissing && !audio[name ?? ''],
      };
      await db.entries.add(e);
      rep.imported++;
    } catch {
      rep.failed++;
    }
  }
  return rep;
}

/** Saves a blob to the user: iOS share sheet when it can share files, else a download. */
export async function saveFile(blob: Blob, name: string) {
  const f = new File([blob], name, { type: blob.type });
  if (navigator.canShare?.({ files: [f] })) {
    try { await navigator.share({ files: [f] }); return; } catch (e) { if ((e as Error).name === 'AbortError') return; }
  }
  const a = document.createElement('a');
  a.href = URL.createObjectURL(blob);
  a.download = name;
  a.click();
  setTimeout(() => URL.revokeObjectURL(a.href), 10000);
}

// The diagnostics panel (public/diagnostics.js) runs a real backup + re-import through these.
(window as unknown as { lucidApp?: unknown }).lucidApp = { exportBackup, importBackup };
