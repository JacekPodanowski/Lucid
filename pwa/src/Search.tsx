import { useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { fold } from './logic';
import { EntryList } from './Journal';

export function Search({ onOpen }: { onOpen: (id: number) => void }) {
  const [q, setQ] = useState('');
  const all = useLiveQuery(() => db.entries.orderBy('createdAt').reverse().toArray(), []);
  const words = fold(q).split(/\s+/).filter(Boolean);
  const hits = all && words.length ? all.filter((e) => { const h = fold(`${e.title} ${e.text}`); return words.every((w) => h.includes(w)); }) : [];
  return (
    <div className="screen">
      <h1>Szukaj</h1>
      <input className="search-in" type="search" placeholder="Wpisz słowo, np. lodz znajdzie Łódź" value={q} onChange={(e) => setQ(e.target.value)} />
      {words.length > 0 && <p className="dim">{hits.length ? `Znaleziono: ${hits.length}` : 'Nic nie znaleziono'}</p>}
      <EntryList entries={hits} onOpen={onOpen} />
    </div>
  );
}
