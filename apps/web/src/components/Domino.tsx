import type { Tile } from '@tize/engine';

// Pip positions inside one 22×22 half, matching the mockups.
const PIPS: [number, number][][] = [
  [],
  [[11, 11]],
  [[5, 5], [17, 17]],
  [[5, 5], [11, 11], [17, 17]],
  [[5, 5], [17, 5], [5, 17], [17, 17]],
  [[5, 5], [17, 5], [11, 11], [5, 17], [17, 17]],
  [[5, 5], [17, 5], [5, 11], [17, 11], [5, 17], [17, 17]],
];

/** One domino as SVG. vertical: halves stacked (first value on top). */
export function Domino({ tile, vertical, className, style }: { tile: Tile; vertical: boolean; className?: string; style?: React.CSSProperties }) {
  const [a, b] = tile;
  const w = vertical ? 22 : 44, h = vertical ? 44 : 22;
  const off = (k: number): [number, number] => (vertical ? [0, k * 22] : [k * 22, 0]);
  return (
    <svg viewBox={`0 0 ${w} ${h}`} className={className} style={style} aria-label={`Domino ${a}-${b}`} role="img">
      <rect x="0.5" y="0.5" width={w - 1} height={h - 1} rx="3" fill="#fff" />
      {vertical ? <rect x="2" y="21.5" width="18" height="1" fill="#042350" /> : <rect x="21.5" y="2" width="1" height="18" fill="#042350" />}
      {[a, b].map((v, k) => {
        const [dx, dy] = off(k);
        // rotate pip patterns of horizontal tiles so 2, 3 and 6 read naturally
        return PIPS[v]!.map(([x, y], i) => {
          const [px, py] = vertical ? [x, y] : [y, x];
          return <circle key={k + '-' + i} cx={dx + px} cy={dy + py} r="2.6" fill="#042350" />;
        });
      })}
    </svg>
  );
}
