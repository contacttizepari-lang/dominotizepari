-- =============================================================================
-- patch-18-champion-badge.sql  (run AFTER patch-17-championships.sql, in the Supabase SQL Editor)
-- Brown (2026-12-19): the winner of a championship gets the "Chanpyon" badge for 1 month.
--
-- * Given automatically when the final ends (no payment). Length = setting champ_badge_days (30).
-- * Winning again while the badge is active adds another month to the end date.
-- * profiles.champion_until (active while in the future) and profiles.champion_wins (titles won).
-- * pro_lookup() now also says who is champion (champ_ids, champ_names), so the app shows the badge
--   next to the name everywhere the Pro badge appears.
-- Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists champion_until timestamptz;
alter table public.profiles add column if not exists champion_wins integer not null default 0;
insert into public.settings(key, value) values ('champ_badge_days', '30') on conflict (key) do nothing;

-- Champions of championships that ended before this patch get their month too (from the final).
update public.profiles p set champion_wins = x.n,
  champion_until = greatest(coalesce(p.champion_until, x.last_win), x.last_win + interval '30 days')
from (select winner_id, count(*)::int n, max(ended_at) last_win from public.championships
      where status = 'finished' and winner_id is not null group by winner_id) x
where p.id = x.winner_id and p.champion_wins = 0;

-- Winner goes on. After the final: pay the winner and the 2nd, the platform keeps the rake.
create or replace function public._champ_advance(p_match bigint, p_winner uuid, p_loser uuid, p_forfeit text)
returns void language plpgsql security definer set search_path = public as $$
declare c public.championships; m public.championship_matches; sib public.championship_matches; v_next bigint;
begin
  select * into m from public.championship_matches where id = p_match;
  select * into c from public.championships where id = m.champ_id for update;   -- one match at a time per championship
  select * into m from public.championship_matches where id = p_match for update;
  if m.status not in ('waiting','playing') or c.status <> 'running' then return; end if;
  update public.championship_matches set status = 'done', winner_id = p_winner, loser_id = p_loser, forfeit = p_forfeit,
    finished_at = now(), deadline = null where id = p_match;
  update public.championship_entries set eliminated_round = m.round where champ_id = c.id and user_id = p_loser;

  if m.round >= public._champ_rounds(c.size) then
    if c.prize_first > 0 then perform public._ledger_move(p_winner, c.prize_first, 'win', 'chanpyona', null, null, c.name, null); end if;
    if c.prize_second > 0 then perform public._ledger_move(p_loser, c.prize_second, 'win', 'chanpyona 2em', null, null, c.name, null); end if;
    update public.championship_entries set status = 'settled' where champ_id = c.id and status = 'held';
    update public.championship_entries set place = 1 where champ_id = c.id and user_id = p_winner;
    update public.championship_entries set place = 2 where champ_id = c.id and user_id = p_loser;
    update public.championships set status = 'finished', winner_id = p_winner, second_id = p_loser, ended_at = now(),
      version = version + 1 where id = c.id;
    -- Champion badge: one month (champ_badge_days), added to the end date if he is already champion.
    update public.profiles set champion_wins = champion_wins + 1,
      champion_until = greatest(coalesce(champion_until, now()), now()) + make_interval(days => public.setting_int('champ_badge_days', 30)::int)
    where id = p_winner;
    return;
  end if;

  select * into sib from public.championship_matches where champ_id = c.id and round = m.round and slot = (m.slot # 1);
  if found and sib.status = 'done' then
    insert into public.championship_matches(champ_id, round, slot, p1, p2)
      values (c.id, m.round + 1, m.slot / 2,
              case when m.slot % 2 = 0 then p_winner else sib.winner_id end,
              case when m.slot % 2 = 0 then sib.winner_id else p_winner end)
      returning id into v_next;
    perform public._champ_open_match(v_next);
    update public.championships set current_round = greatest(current_round, m.round + 1) where id = c.id;
  end if;
  update public.championships set version = version + 1 where id = c.id;
end $$;

create or replace function public.pro_lookup(p_ids uuid[] default '{}', p_names text[] default '{}')
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  if coalesce(array_length(p_ids, 1), 0) + coalesce(array_length(p_names, 1), 0) > 300 then raise exception 'too_many'; end if;
  return jsonb_build_object(
    'ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.pro_until > now() and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.pro_until > now() and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb),
    'champ_ids', coalesce((select jsonb_agg(p.id) from public.profiles p
                     where p.champion_until > now() and not p.suspended and p.id = any(coalesce(p_ids, '{}'))), '[]'::jsonb),
    'champ_names', coalesce((select jsonb_agg(p.name::text) from public.profiles p
                       where p.champion_until > now() and not p.suspended and p.name = any(coalesce(p_names, '{}')::citext[])), '[]'::jsonb));
end $$;

revoke execute on function public._champ_advance(bigint, uuid, uuid, text) from public, anon, authenticated;
revoke execute on function public.pro_lookup(uuid[], text[]) from public, anon;
grant execute on function public.pro_lookup(uuid[], text[]) to authenticated;
