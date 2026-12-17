// Tize Pari rules engine (Haitian domino). Pure TypeScript, no Node-only imports,
// so the server, the tests and the client (for layout only) can share it.
// The client never decides an outcome: only the server instantiates Match.

export type Tile = [number, number];
export type Side = 'L' | 'R';
export type Mode = 'pati' | 'pwen';
export type Finish = 'tonbe' | 'doub' | 'kabes' | 'bloke';
export interface Move { i: number; side: Side }

export const POINTS: Record<Finish, number> = { tonbe: 2, doub: 4, kabes: 8, bloke: 4 };
/** Quick choices shown in the app. Any whole number inside the limits below is allowed. */
export const PATI_TARGETS = [1, 2, 3, 5, 7] as const;
export const PWEN_TARGETS = [10, 20, 30, 50, 100] as const;
/** Custom target limits (same limits in supabase/schema.sql). */
export const TARGET_LIMITS = { pati: [1, 15], pwen: [5, 200] } as const;
export const validTarget = (mode: 'pati' | 'pwen', target: number) =>
  Number.isInteger(target) && target >= TARGET_LIMITS[mode][0] && target <= TARGET_LIMITS[mode][1];

export const pips = (t: Tile) => t[0] + t[1];
export const isDouble = (t: Tile) => t[0] === t[1];
/** 2 kabès: the last tile is not a double and its two halves fit the two ends, one each. */
export const isKabes = ([a, b]: Tile, [e0, e1]: readonly [number, number]) =>
  a !== b && ((a === e0 && b === e1) || (a === e1 && b === e0));
export const handPoints = (h: Tile[]) => h.reduce((s, t) => s + pips(t), 0);

/** Returns an integer in [0, n). Must be cryptographically secure on the server. */
export type Rng = (n: number) => number;

export const webCryptoRng: Rng = n => {
  // Rejection sampling to avoid modulo bias.
  const max = Math.floor(0x100000000 / n) * n;
  const buf = new Uint32Array(1);
  for (;;) {
    globalThis.crypto.getRandomValues(buf);
    if (buf[0]! < max) return buf[0]! % n;
  }
};

export function fullSet(): Tile[] {
  const set: Tile[] = [];
  for (let a = 0; a <= 6; a++) for (let b = a; b <= 6; b++) set.push([a, b]);
  return set;
}

export function shuffledSet(rng: Rng): Tile[] {
  const set = fullSet();
  for (let i = set.length - 1; i > 0; i--) {
    const j = rng(i + 1);
    [set[i], set[j]] = [set[j]!, set[i]!];
  }
  return set;
}

export interface RoundResult {
  winner: number | null; // null = tied blocked round (not counted)
  reason: Finish;
  gained: number;
  hands: Tile[][];
  totals: number[];
}

export interface MatchOptions {
  players: 2 | 4;
  mode: Mode;
  target: number;
  /** 2 players: draw from the stock when stuck (default true). Otherwise just pass. */
  twoPlayerDraw?: boolean;
  rng?: Rng;
}

export class Match {
  readonly n: 2 | 4;
  readonly mode: Mode;
  readonly target: number;
  readonly twoPlayerDraw: boolean;
  private readonly rng: Rng;

  scores: number[];
  kabes: number[];
  round = 0;
  starter: number | null = null;
  winner: number | null = null;

  hands: Tile[][] = [];
  stock: Tile[] = [];
  chain: Tile[] = [];
  /** Index in `chain` of the very first tile placed (the layout grows from it). */
  first = 0;
  turn = 0;
  passes = 0;
  /** Seats that passed since the last tile was played. */
  passed: number[] = [];
  opening: Tile | null = null;
  result: RoundResult | null = null;

  constructor(o: MatchOptions) {
    if (o.players !== 2 && o.players !== 4) throw new Error('2 oswa 4 jwè');
    if (!validTarget(o.mode, o.target)) throw new Error('Objektif la pa bon');
    this.n = o.players;
    this.mode = o.mode;
    this.target = o.target;
    this.twoPlayerDraw = o.twoPlayerDraw ?? true;
    this.rng = o.rng ?? webCryptoRng;
    this.scores = Array(this.n).fill(0);
    this.kabes = Array(this.n).fill(0);
    this.deal();
  }

