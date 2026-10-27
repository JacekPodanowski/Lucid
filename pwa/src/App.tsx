import { useEffect, useState } from 'react';
import { enqueue, initAsr } from './asr';
import { exportBackup, importBackup } from './backup';
import { ensureDefaults } from './db';
import { UpdateBanner } from './UpdateBanner';
import { Calendar } from './Calendar';
import { Detail } from './Detail';
import { Journal } from './Journal';
import { Recorder } from './Recorder';
import { Search } from './Search';
import { Settings } from './Settings';

// The diagnostics panel (public/diagnostics.js) drives the real backup and transcription queue through these.
(window as unknown as { lucidApp?: unknown }).lucidApp = { exportBackup, importBackup, enqueue, build: __BUILD_ID__ };

type Tab ='journal' | 'calendar' | 'search' | 'settings';

const TABS: { id: Tab; label: string; icon: string }[] = [
  { id: 'journal', label: 'Dziennik', icon: '☰' },
  { id: 'calendar', label: 'Kalendarz', icon: '▦' },
  { id: 'search', label: 'Szukaj', icon: '⌕' },
  { id: 'settings', label: 'Ustawienia', icon: '⚙' },
];

export function App() {
  const [tab, setTab] = useState<Tab>('journal');
  const [open, setOpen] = useState<number | null>(null);
  const [recording, setRecording] = useState(false);
  const [day, setDay] = useState<string | null>(null);

  useEffect(() => {
    void ensureDefaults().then(initAsr);
    // Ask Safari to keep our data; harmless when refused.
    navigator.storage?.persist?.().catch(() => {});
  }, []);

  const pick = (t: Tab) => { setTab(t); if (t !== 'journal') setDay(null); };

  const renderTab = (t: Tab) => {
    switch (t) {
      case 'journal': return <Journal day={day} clearDay={() => setDay(null)} onOpen={setOpen} goSettings={() => pick('settings')} />;
      case 'calendar': return <Calendar onDay={(k) => { setDay(k); setTab('journal'); }} />;
      case 'search': return <Search onOpen={setOpen} />;
      case 'settings': return <Settings />;
    }
  };

  return (
    <>
      <UpdateBanner />
      <main>{renderTab(tab)}</main>
      <nav className="tabs">
        {TABS.slice(0, 2).map((t) => <TabBtn key={t.id} t={t} on={tab === t.id} pick={pick} />)}
        <button className="rec-fab" onClick={() => setRecording(true)} aria-label="Nagraj sen"><span /></button>
        {TABS.slice(2).map((t) => <TabBtn key={t.id} t={t} on={tab === t.id} pick={pick} />)}
      </nav>
      {open != null && <Detail id={open} onClose={() => setOpen(null)} />}
      {recording && <Recorder onClose={() => setRecording(false)} onSaved={(id) => { setRecording(false); setTab('journal'); setDay(null); setOpen(id); }} />}
    </>
  );
}

function TabBtn({ t, on, pick }: { t: { id: Tab; label: string; icon: string }; on: boolean; pick: (t: Tab) => void }) {
  return (
    <button className={`tab ${on ? 'on' : ''}`} onClick={() => pick(t.id)}>
      <span>{t.icon}</span>
      <small>{t.label}</small>
    </button>
  );
}
