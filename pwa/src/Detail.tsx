import { useEffect, useRef, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { enqueue, useAsr } from './asr';
import { fmtDayLong, fmtDur, fmtTime } from './logic';
import { saveFile } from './backup';
import { Icon } from './Icons';
import { seek, stopPlayer, togglePlay, usePlayback } from './player';
import { Wave } from './Wave';

export function Detail({ id, onClose }: { id: number; onClose: () => void }) {
  const e = useLiveQuery(() => db.entries.get(id), [id]);
  const cats = useLiveQuery(() => db.categories.toArray(), [], []);
  const asr = useAsr();
  const [title, setTitle] = useState('');
  const [text, setText] = useState('');
  const loaded = useRef(false);
  const pb = usePlayback(id);

  useEffect(() => {
    if (e && !loaded.current) { loaded.current = true; setTitle(e.title); setText(e.text); }
  }, [e]);

  // The transcript arrives while the screen is open: show it unless the user already typed.
  useEffect(() => {
    if (e && loaded.current && !e.isEdited && e.text !== text && document.activeElement?.tagName !== 'TEXTAREA') setText(e.text);
  }, [e?.text]);

  if (!e) return <div className="overlay"><button className="link close" onClick={onClose}>Wróć</button></div>;
  const cat = cats.find((c) => c.id === e.categoryId);
  const save = (patch: Partial<typeof e>) => db.entries.update(id, patch);
  const working = e.queued === 1;
  const color = cat?.colorHex ?? '#8E2DE2';

  const del = async () => {
    if (!confirm('Usunąć ten wpis razem z nagraniem? Tego nie można cofnąć.')) return;
    if (pb.active) stopPlayer();
    if (e.audioFileName) await db.audio.delete(e.audioFileName);
    await db.entries.delete(id);
    onClose();
  };
  const share = async () => {
    const body = [e.title, text].filter(Boolean).join('\n\n');
    try { if (navigator.share) await navigator.share({ text: body }); else await navigator.clipboard.writeText(body); } catch { /* cancelled */ }
  };
  const shareAudio = async () => {
    const a = e.audioFileName ? await db.audio.get(e.audioFileName) : null;
    if (a) await saveFile(a.blob, e.audioFileName!);
  };

  return (
    <div className="overlay scroll">
      <div className="bar-top">
        <button className="icon-btn" onClick={onClose} aria-label="Wróć"><Icon n="back" size={20} /></button>
        <span className="grow" />
        <button className={`icon-btn heart ${e.isFavorite ? 'on' : ''}`} style={{ '--cat': color } as React.CSSProperties} onClick={() => save({ isFavorite: !e.isFavorite })} aria-label="Ulubiony"><Icon n={e.isFavorite ? 'heart' : 'heartO'} size={24} /></button>
      </div>
      <div className="dim">{fmtDayLong(e.createdAt)}, {fmtTime(e.createdAt)}</div>
      <input className="title-in" placeholder="Tytuł" value={title} onChange={(ev) => setTitle(ev.target.value)} onBlur={() => title !== e.title && save({ title })} />

      {e.audioFileName && (
        <div className="player">
          <div className="wave-row">
            <div className="grow">
              <Wave peaks={e.peaks} color={color} durationMs={e.durationMs} posMs={pb.pos} height={56} showHead={pb.active && (pb.playing || pb.pos > 0)}
                onSeek={e.audioMissing ? undefined : (f) => void seek(id, f, e.durationMs, e.audioFileName!)} />
            </div>
            {!e.audioMissing && (
              <button className="play-btn" disabled={pb.loading} onClick={() => void togglePlay(id, e.audioFileName!)} aria-label={pb.playing ? 'Pauza' : 'Odtwórz'}>
                <Icon n={pb.loading ? 'more' : pb.playing ? 'pause' : 'play'} size={28} />
              </button>
            )}
          </div>
          <div className="time-row"><span>{fmtDur(pb.pos)}</span><span className="grow" /><span>{fmtDur(e.durationMs)}</span></div>
          {(e.audioMissing || pb.failed) && <p className="err">{e.audioMissing ? 'Brak pliku nagrania' : 'Nie można odtworzyć'}</p>}
        </div>
      )}

      <textarea className="text-in" placeholder={working ? 'Przepisuję nagranie…' : 'Tu pojawi się tekst snu. Możesz też pisać ręcznie.'} value={text}
        onChange={(ev) => setText(ev.target.value)} onBlur={() => text !== e.text && save({ text, isEdited: true })} />
      {e.transcriptState === 'failed' && <p className="err">Nie udało się przepisać: {e.transcriptError}</p>}

      <div className="row">
        <select value={e.categoryId ?? ''} onChange={(ev) => save({ categoryId: ev.target.value ? Number(ev.target.value) : null })}>
          <option value="">Bez kategorii</option>
          {cats.map((c) => <option key={c.id} value={c.id}>{c.name}</option>)}
        </select>
        {cat && <span className="dot" style={{ background: cat.colorHex }} />}
      </div>

      <div className="row wrap">
        {e.audioFileName && !e.audioMissing && (
          <button onClick={() => (asr.status === 'none' ? alert('Najpierw pobierz model mowy w Ustawieniach.') : enqueue(id))} disabled={working}>
            {working ? 'Przepisuję…' : e.text ? 'Przepisz ponownie' : 'Przepisz'}
          </button>
        )}
        <button onClick={share}>Udostępnij tekst</button>
        {e.audioFileName && !e.audioMissing && <button onClick={shareAudio}>Zapisz nagranie</button>}
        <button className="danger" onClick={del}>Usuń</button>
      </div>
    </div>
  );
}