  deal(): void {
    if (this.winner !== null) throw new Error('Match la fini');
    const set = shuffledSet(this.rng);
    this.hands = Array.from({ length: this.n }, () => set.splice(0, 7));
    // 4 players: no tiles left. 2 players: 14 tiles form the stock (or sit out when drawing is off).
    this.stock = this.n === 2 && this.twoPlayerDraw ? set : [];
    this.chain = [];
    this.first = 0;
    this.passes = 0;
    this.passed = [];
    this.result = null;
    this.opening = null;
    this.round++;
    if (this.starter === null) {
      // Highest double starts and must play it; otherwise the highest-pip tile.
      const rank = (t: Tile) => (isDouble(t) ? 100 : 0) + pips(t);
      let best = -1;
      this.hands.forEach((h, i) => h.forEach(t => {
        if (rank(t) > best) { best = rank(t); this.turn = i; this.opening = t; }
      }));
    } else {
      this.turn = this.starter;
    }
  }

  ends(): [number, number] | null {
    if (!this.chain.length) return null;
    return [this.chain[0]![0], this.chain[this.chain.length - 1]![1]];
  }

  legalMoves(p: number): Move[] {
    const hand = this.hands[p];
    if (!hand || this.result) return [];
    const ends = this.ends();
    const moves: Move[] = [];
    hand.forEach((t, i) => {
      if (!ends) {
        if (!this.opening || (t[0] === this.opening[0] && t[1] === this.opening[1])) moves.push({ i, side: 'R' });
        return;
      }
      if (t.includes(ends[0])) moves.push({ i, side: 'L' });
      if (t.includes(ends[1])) moves.push({ i, side: 'R' });
    });
    return moves;
  }

  canDraw(p: number): boolean {
    return !this.result && this.winner === null && p === this.turn && this.stock.length > 0 && !this.legalMoves(p).length;
  }

  play(p: number, i: number, side: Side): void {
    if (this.result || this.winner !== null || p !== this.turn) throw new Error('Se pa tou pa w');
    const moves = this.legalMoves(p);
    if (!moves.some(m => m.i === i && m.side === side)) throw new Error('Kou sa a pa posib');
    const hand = this.hands[p]!;
    const tile = hand[i]!;
    const ends = this.ends();
    // 2 kabès is decided BEFORE the tile leaves the hand and the ends change.
    // Each half must fit a DIFFERENT end: 6/2 on ends 6 and 2 is 2 kabès. If only one half
    // fits both ends (6/2 on ends 2 and 2), it is a plain tonbe. A double is never 2 kabès.
    const kabes = hand.length === 1 && !!ends && isKabes(tile, ends);
    const [a, b] = hand.splice(i, 1)[0]!;
    if (!ends) this.chain.push([a, b]);
    else if (side === 'L') { this.chain.unshift(b === ends[0] ? [a, b] : [b, a]); this.first++; }
    else this.chain.push(a === ends[1] ? [a, b] : [b, a]);
    this.opening = null;
    this.passes = 0;
    this.passed = [];
    if (!hand.length) return this.endRound(p, kabes ? 'kabes' : a === b ? 'doub' : 'tonbe');
    this.advance();
  }

  draw(p: number): void {
    if (!this.canDraw(p)) throw new Error('Ou pa ka pran domino kounye a');
    this.hands[p]!.push(this.stock.pop()!);
    if (!this.legalMoves(p).length && !this.stock.length) {
      this.passes++;
      this.passed.push(p);
      this.advance();
    }
  }

  /** Timer expiry: the server plays the first legal tile, or draws, or passes. */
  autoMove(p: number): void {
    if (this.result || p !== this.turn) return;
    while (this.canDraw(p)) this.draw(p); // may auto-pass when the stock runs out
    if (this.result || p !== this.turn) return;
    const moves = this.legalMoves(p);
    if (moves.length) this.play(p, moves[0]!.i, moves[0]!.side);
  }

  /** Move to the next seat, auto-passing anyone who cannot play nor draw. */
  private advance(): void {
    for (;;) {
      if (this.passes >= this.n) return this.blocked();
      this.turn = (this.turn + 1) % this.n;
      if (this.legalMoves(this.turn).length || this.stock.length) return;
      this.passes++;
      this.passed.push(this.turn);
    }
  }

  private blocked(): void {
    const totals = this.hands.map(handPoints);
    const low = Math.min(...totals);
    const best = totals.flatMap((v, i) => (v === low ? [i] : []));
    this.endRound(best.length === 1 ? best[0]! : null, 'bloke');
  }

