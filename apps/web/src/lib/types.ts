import type { Move, RoundResult, Tile } from '@tize/engine';

export interface TableView {
  id: string;
  size: 2 | 4;
  mode: 'pati' | 'pwen';
  target: number;
  stake: number;
  /** Demo table: stakes and prizes are demo tokens. */
  isDemo: boolean;
  /** Championship match table (patch-17): no stake at the table, anyone can watch. */
  championshipId: string | null;
  pot: number;
  prize: number;
  /** Your seat, or -1 when you are not seated. */
  seat: number;
  names: (string | null)[];
  deadline: number | null;
  revealUntil: number | null;
  status: 'waiting' | 'playing' | 'finished' | 'cancelled';
  finished: boolean;
  finish: string | null;
  rematch: { votes: number[]; tableId: string | null };
  started: boolean;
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

export interface LobbyTable {
  id: string; size: number; mode: 'pati' | 'pwen'; target: number; stake: number; names: (string | null)[]; is_demo?: boolean;
}
