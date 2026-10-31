import { useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { dayKey, MONTHS, MOON_ICON, MOON_LABEL, moonEvent } from './logic';

export function Calendar({ onDay }: { onDay: (key: string) => void }) {
  const now = new Date();
  const [ym, setYm] = useState({ y: now.getFullYear(), m: now.getMonth() });
  const from = new Date(ym.y, ym.m, 1).getTime();
  const to = new Date(ym.y, ym.m + 1, 1).getTime();
  const rows = useLiveQuery(() => db.entries.where('createdAt').between(from, to, true, false).toArray(), [from, to], []);
  const counts = new Map<string, number>();
  for (const e of rows) counts.set(dayKey(e.createdAt), (counts.get(dayKey(e.createdAt)) ?? 0) + 1);

  const first = new Date(ym.y, ym.m, 1);
  const lead = (first.getDay() + 6) % 7; // Monday first
  const days = new Date(ym.y, ym.m + 1, 0).getDate();
  const cells: (number | null)[] = [...Array(lead).fill(null), ...Array.from({ length: days }, (_, i) => i + 1)];
  const move = (d: number) => setYm(({ y, m }) => { const x = new Date(y, m + d, 1); return { y: x.getFullYear(), m: x.getMonth() }; });
  const today = dayKey(Date.now());
  const total = rows.length;

  return (
    <div className="screen">
      <h1 className="page-title">KALENDARZ</h1>
      <div className="cal-head">
        <button className="link" onClick={() => move(-1)} aria-label="Poprzedni miesiąc">‹</button>
        <strong>{MONTHS[ym.m]} {ym.y}</strong>
        <button className="link" onClick={() => move(1)} aria-label="Następny miesiąc">›</button>
      </div>
      <div className="cal-grid">
        {['Pn', 'Wt', 'Śr', 'Cz', 'Pt', 'So', 'Nd'].map((d) => <span key={d} className="dow">{d}</span>)}
        {cells.map((d, i) => {
          if (!d) return <span key={i} />;
          const key = `${ym.y}-${String(ym.m + 1).padStart(2, '0')}-${String(d).padStart(2, '0')}`;
          const n = counts.get(key) ?? 0;
          const ev = moonEvent(ym.y, ym.m, d);
          return (
            <button key={i} className={`day-cell ${key === today ? 'today' : ''}`} disabled={!n}
              style={n ? { background: `rgba(142,45,226,${Math.min(0.85, 0.25 + n * 0.2)})` } : undefined} onClick={() => onDay(key)}>
              <span>{d}</span>
              {ev !== 'none' && <small title={MOON_LABEL[ev]}>{MOON_ICON[ev]}</small>}
            </button>
          );
        })}
      </div>
      <p className="dim center">{total ? `${total} ${total === 1 ? 'sen' : 'snów'} w tym miesiącu` : 'Brak snów w tym miesiącu'}</p>
    </div>
  );
}