  /** Public for tests. */
  endRound(w: number | null, reason: Finish): void {
    let gained = 0;
    if (w !== null) {
      gained = this.mode === 'pwen' ? POINTS[reason] : 1;
      this.scores[w]! += gained;
      if (reason === 'kabes') this.kabes[w]!++;
      if (this.mode === 'pwen') {
        if (this.scores[w]! >= this.target) this.winner = w;
      } else {
        const sorted = [...this.scores].sort((x, y) => y - x);
        const top = sorted[0]!, second = sorted[1]!;
        const played = this.scores.reduce((s, v) => s + v, 0);
        if (top > second + Math.max(0, this.target - played)) this.winner = this.scores.indexOf(top);
      }
    }
    this.starter = w; // null after a tied block: highest double opens the re-deal
    this.result = { winner: w, reason, gained, hands: this.hands.map(h => h.map(t => [...t] as Tile)), totals: this.hands.map(handPoints) };
  }

  /** What one seat is allowed to see. Never includes other hands or the stock. */
  viewFor(seat: number): PlayerView {
    return {
      seat,
      round: this.round,
      hand: (this.hands[seat] ?? []).map(t => [...t] as Tile),
      counts: this.hands.map(h => h.length),
      chain: this.chain.map(t => [...t] as Tile),
      first: this.first,
      turn: this.turn,
      stock: this.stock.length,
      scores: [...this.scores],
      moves: this.turn === seat && !this.result ? this.legalMoves(seat) : [],
      canDraw: this.canDraw(seat),
      passed: [...this.passed],
      result: this.result,
      winner: this.winner,
    };
  }
}

export interface PlayerView {
  seat: number;
  round: number;
  hand: Tile[];
  counts: number[];
  chain: Tile[];
  first: number;
  turn: number;
  stock: number;
  scores: number[];
  moves: Move[];
  canDraw: boolean;
  passed: number[];
  result: RoundResult | null;
  winner: number | null;
}

// ---------------------------------------------------------------------------
// Board layout: the chain starts in the middle and, when an arm reaches the
// edge of the felt, it turns the corner and continues the other way.
// Units: a half-tile is 1×1. W = felt width in half-tile units.
// ---------------------------------------------------------------------------
export interface Placed { d: Tile; x: number; y: number; w: number; h: number }

export function layout(chain: Tile[], first: number, W: number): Placed[] {
  const out: Placed[] = [];
  if (!chain.length) return out;
  const start = chain[first]!;
  const dbl = (d: Tile) => d[0] === d[1];
  const x0 = Math.floor(W / 2) - 1;
  out[first] = dbl(start) ? { d: start, x: x0, y: -0.5, w: 1, h: 2 } : { d: start, x: x0, y: 0, w: 2, h: 1 };
  // sy = 1: right arm, goes down when it turns; sy = -1: left arm, goes up.
  for (const sy of [1, -1] as const) {
    let dir = sy;
    let y = 0;
    let wasDbl = dbl(start);
    let col = sy === 1 && !dbl(start) ? x0 + 1 : x0; // last occupied column of this arm
    for (let n = first + sy; n >= 0 && n < chain.length; n += sy) {
      const [a, b] = chain[n]!;
      const len = a === b ? 1 : 2;
      const near = sy === 1 ? a : b;
      const far = sy === 1 ? b : a;
      const room = dir === 1 ? W - 1 - col : col;
      if (room >= len) {
        const x = dir === 1 ? col + 1 : col - len;
        out[n] = { d: dir === 1 ? [near, far] : [far, near], x, y: len === 1 ? y - 0.5 : y, w: len, h: len === 1 ? 2 : 1 };
        col += dir * len;
        wasDbl = len === 1;
      } else {
        // Turn the corner: one vertical tile under (or above) the last column.
        const gap = wasDbl ? 0.5 : 0;
        const top = sy === 1 ? y + 1 + gap : y - 2 - gap;
        out[n] = { d: sy === 1 ? [near, far] : [far, near], x: col, y: top, w: 1, h: 2 };
        y += sy * (2 + gap);
        dir = -dir as 1 | -1;
        wasDbl = false;
      }
    }
  }
  return out;
}

/** Legal moves for a hand, without a Match instance (used by the app to enable tiles; the database re-checks). */
export function legalMovesFor(hand: Tile[], chain: Tile[], opening: Tile | null): Move[] {
  const moves: Move[] = [];
  const ends: [number, number] | null = chain.length ? [chain[0]![0], chain[chain.length - 1]![1]] : null;
  hand.forEach((t, i) => {
    if (!ends) {
      if (!opening || (t[0] === opening[0] && t[1] === opening[1])) moves.push({ i, side: 'R' });
      return;
    }
    if (t.includes(ends[0])) moves.push({ i, side: 'L' });
    if (t.includes(ends[1])) moves.push({ i, side: 'R' });
  });
  return moves;
}
