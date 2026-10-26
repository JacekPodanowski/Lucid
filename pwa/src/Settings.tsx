import { useEffect, useRef, useState } from 'react';
import { useLiveQuery } from 'dexie-react-hooks';
import { db } from './db';
import { ensureLoaded, MODELS, runQueue, setAsrModel, useAsr } from './asr';
import { exportBackup, importBackup, saveFile } from './backup';
import { fmtDur, WEEKDAYS } from './logic';

export function Settings() {
  return (
    <div className="screen">
      <h1>Ustawienia</h1>
      <ModelCard />
      <Categories />
      <Commands />
      <Backup />
      <Stats />
    </div>
  );
}

function ModelCard() {
  const a = useAsr();
  const m = MODELS.find((x) => x.id === a.model) ?? MODELS[1];
  const busy = a.status === 'downloading';
  return (
    <div className="card">
      <h2>Przepisywanie mowy</h2>
      <p className="dim">Działa w całości na tym telefonie. Model pobiera się raz; potem nagrania zamieniają się w tekst bez internetu, ale tylko gdy aplikacja jest otwarta.</p>
      <div className="row wrap">
        <select value={a.model} disabled={busy} onChange={(e) => setAsrModel(e.target.value, a.device)}>
          {MODELS.map((x) => <option key={x.id} value={x.id}>{x.label}: {x.hint}</option>)}
        </select>
        <select value={a.device} disabled={busy} onChange={(e) => setAsrModel(a.model, e.target.value as 'wasm' | 'webgpu')}>
          <option value="wasm">Procesor (stabilny)</option>
          <option value="webgpu">Karta graficzna (eksperyment)</option>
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

function Commands() {
  const cmds = useLiveQuery(() => db.commands.toArray(), [], []);
  const [title, setTitle] = useState('');
  const [inputs, setInputs] = useState('');
  const [output, setOutput] = useState('');
  const phrases = (j: string) => { try { return (JSON.parse(j) as string[]).join(', '); } catch { return ''; } };
  return (
    <div className="card">
      <h2>Polecenia tekstowe</h2>
      <p className="dim">Fraza w nagraniu zamienia się na wybrany znak, np. „nowa linia” na enter (\n).</p>
      {cmds.map((c) => (
        <div className="row" key={c.id}>
          <input type="checkbox" checked={c.isEnabled} onChange={(e) => db.commands.update(c.id!, { isEnabled: e.target.checked })} />
          <span className="grow"><strong>{c.title}</strong><br /><small className="dim">{phrases(c.inputs)} → {c.output}</small></span>
          <button className="link" onClick={() => db.commands.delete(c.id!)}>Usuń</button>
        </div>
      ))}
      <input placeholder="Nazwa" value={title} onChange={(e) => setTitle(e.target.value)} />
      <input placeholder="Frazy po przecinku, np. nowa linia, enter" value={inputs} onChange={(e) => setInputs(e.target.value)} />
      <input placeholder="Zamień na (\n = nowa linia)" value={output} onChange={(e) => setOutput(e.target.value)} />
      <button disabled={!title.trim() || !inputs.trim()} onClick={async () => {
        await db.commands.add({ title: title.trim(), inputs: JSON.stringify(inputs.split(',').map((s) => s.trim()).filter(Boolean)), output, isEnabled: true, isCaseSensitive: false });
        setTitle(''); setInputs(''); setOutput('');
      }}>Dodaj polecenie</button>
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
