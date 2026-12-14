import { useLayoutEffect, useRef, useState } from 'react';
import { layout, type Tile } from '@tize/engine';
import { Domino } from './Domino';

/** The chain, laid out like on a real table: it turns at the edges of the felt. */
export function Board({ chain, first, highlight }: { chain: Tile[]; first: number; highlight: boolean }) {
  const ref = useRef<HTMLDivElement>(null);
  const [width, setWidth] = useState(320);
  useLayoutEffect(() => {
    const el = ref.current;
    if (!el) return;
    const ro = new ResizeObserver(() => setWidth(el.clientWidth));
    ro.observe(el);
    setWidth(el.clientWidth);
    return () => ro.disconnect();
  }, []);

  // Bigger tiles on a laptop screen, same layout rules.
  const W = Math.max(8, Math.floor(width / (width >= 700 ? 32 : 22)));
  const u = width / W;
  const pos = layout(chain, first, W);
  const top = pos.length ? Math.min(...pos.map(p => p.y)) : 0;
  const bottom = pos.length ? Math.max(...pos.map(p => p.y + p.h)) : 0;
  return (
    <div className="board" ref={ref}>
      {!chain.length ? <div className="board-empty">Tab la vid. Premye domino a ap parèt la a.</div> : (
        <div className="snake" style={{ height: (bottom - top) * u }}>
          {pos.map((p, n) => {
            const end = highlight ? (n === 0 ? 'end0' : n === pos.length - 1 ? 'end1' : '') : '';
            return (
              <Domino key={n} tile={p.d} vertical={p.h > p.w} className={'placed ' + end}
                style={{ left: p.x * u, top: (p.y - top) * u, width: p.w * u - 1, height: p.h * u - 1 }} />
            );
          })}
        </div>
      )}
    </div>
  );
}
