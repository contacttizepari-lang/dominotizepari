import { describe, expect, it } from 'vitest';
import { randomInt } from 'node:crypto';
import { Match, layout, handPoints, isKabes, type Tile, type MatchOptions } from '../src/index';

const key = (t: Tile) => [...t].sort().join();
const rng = (n: number) => randomInt(n);

function playOut(o: MatchOptions, check?: (m: Match) => void) {
  const m = new Match({ rng, ...o });
  let steps = 0;
  while (m.winner === null) {
    if (++steps > 20000) throw new Error('match did not terminate');
    if (m.result) { m.deal(); continue; }
    const moves = m.legalMoves(m.turn);
    if (moves.length) {
      const x = moves[Math.floor(Math.random() * moves.length)]!;
      m.play(m.turn, x.i, x.side);
    } else m.draw(m.turn);
    check?.(m);
  }
  return m;
}

describe('random matches', () => {
  it('thousands of matches terminate with 28 unique tiles and a valid chain', () => {
    for (let k = 0; k < 3000; k++) {
      const players = k % 2 ? 2 : 4;
      const mode = k % 4 < 2 ? 'pati' : 'pwen';
      const target = mode === 'pati' ? [1, 2, 3, 5][k % 4]! : [10, 20, 30, 50, 100][k % 5]!;
      playOut({ players, mode, target, twoPlayerDraw: k % 3 !== 0 }, m => {
        for (let i = 1; i < m.chain.length; i++) if (m.chain[i - 1]![1] !== m.chain[i]![0]) throw new Error('broken chain');
        const set = [...m.hands.flat(), ...m.stock, ...m.chain].map(key);
        // With drawing off in 2-player games, 14 tiles sit out of play.
        const want = players === 4 || k % 3 !== 0 ? 28 : set.length;
        if (new Set(set).size !== want) throw new Error('tile set corrupted');
      });
    }
  });
});

describe('opening', () => {
  it('highest double opens the first round and must be played', () => {
    const m = new Match({ players: 4, mode: 'pati', target: 3, rng });
    // With 4 players all 28 tiles are dealt, so [6,6] is always out.
    expect(m.opening).toEqual([6, 6]);
    expect(m.hands[m.turn]!.some(t => t[0] === 6 && t[1] === 6)).toBe(true);
    const moves = m.legalMoves(m.turn);
    expect(moves).toHaveLength(1);
    expect(m.hands[m.turn]![moves[0]!.i]).toEqual([6, 6]);
  });
  it('previous round winner starts and may play any tile', () => {
    const m = new Match({ players: 2, mode: 'pati', target: 5, rng });
    m.endRound(1, 'tonbe');
    m.deal();
    expect(m.turn).toBe(1);
    expect(m.legalMoves(1)).toHaveLength(7);
  });
  it('after a tied block, the highest double opens again', () => {
    const m = new Match({ players: 4, mode: 'pati', target: 3, rng });
    m.endRound(null, 'bloke');
    m.deal();
    expect(m.opening).toEqual([6, 6]);
  });
});

