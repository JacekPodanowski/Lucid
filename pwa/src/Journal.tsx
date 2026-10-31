import { useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db, type Entry } from './db';
import { dayKey, fmtDayLabel, fmtDur, fmtTime, MOON_ICON, MOON_LABEL, moonEvent } from './logic';
import { useAsr } from './asr';
import { Icon } from './Icons';
import { seek, togglePlay, usePlayback } from './player';
import { Wave } from './Wave';
import logo from './logo2.jpeg';

const DEFAULT_COLOR = '#8E2DE2';

const firstSentence = (t: string) => t.split(/(?<=[.!?])\s+/)[0];

export function EntryCard({ e, onOpen }: { e: Entry; onOpen: (id: number) => void }) {
  const cats = useLiveQuery(() => db.categories.toArray(), [], []);
  const asr = useAsr();
  const pb = usePlayback(e.id);
  const color = cats.find((c) => c.id === e.categoryId)?.colorHex ?? DEFAULT_COLOR;
  const working = e.queued === 1;
  const isAudio = e.audioFileName != null || e.audioMissing;
  const unavailable = e.audioMissing || pb.failed ? (e.audioMissing ? 'Plik niedostępny' : 'Nie można odtworzyć') : '';
  const status = working ? (asr.current === e.id ? 'Przepisuję…' : 'Czeka na przepisanie') : e.transcriptState === 'failed' ? 'Błąd przepisywania' : '';
  const body = e.text.trim();
  const title = e.title.trim() || 'Bez tytułu';
  const canPlay = !!e.audioFileName && !e.audioMissing;
  const open = () => onOpen(e.id!);
  const fav = (ev: React.MouseEvent) => { ev.stopPropagation(); void db.entries.update(e.id!, { isFavorite: !e.isFavorite }); };
  return (
    <div className={`entry ${e.isFavorite ? 'fav' : ''}`} role="button" tabIndex={0} style={{ '--cat': color } as React.CSSProperties}
      onClick={open} onKeyDown={(ev) => ev.key === 'Enter' && open()}>
      <div className="entry-bar" />
      <div className="entry-in">
        <div className="entry-top">
          <span className="entry-title">{title}</span>
          {status && <span className="hourglass" title={status}>⏳</span>}
          <span className="entry-time">{fmtTime(e.createdAt)}</span>
          <button className="icon-btn heart" onClick={fav} aria-label={e.isFavorite ? 'Usuń z ulubionych' : 'Dodaj do ulubionych'}>
            <Icon n={e.isFavorite ? 'heart' : 'heartO'} size={20} />
          </button>
        </div>
        {isAudio ? (
          <>
            <div className="wave-row">
              <div className="grow">
                <Wave peaks={e.peaks} color={color} durationMs={e.durationMs} posMs={pb.pos} showHead={pb.active && (pb.playing || pb.pos > 0)}
                  onSeek={canPlay && !pb.loading ? (f) => void seek(e.id!, f, e.durationMs, e.audioFileName!) : undefined} />
              </div>
              {canPlay && (
                <button className="play-btn" disabled={pb.loading} onClick={(ev) => { ev.stopPropagation(); void togglePlay(e.id!, e.audioFileName!); }}
                  aria-label={pb.playing ? 'Pauza' : 'Odtwórz'}>
                  <Icon n={pb.loading ? 'more' : pb.playing ? 'pause' : 'play'} size={28} />
                </button>
              )}
            </div>
            <div className="time-row">
              <span>{fmtDur(pb.pos)}</span>
              {e.isEdited && <span className="edited">EDYTOWANO</span>}
              <span className="grow" />
              <span>{fmtDur(e.durationMs)}</span>
            </div>
            {unavailable && <div className="unavail">{unavailable}</div>}
            {working && !body ? <div className="transcribing">{status}</div> : body ? <div className="entry-first">{firstSentence(body)}</div> : null}
          </>
        ) : body ? <div className="entry-text">{body}</div> : null}
      </div>
    </div>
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
      {groups.map((g) => {
        const d = new Date(g.t);
        const ev = moonEvent(d.getFullYear(), d.getMonth(), d.getDate());
        return (
          <section key={g.key}>
            <h3 className="day">
              <span>{fmtDayLabel(g.t)}</span>
              {ev !== 'none' && <span className="moon" title={MOON_LABEL[ev]}>{MOON_ICON[ev]}</span>}
              <i />
            </h3>
            {g.items.map((e) => <EntryCard key={e.id} e={e} onOpen={onOpen} />)}
          </section>
        );
      })}
    </>
  );
}

export function Journal({ day, clearDay, onOpen, goSettings }: { day: string | null; clearDay: () => void; onOpen: (id: number) => void; goSettings: () => void }) {
  const entries = useLiveQuery(() => db.entries.orderBy('createdAt').reverse().toArray(), []);
  const asr = useAsr();
  const [onlyFav, setOnlyFav] = useState(false);
  const list = entries && (day ? entries.filter((e) => dayKey(e.createdAt) === day) : entries).filter((e) => !onlyFav || e.isFavorite);
  return (
    <div className="screen journal">
      <header className={`hero ${onlyFav ? 'small' : ''}`}>
        {!onlyFav && <img src={logo} alt="" />}
        <div className="hero-fade" />
        <h1>{onlyFav ? 'ULUBIONE' : 'LUCID'}</h1>
        <button className="icon-btn hero-fav" onClick={() => setOnlyFav(!onlyFav)} aria-label={onlyFav ? 'Pokaż wszystkie' : 'Tylko ulubione'}>
          <Icon n={onlyFav ? 'heart' : 'heartO'} size={24} />
        </button>
      </header>
      {asr.status === 'none' && (
        <button className="banner" onClick={goSettings}>
          Pobierz model mowy, żeby nagrania same zamieniały się w tekst
          <small>Ustawienia, ok. 80 MB, jednorazowo</small>
        </button>
      )}
      {asr.pending > 0 && <div className="banner soft">Przepisuję nagrania: {asr.pending} w kolejce. Zostaw aplikację otwartą.</div>}
      {day && <button className="chip filter" onClick={clearDay}>Dzień {day} ✕</button>}
      {!list ? null : list.length === 0 ? (
        <p className="empty">{onlyFav ? 'Brak ulubionych' : day ? 'Brak snów tego dnia.' : 'Jeszcze nic nie zapisano.\nNagraj pierwszy sen.'}</p>
      ) : (
        <EntryList entries={list} onOpen={onOpen} />
      )}
    </div>
  );
}
