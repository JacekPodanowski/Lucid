import { useEffect, useRef, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { ensureLoaded, MODELS, runQueue, setAsrModel, useAsr } from './asr';
import { exportBackup, importBackup, saveFile } from './backup';
import { fmtDur, WEEKDAYS } from './logic';
import { applyUpdate, fetchLatestBuild } from './UpdateBanner';

export function Settings() {
  return (
    <div className="screen">
      <h1 className="page-title">USTAWIENIA</h1>
      <Update />
      <ModelCard />
      <Categories />
      <Backup />
      <Diagnostics />
      <Stats />
    </div>
  );
}

function Update() {
  const [state, setState] = useState<'idle' | 'checking' | 'latest' | 'new' | 'offline'>('idle');
  const v = __BUILD_ID__;
  const when = v.length >= 12 ? `${v.slice(6, 8)}.${v.slice(4, 6)}.${v.slice(0, 4)} ${v.slice(8, 10)}:${v.slice(10, 12)}` : v;
  return (
    <div className="card">
      <h2>Aktualizacja</h2>
      <p className="dim">Wersja z {when}.</p>
      <div className="row wrap">
        {state === 'new'
          ? <button className="primary" onClick={() => void applyUpdate()}>Zaktualizuj teraz</button>
          : <button disabled={state === 'checking'} onClick={async () => {
            setState('checking');
            const b = await fetchLatestBuild();
            setState(b == null ? 'offline' : b !== v ? 'new' : 'latest');
          }}>{state === 'checking' ? 'Sprawdzam…' : 'Sprawdź aktualizację'}</button>}
      </div>
      {state === 'latest' && <p>Masz najnowszą wersję.</p>}
      {state === 'new' && <p>Jest nowa wersja. Twoje wpisy zostają na telefonie.</p>}
      {state === 'offline' && <p className="err">Nie udało się sprawdzić (brak internetu?).</p>}
    </div>
  );
}

function ModelCard() {
  const a = useAsr();
  const m = MODELS.find((x) => x.id === a.model) ?? MODELS[0];
  const busy = a.status === 'downloading';
  return (
    <div className="card">
      <h2>Przepisywanie mowy</h2>
      <p className="dim">Działa w całości na tym telefonie. Model pobiera się raz; potem nagrania zamieniają się w tekst bez internetu, ale tylko gdy aplikacja jest otwarta.</p>
      <div className="row wrap">
        <select value={a.model} disabled={busy} onChange={(e) => setAsrModel(e.target.value, a.device)}>
          {MODELS.map((x) => <option key={x.id} value={x.id}>{x.label}: {x.hint}</option>)}
        </select>
      </div>
      {busy && <div className="bar"><i style={{ width: `${Math.round((a.progress ?? 0) * 100)}%` }} /></div>}
      <p className="dim">
        {a.status === 'none' && `Model ${m.label} nie jest pobrany.`}
        {a.status === 'downloading' && `Pobieram ${m.label}… ${a.progress != null ? Math.round(a.progress * 100) + '%' : ''}`}
        {a.status === 'loading' && `Model ${m.label} jest pobrany. Załaduje się przy pierwszym nagraniu.`}
        {a.status === 'ready' && `Model ${m.label} gotowy.`}
        {a.status === 'error' && <span className="err">Błąd: {a.error}</span>}
      </p>
      <div className="row wrap">
        {(a.status === 'none' || a.status === 'error') && <button className="primary" onClick={() => ensureLoaded().catch(() => {})}>Pobierz model</button>}
        {a.pending > 0 && <button onClick={() => runQueue()} disabled={a.running}>{a.running ? 'Przepisuję…' : `Przepisz kolejkę (${a.pending})`}</button>}
        <button onClick={async () => {
          const ids = (await db.entries.toArray()).filter((e) => e.audioFileName && !e.audioMissing && !e.text).map((e) => e.id!);
          await db.entries.bulkUpdate(ids.map((id) => ({ key: id, changes: { queued: 1 } })));
          void runQueue();
        }}>Przepisz wpisy bez tekstu</button>
      </div>
    </div>
  );
}

function Categories() {
  const cats = useLiveQuery(() => db.categories.toArray(), [], []);
  const [name, setName] = useState('');
  const [color, setColor] = useState('#8E2DE2');
  return (
    <div className="card">
      <h2>Kategorie</h2>
      {cats.map((c) => (
        <div className="row" key={c.id}>
          <span className="dot" style={{ background: c.colorHex }} />
          <span className="grow">{c.name}</span>
          <button className="link" onClick={async () => { if (confirm(`Usunąć kategorię „${c.name}”? Wpisy zostaną bez kategorii.`)) { await db.entries.where('categoryId').equals(c.id!).modify({ categoryId: null }); await db.categories.delete(c.id!); } }}>Usuń</button>
        </div>
      ))}
      <div className="row">
        <input type="color" value={color} onChange={(e) => setColor(e.target.value)} />
        <input className="grow" placeholder="Nowa kategoria" value={name} onChange={(e) => setName(e.target.value)} />
        <button disabled={!name.trim()} onClick={async () => { try { await db.categories.add({ name: name.trim(), colorHex: color.toUpperCase() }); setName(''); } catch { alert('Taka kategoria już jest.'); } }}>Dodaj</button>
      </div>
    </div>
  );
}

function Backup() {
  const [msg, setMsg] = useState('');
  const [persisted, setPersisted] = useState<boolean | null>(null);
  const [usage, setUsage] = useState('');
  const file = useRef<HTMLInputElement>(null);
  const last = useLiveQuery(() => db.kv.get('lastBackup'));
  useEffect(() => {
    navigator.storage?.persisted?.().then(setPersisted);
    navigator.storage?.estimate?.().then((e) => setUsage(`${((e.usage ?? 0) / 1e6).toFixed(0)} MB`));
  }, []);
  return (
    <div className="card">
      <h2>Kopia zapasowa</h2>
      <p className="dim">Sny są tylko na tym telefonie. Safari może wyczyścić dane przeglądarki, więc rób kopię co jakiś czas i zapisz ją w Plikach albo iCloud.</p>
      <p className="dim">Pamięć: {usage || '…'} · trwały magazyn: {persisted == null ? '…' : persisted ? 'tak' : 'nie'}{last ? ` · ostatnia kopia: ${new Date(last.value as number).toLocaleDateString('pl-PL')}` : ' · kopii jeszcze nie było'}</p>
      <div className="row wrap">
        {persisted === false && <button onClick={async () => setPersisted(await navigator.storage.persist())}>Poproś o trwały magazyn</button>}
        <button className="primary" onClick={async () => {
          setMsg('Przygotowuję kopię…');
          try { await saveFile(await exportBackup(true), `lucid-${new Date().toISOString().slice(0, 10)}.zip`); await db.kv.put({ key: 'lastBackup', value: Date.now() }); setMsg('Kopia gotowa.'); } catch (e) { setMsg(`Błąd: ${(e as Error).message}`); }
        }}>Zapisz kopię (z nagraniami)</button>
        <button onClick={() => file.current?.click()}>Przywróć z pliku</button>
        <input ref={file} type="file" accept=".zip,.json,application/zip,application/json" hidden onChange={async (e) => {
          const f = e.target.files?.[0]; e.target.value = '';
          if (!f) return;
          setMsg('Wczytuję…');
          try { const r = await importBackup(f); setMsg(`Wczytano ${r.imported}, pominięto ${r.skipped}, błędów ${r.failed}${r.audioMissing ? `, bez nagrania ${r.audioMissing}` : ''}.`); } catch (er) { setMsg(`Błąd: ${(er as Error).message}`); }
        }} />
      </div>
      {msg && <p>{msg}</p>}
      <p className="dim">Przywracanie nie nadpisuje istniejących wpisów. Przyjmuje kopię z Androida (lucid-data.json) i zip z tej aplikacji.</p>
    </div>
  );
}

function Diagnostics() {
  return (
    <div className="card">
      <h2>Diagnostyka</h2>
      <p className="dim">Gdy coś nie działa (np. zapis nagrania się zawiesza): przeprowadzę Cię krok po kroku przez test zapisu plików, mikrofonu, nagrania i modelu mowy. Wyniki idą na serwer, można je też skopiować.</p>
      <button onClick={() => (window as unknown as { lucidDiag?: { open: () => void } }).lucidDiag?.open()}>Uruchom diagnostykę</button>
    </div>
  );
}

function Stats() {
  const all = useLiveQuery(() => db.entries.toArray(), [], []);
  const total = all.length;
  const ms = all.reduce((a, e) => a + e.durationMs, 0);
  const byDow = Array(7).fill(0);
  all.forEach((e) => byDow[new Date(e.createdAt).getDay()]++);
  const top = byDow.indexOf(Math.max(...byDow));
  const words = all.reduce((a, e) => a + (e.text.trim() ? e.text.trim().split(/\s+/).length : 0), 0);
  return (
    <div className="card">
      <h2>Statystyki</h2>
      {total === 0 ? <p className="dim">Brak danych.</p> : (
        <>
          <p>Wpisów: <strong>{total}</strong> · łącznie nagrań: <strong>{fmtDur(ms)}</strong> · słów: <strong>{words}</strong></p>
          <p>Najwięcej snów zapisujesz w: <strong>{WEEKDAYS[top]}</strong></p>
        </>
      )}
    </div>
  );
}