describe('finishes', () => {
  const cases: [Tile, string, number, number][] = [
    [[3, 5], 'kabes', 8, 5], // non-double fits both ends
    [[3, 1], 'tonbe', 2, 5],
    [[3, 3], 'doub', 4, 5],
    [[3, 3], 'doub', 4, 3], // a double is never 2 kabès
  ];
  for (const [tile, reason, pts, end] of cases) {
    it(`${tile.join('-')} on ends 3/${end} → ${reason}`, () => {
      const m = new Match({ players: 2, mode: 'pwen', target: 30, rng });
      Object.assign(m, { chain: [[3, 4], [4, end]], turn: 0, opening: null, stock: [] });
      m.hands[0] = [tile];
      m.play(0, 0, 'L');
      expect(m.result!.reason).toBe(reason);
      expect(m.scores[0]).toBe(pts);
    });
  }
  it('one half fitting both ends is NOT 2 kabès (6/2 on ends 2 and 2)', () => {
    const m = new Match({ players: 2, mode: 'pwen', target: 30, rng });
    Object.assign(m, { chain: [[2, 4], [4, 2]], turn: 0, opening: null, stock: [] });
    m.hands[0] = [[6, 2]];
    m.play(0, 0, 'R');
    expect(m.result!.reason).toBe('tonbe');
    expect(m.scores[0]).toBe(2);
  });
  it('each half on a different end is 2 kabès (6/2 on ends 6 and 2), either side, either order', () => {
    for (const [tile, side] of [[[6, 2], 'L'], [[2, 6], 'R'], [[6, 2], 'R']] as const) {
      const m = new Match({ players: 2, mode: 'pwen', target: 30, rng });
      Object.assign(m, { chain: [[6, 4], [4, 2]], turn: 0, opening: null, stock: [] });
      m.hands[0] = [[tile[0], tile[1]]];
      m.play(0, 0, side);
      expect(m.result!.reason).toBe('kabes');
      expect(m.scores[0]).toBe(8);
    }
  });
  it('isKabes truth table', () => {
    expect(isKabes([6, 2], [6, 2])).toBe(true);
    expect(isKabes([6, 2], [2, 6])).toBe(true);
    expect(isKabes([6, 2], [2, 2])).toBe(false);
    expect(isKabes([6, 2], [6, 6])).toBe(false);
    expect(isKabes([6, 2], [6, 3])).toBe(false);
    expect(isKabes([3, 3], [3, 3])).toBe(false);
  });
  it('blocked: lowest pip total wins 4 points', () => {
    const m = new Match({ players: 2, mode: 'pwen', target: 30, rng });
    m.hands = [[[0, 1]], [[6, 6]]];
    (m as unknown as { blocked: () => void }).blocked();
    expect(m.result!.winner).toBe(0);
    expect(m.scores).toEqual([4, 0]);
  });
  it('blocked tie: no winner, no points, round not counted', () => {
    const m = new Match({ players: 2, mode: 'pati', target: 3, rng });
    m.hands = [[[0, 2]], [[1, 1]]];
    (m as unknown as { blocked: () => void }).blocked();
    expect(m.result!.winner).toBeNull();
    expect(m.scores).toEqual([0, 0]);
    expect(m.starter).toBeNull();
  });
  it('totals are revealed at round end', () => {
    const m = new Match({ players: 2, mode: 'pwen', target: 30, rng });
    m.hands = [[[0, 1], [2, 2]], [[6, 6]]];
    (m as unknown as { blocked: () => void }).blocked();
    expect(m.result!.totals).toEqual([5, 12]);
    expect(handPoints(m.result!.hands[1]!)).toBe(12);
  });
});

describe('match modes', () => {
  const run = (n: 2 | 4, target: number, wins: number[]) => {
    const m = new Match({ players: n, mode: 'pati', target, rng });
    for (const w of wins) { expect(m.winner).toBeNull(); m.endRound(w, 'tonbe'); }
    return m.winner;
  };
  it('N=3, 2-0 → early clinch', () => expect(run(2, 3, [0, 0])).toBe(0));
  it('N=2, 1-1 → one more round', () => expect(run(2, 2, [0, 1, 1])).toBe(1));
  it('4 players N=3, 1-1-1-0 → keep playing', () => expect(run(4, 3, [0, 1, 2, 2])).toBe(2));
  it('N=1', () => expect(run(2, 1, [1])).toBe(1));
  it('N=5: 2-1 keeps going, 3-1 clinches', () => {
    const m = new Match({ players: 2, mode: 'pati', target: 5, rng });
    for (const w of [0, 0, 1]) m.endRound(w, 'tonbe');
    expect(m.winner).toBeNull();
    m.endRound(0, 'tonbe');
    expect(m.winner).toBe(0);
  });
  it('points mode: first to reach target wins, points ignored in pati mode', () => {
    const m = new Match({ players: 2, mode: 'pwen', target: 10, rng });
    m.endRound(0, 'kabes');
    expect(m.winner).toBeNull();
    m.endRound(1, 'doub');
    m.endRound(0, 'tonbe');
    expect(m.winner).toBe(0);
    expect(m.scores).toEqual([10, 4]);
    const p = new Match({ players: 2, mode: 'pati', target: 3, rng });
    p.endRound(0, 'kabes');
    expect(p.scores[0]).toBe(1);
  });
  it('rejects invalid targets', () => {
    expect(() => new Match({ players: 2, mode: 'pati', target: 0, rng })).toThrow();
    expect(() => new Match({ players: 2, mode: 'pati', target: 16, rng })).toThrow();
    expect(() => new Match({ players: 2, mode: 'pati', target: 2.5, rng })).toThrow();
    expect(() => new Match({ players: 2, mode: 'pwen', target: 4, rng })).toThrow();
    expect(() => new Match({ players: 2, mode: 'pwen', target: 201, rng })).toThrow();
  });
  it('accepts custom targets inside the limits', () => {
    expect(() => new Match({ players: 2, mode: 'pati', target: 4, rng })).not.toThrow();
    expect(() => new Match({ players: 4, mode: 'pati', target: 15, rng })).not.toThrow();
    expect(() => new Match({ players: 2, mode: 'pwen', target: 15, rng })).not.toThrow();
    expect(() => new Match({ players: 2, mode: 'pwen', target: 200, rng })).not.toThrow();
  });
});

