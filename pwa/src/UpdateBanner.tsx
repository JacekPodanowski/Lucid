import { useEffect, useState } from 'react';

// Shows "new version" when the server's /version.json has a different build id than this bundle.
// The check runs on start and whenever the app comes back to the foreground; it needs no push service.
export function UpdateBanner() {
  const [stale, setStale] = useState(false);

  useEffect(() => {
    if (import.meta.env.DEV) return;
    const check = async () => {
      try {
        const r = await fetch(`/version.json?t=${Date.now()}`, { cache: 'no-store' });
        if (!r.ok) return;
        const v = (await r.json()) as { build?: string };
        if (v.build && v.build !== __BUILD_ID__) setStale(true);
      } catch { /* offline: say nothing */ }
    };
    void check();
    const onVis = () => { if (document.visibilityState === 'visible') void check(); };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, []);

  if (!stale) return null;

  const reload = async () => {
    // Drop the shell cache so the new index.html is fetched, then reload. Entries live in IndexedDB and stay.
    try {
      const regs = await navigator.serviceWorker?.getRegistrations();
      await Promise.all((regs ?? []).map((r) => r.update().catch(() => {})));
      const keys = await caches.keys();
      await Promise.all(keys.filter((k) => k.startsWith('lucid-pwa-')).map((k) => caches.delete(k)));
    } catch { /* reload anyway */ }
    location.reload();
  };

  return (
    <div className="update-banner" role="status">
      <span className="grow">Jest nowa wersja Lucid</span>
      <button className="primary" onClick={reload}>Odśwież</button>
    </div>
  );
}
