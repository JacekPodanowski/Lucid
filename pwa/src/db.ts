import Dexie, { type Table } from 'dexie';

// Everything lives in the browser (IndexedDB). Same shape as the Android Drift tables, so the
// backup file (`lucid-data.json`, format "lucid-backup" v4) is shared between the two apps.

export type TranscriptState = 'none' | 'fast' | 'quality' | 'queuedQuality' | 'failed';

export interface Entry {
  id?: number;
  title: string;
  text: string;
  audioFileName: string | null;
  durationMs: number;
  createdAt: number; // ms since epoch
  categoryId: number | null;
  peaks: Uint8Array | null;
  transcriptState: TranscriptState;
  transcriptError: string | null;
  isFavorite: boolean;
  isEdited: boolean;
  audioMissing: boolean;
  /** PWA only: waiting for the speech model (the queue runs while the app is open). */
  queued?: 0 | 1;
}

export interface Category { id?: number; name: string; colorHex: string }
export interface Command { id?: number; title: string; inputs: string; output: string; isEnabled: boolean; isCaseSensitive: boolean }
export interface AudioBlob { fileName: string; blob: Blob }
export interface Kv { key: string; value: unknown }

class LucidDb extends Dexie {
  entries!: Table<Entry, number>;
  categories!: Table<Category, number>;
  commands!: Table<Command, number>;
  audio!: Table<AudioBlob, string>;
  kv!: Table<Kv, string>;

  constructor() {
    super('lucid');
    this.version(1).stores({
      entries: '++id, createdAt, categoryId, queued',
      categories: '++id, &name',
      commands: '++id',
      audio: 'fileName',
      kv: 'key',
    });
  }
}

export const db = new LucidDb();

export async function getKv<T>(key: string, fallback: T): Promise<T> {
  const r = await db.kv.get(key);
  return r ? (r.value as T) : fallback;
}
export const setKv = (key: string, value: unknown) => db.kv.put({ key, value });

export const DEFAULT_COMMANDS: Omit<Command, 'id'>[] = [
  { title: 'Nowa linia', inputs: JSON.stringify(['nowa linia', 'nowa linia.']), output: '\\n', isEnabled: true, isCaseSensitive: false },
];

export async function ensureDefaults() {
  if ((await db.commands.count()) === 0 && !(await getKv('commandsSeeded', false))) {
    await db.commands.bulkAdd(DEFAULT_COMMANDS);
    await setKv('commandsSeeded', true);
  }
}