describe('fair play', () => {
  it('a player view never contains other hands or the stock', () => {
    const m = new Match({ players: 2, mode: 'pati', target: 3, rng });
    const v = m.viewFor(0);
    const json = JSON.stringify(v);
    expect(v.hand).toHaveLength(7);
    expect(typeof v.stock).toBe('number');
    for (const t of m.hands[1]!) expect(v.hand.map(key)).not.toContain(key(t));
    expect(json).not.toContain('"hands"');
  });
  it('rejects moves out of turn and illegal moves', () => {
    const m = new Match({ players: 4, mode: 'pati', target: 3, rng });
    const other = (m.turn + 1) % 4;
    expect(() => m.play(other, 0, 'R')).toThrow();
    const bad = m.hands[m.turn]!.findIndex(t => !(t[0] === 6 && t[1] === 6));
    expect(() => m.play(m.turn, bad, 'R')).toThrow();
  });
});

describe('layout', () => {
  it('tiles never overlap nor leave the felt, for many widths', () => {
    for (let k = 0; k < 1500; k++) {
      const W = 8 + (k % 14);
      const m = new Match({ players: k % 2 ? 2 : 4, mode: 'pati', target: 1, rng });
      for (;;) {
        if (m.result) break;
        const moves = m.legalMoves(m.turn);
        if (moves.length) { const x = moves[Math.floor(Math.random() * moves.length)]!; m.play(m.turn, x.i, x.side); }
        else m.draw(m.turn);
        const pos = layout(m.chain, m.first, W);
        if (pos.filter(Boolean).length !== m.chain.length) throw new Error('missing tile');
        for (const p of pos) if (p.x < 0 || p.x + p.w > W) throw new Error(`off felt W=${W}`);
        for (let i = 0; i < pos.length; i++) for (let j = i + 1; j < pos.length; j++) {
          const a = pos[i]!, b = pos[j]!;
          const overlap = a.x < b.x + b.w - 1e-9 && b.x < a.x + a.w - 1e-9 && a.y < b.y + b.h - 1e-9 && b.y < a.y + a.h - 1e-9;
          if (overlap) throw new Error(`overlap W=${W} tiles ${i},${j}`);
        }
      }
    }
  });
});

describe('timer auto-play', () => {
  it('autoMove always makes progress until the match ends', () => {
    for (let k = 0; k < 300; k++) {
      const m = new Match({ players: k % 2 ? 2 : 4, mode: 'pwen', target: 20, rng });
      let steps = 0;
      while (m.winner === null) {
        if (++steps > 5000) throw new Error('stuck');
        if (m.result) { m.deal(); continue; }
        const before = JSON.stringify([m.turn, m.chain.length, m.stock.length]);
        m.autoMove(m.turn);
        if (!m.result && JSON.stringify([m.turn, m.chain.length, m.stock.length]) === before) throw new Error('no progress');
      }
    }
  });
});

describe('legalMovesFor', () => {
  it('matches Match.legalMoves', async () => {
    const { legalMovesFor } = await import('../src/index');
    for (let k = 0; k < 200; k++) {
      const m = new Match({ players: 2, mode: 'pati', target: 1, rng });
      while (!m.result) {
        expect(legalMovesFor(m.hands[m.turn]!, m.chain, m.opening)).toEqual(m.legalMoves(m.turn));
        m.autoMove(m.turn);
      }
    }
  });
});
