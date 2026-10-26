import { useEffect, useState } from 'react';

// Shows "new version" when the server's /version.json has a different build id than this bundle.
// The check runs on start and whenever the app comes back to the foreground; it needs no push service.
/** Build id on the server, or null when it cannot be read (offline). */
export async function fetchLatestBuild(): Promise<string | null> {
  try {
    const r = await fetch(`/version.json?t=${Date.now()}`, { cache: 'no-store' });
    if (!r.ok) return null;
    return ((await r.json()) as { build?: string }).build ?? null;
  } catch { return null; }
}

export async function applyUpdate() {
  // Drop the shell cache so the new index.html is fetched, then reload. Entries live in IndexedDB and stay.
  try {
    const regs = await navigator.serviceWorker?.getRegistrations();
    await Promise.all((regs ?? []).map((r) => r.update().catch(() => {})));
    const keys = await caches.keys();
    await Promise.all(keys.filter((k) => k.startsWith('lucid-pwa-')).map((k) => caches.delete(k)));
  } catch { /* reload anyway */ }
  location.reload();
}

export function UpdateBanner() {
  const [stale, setStale] = useState(false);

  useEffect(() => {
    if (import.meta.env.DEV) return;
    const check = async () => {
      const b = await fetchLatestBuild(); // offline: say nothing
      if (b && b !== __BUILD_ID__) setStale(true);
    };
    void check();
    const onVis = () => { if (document.visibilityState === 'visible') void check(); };
    document.addEventListener('visibilitychange', onVis);
    return () => document.removeEventListener('visibilitychange', onVis);
  }, []);

  if (!stale) return null;

  return (
    <div className="update-banner" role="status">
      <span className="grow">Jest nowa wersja Lucid</span>
      <button className="primary" onClick={() => void applyUpdate()}>Odśwież</button>
    </div>
  );
}
