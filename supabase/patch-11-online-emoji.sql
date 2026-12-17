-- =============================================================================
-- patch-11-online-emoji.sql  (run AFTER patch-10-kabes.sql, in the Supabase SQL Editor)
-- 1. Everyone can see who is online (not only friends) and invite them to a table.
--    A player can hide themself (profiles.show_online = false, in their profile).
--    Non-friends can only be invited while they are online; the 20-invites-per-10-minutes limit stays.
-- 2. Emoji at the table: a seated player sends one of 16 fixed emoji; the others see it
--    next to that player's seat. Max 1 every 1.5 s and 15 per minute per player.
-- Nothing here moves tokens. Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists show_online boolean not null default true;

-- Players online now (seen in the last 90 s), visible ones only, friends first.
create or replace function public.online_players(p_q text default '')
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); q text := btrim(coalesce(p_q, ''));
begin
  if me is null then raise exception 'not_authenticated'; end if;
  q := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_');
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name, 'avatar', p.avatar_path, 'city', p.city,
      'relation', case when f.status = 'accepted' then 'friend'
                       when f.status = 'pending' and f.requester = me then 'outgoing'
                       when f.status = 'pending' then 'incoming' else 'none' end,
      'table', (select jsonb_build_object('id', t.id, 'status', t.status, 'size', t.size, 'mode', t.mode, 'target', t.target,
                                          'stake', t.stake, 'is_demo', t.is_demo,
                                          'seated', (select count(*) from public.table_seats x where x.table_id = t.id))
                from public.table_seats s join public.game_tables t on t.id = s.table_id
                where s.user_id = p.id and s.status = 'held' and t.status in ('waiting','playing') limit 1))
  from public.presence pr
  join public.profiles p on p.id = pr.user_id
  left join public.friendships f on f.user_a = least(me, p.id) and f.user_b = greatest(me, p.id)
  where pr.last_seen > now() - interval '90 seconds' and p.id <> me and p.show_online and not p.suspended
    and (q = '' or p.name::text ilike q || '%')
  order by (f.status = 'accepted') desc nulls last, p.name
  limit 100;
end $$;

create or replace function public.profile_set_show_online(p_show boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  update public.profiles set show_online = coalesce(p_show, true) where id = auth.uid();
end $$;

create or replace function public.table_invite(p_table uuid, p_friend uuid)
returns bigint language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); t public.game_tables; v_id bigint;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into t from public.game_tables where id = p_table;
  if not found or t.status <> 'waiting' then raise exception 'table_unavailable'; end if;
  if not exists (select 1 from public.table_seats where table_id = p_table and user_id = me and status = 'held') then
    raise exception 'not_seated';
  end if;
  -- Friends: any time. Other players: only while they are online and visible (not hidden, not suspended).
  if not exists (select 1 from public.friendships where user_a = least(me, p_friend) and user_b = greatest(me, p_friend) and status = 'accepted')
     and not exists (select 1 from public.profiles where id = p_friend and show_online and not suspended and public._is_online(id)) then
    raise exception 'player_offline';
  end if;
  if exists (select 1 from public.table_seats where table_id = p_table and user_id = p_friend) then raise exception 'friend_already_at_table'; end if;
  select id into v_id from public.table_invites where table_id = p_table and to_user = p_friend and status = 'pending';
  if v_id is not null then return v_id; end if;
  if (select count(*) from public.table_invites where from_user = me and created_at > now() - interval '10 minutes') >= 20 then
    raise exception 'too_many_invites';
  end if;
  insert into public.table_invites (table_id, from_user, to_user) values (p_table, me, p_friend) returning id into v_id;
  return v_id;
end $$;

-- ---------------------------------------------------------------------------
-- Emoji at the table
-- ---------------------------------------------------------------------------
create table if not exists public.table_emotes (
  id         bigint generated always as identity primary key,
  table_id   uuid not null references public.game_tables(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  seat       int not null,
  emoji      text not null,
  created_at timestamptz not null default now()
);
create index if not exists table_emotes_table_idx on public.table_emotes (table_id, created_at desc);
create index if not exists table_emotes_user_idx on public.table_emotes (user_id, created_at desc);
create index if not exists table_emotes_created_idx on public.table_emotes (created_at);
alter table public.table_emotes enable row level security;
-- Only players seated at that table receive its emoji.
drop policy if exists emotes_select_seated on public.table_emotes;
create policy emotes_select_seated on public.table_emotes for select to authenticated
  using (exists (select 1 from public.table_seats s where s.table_id = table_emotes.table_id and s.user_id = auth.uid()));
revoke all on public.table_emotes from anon, authenticated;
grant select on public.table_emotes to authenticated;
do $$ begin
  alter publication supabase_realtime add table public.table_emotes;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;

create or replace function public.table_emote(p_table uuid, p_emoji text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); v_seat int;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if p_emoji is null or not (p_emoji = any (array['👍','👏','😂','😎','😮','😱','😡','😭','🤔','🙏','💪','🔥','🎉','💯','👋','🤝'])) then
    raise exception 'emoji_invalid';
  end if;
  select s.seat into v_seat from public.table_seats s join public.game_tables t on t.id = s.table_id
    where s.table_id = p_table and s.user_id = me and s.status = 'held' and t.status in ('waiting','playing');
  if v_seat is null then raise exception 'not_seated'; end if;
  if exists (select 1 from public.table_emotes where user_id = me and created_at > now() - interval '1.5 seconds')
     or (select count(*) from public.table_emotes where user_id = me and created_at > now() - interval '1 minute') >= 15 then
    raise exception 'emoji_too_fast';
  end if;
  insert into public.table_emotes (table_id, user_id, seat, emoji) values (p_table, me, v_seat, p_emoji);
  -- Emoji are only for the moment: keep the table small.
  delete from public.table_emotes where id in (select id from public.table_emotes where created_at < now() - interval '1 day' limit 200);
end $$;

revoke execute on function public.online_players(text), public.profile_set_show_online(boolean), public.table_emote(uuid, text),
  public.table_invite(uuid, uuid) from public, anon;
grant execute on function public.online_players(text), public.profile_set_show_online(boolean), public.table_emote(uuid, text),
  public.table_invite(uuid, uuid) to authenticated;
