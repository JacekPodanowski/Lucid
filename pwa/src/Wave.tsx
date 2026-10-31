import { useRef, useState } from 'react';
import { fmtDur } from './logic';

// Waveform from the stored peaks, like the Android card: mirrored round bars, played part in the category
// colour, the rest #333, a thin playhead while playing or dragging. Tap or drag seeks.
export function Wave({ peaks, color, durationMs, posMs, showHead, height = 40, onSeek }: {
  peaks: Uint8Array | null; color: string; durationMs: number; posMs: number; showHead: boolean; height?: number;
  onSeek?: (fraction: number) => void;
}) {
  const box = useRef<HTMLDivElement>(null);
  const [drag, setDrag] = useState<number | null>(null);
  const progress = drag ?? (durationMs > 0 ? Math.min(1, posMs / durationMs) : 0);
  const at = (x: number) => { const r = box.current!.getBoundingClientRect(); return Math.min(1, Math.max(0, (x - r.left) / r.width)); };
  const n = peaks?.length ?? 0;
  let played = '', rest = '';
  if (peaks) {
    for (let i = 0; i < n; i++) {
      const x = ((i + 0.5) / n) * 100;
      const h = Math.max(2, (peaks[i] / 255) * height);
      const seg = `M${x.toFixed(2)} ${(height / 2 - h / 2 + 1.5).toFixed(1)}V${(height / 2 + h / 2 - 1.5).toFixed(1)}`;
      if ((i + 0.5) / n <= progress) played += seg; else rest += seg;
    }
  }
  const head = showHead || drag != null;
  return (
    <div ref={box} className="wave-card" style={{ height }}
      onPointerDown={onSeek ? (e) => { box.current?.setPointerCapture(e.pointerId); setDrag(at(e.clientX)); } : undefined}
      onPointerMove={onSeek && drag != null ? (e) => setDrag(at(e.clientX)) : undefined}
      onPointerUp={onSeek ? (e) => { if (drag != null) { onSeek(at(e.clientX)); setDrag(null); } } : undefined}
      onPointerCancel={() => setDrag(null)}>
      <svg width="100%" height={height} viewBox={`0 0 100 ${height}`} preserveAspectRatio="none">
        {peaks ? (
          <>
            <path d={rest} stroke="#333" strokeWidth="3" strokeLinecap="round" vectorEffect="non-scaling-stroke" fill="none" />
            <path d={played} stroke={color} strokeWidth="3" strokeLinecap="round" vectorEffect="non-scaling-stroke" fill="none" />
          </>
        ) : <rect x="0" y={height / 2 - 1} width="100" height="2" fill="#333" />}
        {head && <line x1={progress * 100} x2={progress * 100} y1="0" y2={height} stroke="rgba(255,255,255,.5)" strokeWidth="2" vectorEffect="non-scaling-stroke" />}
      </svg>
      {drag != null && <span className="seek-label" style={{ left: `${drag * 100}%` }}>{fmtDur(durationMs * drag)}</span>}
    </div>
  );
}
