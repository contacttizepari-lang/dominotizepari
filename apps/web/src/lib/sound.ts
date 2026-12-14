// Tiny synthesized sounds (no audio files to download on 3G).
let muted = (() => { try { return localStorage.getItem('tp_mute') === '1'; } catch { return false; } })();
let ctx: AudioContext | null = null;

export const isMuted = () => muted;
export function setMuted(v: boolean) { muted = v; try { localStorage.setItem('tp_mute', v ? '1' : '0'); } catch { /* ignore */ } }

function beep(freq: number, ms: number, type: OscillatorType = 'square', gain = 0.15) {
  if (muted) return;
  try {
    ctx ??= new AudioContext();
    const o = ctx.createOscillator(), g = ctx.createGain();
    o.type = type; o.frequency.value = freq;
    g.gain.setValueAtTime(gain, ctx.currentTime);
    g.gain.exponentialRampToValueAtTime(0.001, ctx.currentTime + ms / 1000);
    o.connect(g).connect(ctx.destination);
    o.start(); o.stop(ctx.currentTime + ms / 1000);
  } catch { /* audio not available */ }
}
export const sounds = {
  slam: () => { beep(90, 90, 'square', 0.25); beep(160, 60, 'triangle', 0.1); },
  pass: () => { beep(440, 120, 'sine'); setTimeout(() => beep(330, 160, 'sine'), 120); },
  turn: () => { if (!muted && 'vibrate' in navigator) navigator.vibrate(120); },
  win: () => [523, 659, 784, 1047].forEach((f, i) => setTimeout(() => beep(f, 160, 'triangle'), i * 130)),
};
