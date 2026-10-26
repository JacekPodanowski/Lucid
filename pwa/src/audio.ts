/** Decodes any recorded/imported audio blob to 16 kHz mono Float32 (what the speech model expects). */
export async function toMono16k(blob: Blob): Promise<{ samples: Float32Array; seconds: number }> {
  const buf = await blob.arrayBuffer();
  const Ctx = window.AudioContext ?? (window as any).webkitAudioContext;
  const ctx = new Ctx();
  try {
    const decoded: AudioBuffer = await new Promise((res, rej) => ctx.decodeAudioData(buf, res, rej));
    const frames = Math.ceil(decoded.duration * 16000);
    const off = new OfflineAudioContext(1, frames, 16000);
    const src = off.createBufferSource();
    src.buffer = decoded;
    src.connect(off.destination);
    src.start();
    const rendered = await off.startRendering();
    return { samples: rendered.getChannelData(0), seconds: decoded.duration };
  } finally {
    ctx.close();
  }
}

/** First mime type the browser can record with (Safari: audio/mp4, Chrome: audio/webm). */
export function pickMime(): string | undefined {
  return ['audio/mp4', 'audio/webm;codecs=opus', 'audio/webm'].find((m) => MediaRecorder.isTypeSupported(m));
}
