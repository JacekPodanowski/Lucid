import { useLiveQuery } from 'dexie-react-hooks';
import { db, type Entry } from './db';
import { dayKey, fmtDayLong, fmtDur, fmtTime } from './logic';
import { useAsr } from './asr';

export function EntryCard({ e, onOpen }: { e: Entry; onOpen: (id: number) => void }) {
  const cats = useLiveQuery(() => db.categories.toArray(), [], []);
  const asr = useAsr();
  const cat = cats.find((c) => c.id === e.categoryId);
  const working = e.queued === 1;
  const status = working ? (asr.current === e.id ? 'przepisuję…' : 'czeka na przepisanie') : e.transcriptState === 'failed' ? 'błąd przepisywania' : !e.text && e.audioFileName ? 'bez tekstu' : '';
  return (
    <button className="entry" onClick={() => onOpen(e.id!)}>
      <div className="entry-top">
        <span>{fmtTime(e.createdAt)}</span>
        {cat && <span className="dot" style={{ background: cat.colorHex }} title={cat.name} />}
        {e.isFavorite && <span className="star">★</span>}
        <span className="grow" />
        {e.durationMs > 0 && <span className="dim">{fmtDur(e.durationMs)}</span>}
      </div>
      {e.title && <div className="entry-title">{e.title}</div>}
      {e.text ? <div className="entry-text">{e.text}</div> : null}
      {status && <div className={`chip ${working ? 'work' : ''}`}>{status}</div>}
      {e.audioMissing && <div className="chip">brak pliku audio</div>}
    </button>
  );
}

export function EntryList({ entries, onOpen }: { entries: Entry[]; onOpen: (id: number) => void }) {
  const groups: { key: string; t: number; items: Entry[] }[] = [];
  for (const e of entries) {
    const k = dayKey(e.createdAt);
    const last = groups[groups.length - 1];
    if (last?.key === k) last.items.push(e);
    else groups.push({ key: k, t: e.createdAt, items: [e] });
  }
  return (
    <>
      {groups.map((g) => (
        <section key={g.key}>
          <h3 className="day">{fmtDayLong(g.t)}</h3>
          {g.items.map((e) => <EntryCard key={e.id} e={e} onOpen={onOpen} />)}
        </section>
      ))}
    </>
  );
}

export function Journal({ day, clearDay, onOpen, goSettings }: { day: string | null; clearDay: () => void; onOpen: (id: number) => void; goSettings: () => void }) {
  const entries = useLiveQuery(() => db.entries.orderBy('createdAt').reverse().toArray(), []);
  const asr = useAsr();
  const list = entries && (day ? entries.filter((e) => dayKey(e.createdAt) === day) : entries);
  return (
    <div className="screen">
      <h1>Dziennik</h1>
      {asr.status === 'none' && (
        <button className="banner" onClick={goSettings}>
          Pobierz model mowy, żeby nagrania same zamieniały się w tekst
          <small>Ustawienia, ok. 80 MB, jednorazowo</small>
        </button>
      )}
      {asr.pending > 0 && <div className="banner soft">Przepisuję nagrania: {asr.pending} w kolejce. Zostaw aplikację otwartą.</div>}
      {day && <button className="chip filter" onClick={clearDay}>Dzień {day} ✕</button>}
      {!list ? null : list.length === 0 ? (
        <p className="empty">{day ? 'Brak snów tego dnia.' : 'Nic tu jeszcze nie ma. Dotknij przycisku nagrywania i powiedz swój sen.'}</p>
      ) : (
        <EntryList entries={list} onOpen={onOpen} />
      )}
    </div>
  );
}
