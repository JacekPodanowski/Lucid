import { useEffect, useRef, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { enqueue, useAsr } from './asr';
import { fmtDayLong, fmtDur, fmtTime } from './logic';
import { saveFile } from './backup';

export function Detail({ id, onClose }: { id: number; onClose: () => void }) {
  const e = useLiveQuery(() => db.entries.get(id), [id]);
  const cats = useLiveQuery(() => db.categories.toArray(), [], []);
  const asr = useAsr();
  const [url, setUrl] = useState<string | null>(null);
  const [title, setTitle] = useState('');
  const [text, setText] = useState('');
  const loaded = useRef(false);
  const audioEl = useRef<HTMLAudioElement>(null);
  const [pos, setPos] = useState(0);

  useEffect(() => {
    if (e && !loaded.current) { loaded.current = true; setTitle(e.title); setText(e.text); }
  }, [e]);

  // The transcript arrives while the screen is open: show it unless the user already typed.
  useEffect(() => {
    if (e && loaded.current && !e.isEdited && e.text !== text && document.activeElement?.tagName !== 'TEXTAREA') setText(e.text);
  }, [e?.text]);

  useEffect(() => {
    let u: string | null = null;
    let dead = false;
    if (e?.audioFileName) db.audio.get(e.audioFileName).then((a) => { if (a && !dead) { u = URL.createObjectURL(a.blob); setUrl(u); } });
    return () => { dead = true; if (u) URL.revokeObjectURL(u); };
  }, [e?.audioFileName]);

  if (!e) return <div className="overlay"><button className="link close" onClick={onClose}>Wróć</button></div>;
  const cat = cats.find((c) => c.id === e.categoryId);
  const save = (patch: Partial<typeof e>) => db.entries.update(id, patch);
  const working = e.queued === 1;

  const del = async () => {
    if (!confirm('Usunąć ten wpis razem z nagraniem? Tego nie można cofnąć.')) return;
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
        <button className="link" onClick={onClose}>‹ Wróć</button>
        <span className="grow" />
        <button className={`link ${e.isFavorite ? 'on' : ''}`} onClick={() => save({ isFavorite: !e.isFavorite })} aria-label="Ulubiony">{e.isFavorite ? '★' : '☆'}</button>
      </div>
      <div className="dim">{fmtDayLong(e.createdAt)}, {fmtTime(e.createdAt)}</div>
      <input className="title-in" placeholder="Tytuł" value={title} onChange={(ev) => setTitle(ev.target.value)} onBlur={() => title !== e.title && save({ title })} />

      {e.audioFileName && (
        <div className="player">
          {url ? <audio ref={audioEl} src={url} controls preload="metadata" onTimeUpdate={(ev) => setPos(ev.currentTarget.currentTime * 1000)} /> : <span className="dim">{e.audioMissing ? 'Brak pliku nagrania' : 'Ładuję nagranie…'}</span>}
          {e.peaks && (
            <div className="peaks" onClick={(ev) => { const r = ev.currentTarget.getBoundingClientRect(); if (audioEl.current) audioEl.current.currentTime = ((ev.clientX - r.left) / r.width) * (e.durationMs / 1000); }}>
              {Array.from(e.peaks).map((p, i, a) => <i key={i} className={(i / a.length) * e.durationMs <= pos ? 'played' : ''} style={{ height: `${8 + (p / 255) * 92}%` }} />)}
            </div>
          )}
          <span className="dim">{fmtDur(e.durationMs)}</span>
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
