-- =============================================================================
-- patch-10-kabes.sql  (run AFTER patch-09-admin-send.sql, in the Supabase SQL Editor)
-- Fix the 2 kabès rule.
--
-- 2 kabès = the last tile is not a double and its two halves fit the two ends, ONE EACH.
--   6/2 on ends 6 and 2  -> 2 kabès (8 points)
--   6/2 on ends 2 and 2  -> NOT 2 kabès: only the 2 fits, it is a plain tonbe (2 points)
-- The old setting "kabes_same_ends" no longer changes anything.
-- Only _play() changes. Matches in progress use the new rule from their next move.
-- Safe to run more than once.
-- =============================================================================

create or replace function public._play(p_table uuid, p_seat int, p_i int, p_side text)
returns void language plpgsql security definer set search_path = public as $$
declare t public.game_tables; h jsonb; tile jsonb; a int; b int; n int; e0 int; e1 int; v_kabes boolean := false; nt jsonb;
begin
  select * into t from public.game_tables where id = p_table for update;
  if t.status <> 'playing' or t.result is not null or t.turn <> p_seat then raise exception 'not_your_turn'; end if;
  h := public._hand(p_table, p_seat);
  if not exists (select 1 from jsonb_array_elements(public._legal(h, t.chain, t.opening)) m
                 where (m->>'i')::int = p_i and m->>'side' = p_side) then
    raise exception 'illegal_move';
  end if;
  tile := h->p_i; a := (tile->>0)::int; b := (tile->>1)::int;
  n := jsonb_array_length(t.chain);
  if n > 0 then e0 := (t.chain->0->>0)::int; e1 := (t.chain->(n-1)->>1)::int; end if;
  -- 2 kabès is decided BEFORE the tile leaves the hand and the ends change.
  -- Each half must fit a DIFFERENT end: 6/2 on ends 6 and 2 is 2 kabès. If only one half
  -- fits both ends (6/2 on ends 2 and 2), it is a plain tonbe. A double is never 2 kabès.
  if jsonb_array_length(h) = 1 and a <> b and n > 0 then
    v_kabes := (a = e0 and b = e1) or (a = e1 and b = e0);
  end if;
  h := h - p_i;
  if n = 0 then
    t.chain := jsonb_build_array(jsonb_build_array(a, b));
  elsif p_side = 'L' then
    nt := case when b = e0 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := jsonb_build_array(nt) || t.chain; t.first_idx := t.first_idx + 1;
  else
    nt := case when a = e1 then jsonb_build_array(a, b) else jsonb_build_array(b, a) end;
    t.chain := t.chain || jsonb_build_array(nt);
  end if;
  t.counts[p_seat + 1] := jsonb_array_length(h);
  update public.game_hands set tiles = h where table_id = p_table and seat = p_seat;
  update public.game_tables set chain = t.chain, first_idx = t.first_idx, counts = t.counts, opening = null,
    passes = 0, passed = '{}', version = version + 1 where id = p_table;
  if jsonb_array_length(h) = 0 then
    perform public._end_round(p_table, p_seat, case when v_kabes then 'kabes' when a = b then 'doub' else 'tonbe' end::public.finish_kind);
  else
    perform public._advance(p_table);
  end if;
end $$;

revoke execute on function public._play(uuid, int, int, text) from public, anon, authenticated;
