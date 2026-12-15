-- =============================================================================
-- patch-07-friends.sql  (run AFTER patch-06-demo.sql, in the Supabase SQL Editor)
-- Friends, who is online, and table invitations.
--
-- * friendships: one row per pair of players (user_a < user_b). Status pending,
--   accepted, declined or removed. Rows are never deleted (Realtime would show the
--   deleted key to everyone), they only change status.
-- * presence: last time each player's app said "I'm here" (heartbeat every ~45 s).
--   A player is online if seen in the last 90 s. Only accepted friends see it.
-- * table_invites: a seated player invites a friend to a waiting table. The friend
--   accepts (joins the table, normal stake rules) or declines.
-- Nothing here moves tokens: joining goes through the same table_join as the lobby.
-- Safe to run more than once.
-- =============================================================================

create table if not exists public.friendships (
  user_a     uuid not null references public.profiles(id) on delete cascade,
  user_b     uuid not null references public.profiles(id) on delete cascade,
  requester  uuid not null references public.profiles(id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending','accepted','declined','removed')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  primary key (user_a, user_b),
  check (user_a < user_b),
  check (requester in (user_a, user_b))
);
create index if not exists friendships_b_idx on public.friendships (user_b);

create table if not exists public.presence (
  user_id   uuid primary key references public.profiles(id) on delete cascade,
  last_seen timestamptz not null default now()
);

create table if not exists public.table_invites (
  id         bigint generated always as identity primary key,
  table_id   uuid not null references public.game_tables(id) on delete cascade,
  from_user  uuid not null references public.profiles(id) on delete cascade,
  to_user    uuid not null references public.profiles(id) on delete cascade,
  status     text not null default 'pending' check (status in ('pending','accepted','declined')),
  created_at timestamptz not null default now(),
  check (from_user <> to_user)
);
create index if not exists table_invites_to_idx on public.table_invites (to_user, status, created_at desc);
create index if not exists table_invites_from_idx on public.table_invites (from_user, created_at desc);

alter table public.friendships   enable row level security;
alter table public.presence      enable row level security;
alter table public.table_invites enable row level security;
-- Players read only rows they are part of (needed for live updates). Writes go through the functions below.
drop policy if exists friendships_select_own on public.friendships;
create policy friendships_select_own on public.friendships for select to authenticated using (auth.uid() in (user_a, user_b));
drop policy if exists invites_select_own on public.table_invites;
create policy invites_select_own on public.table_invites for select to authenticated using (auth.uid() in (from_user, to_user));
-- presence: no policy, so nobody reads it directly. friends_list() shows it to friends only.
revoke all on public.friendships, public.presence, public.table_invites from anon, authenticated;
grant select on public.friendships, public.table_invites to authenticated;

do $$ begin
  alter publication supabase_realtime add table public.friendships;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;
do $$ begin
  alter publication supabase_realtime add table public.table_invites;
exception when duplicate_object then null; when undefined_object then raise notice 'supabase_realtime publication not found';
end $$;

-- ---------------------------------------------------------------------------
-- Presence
-- ---------------------------------------------------------------------------
create or replace function public.heartbeat()
returns void language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  insert into public.presence (user_id, last_seen) values (auth.uid(), now())
    on conflict (user_id) do update set last_seen = now();
end $$;

-- On log out: show offline right away.
create or replace function public.presence_off()
returns void language plpgsql security definer set search_path = public as $$
begin
  update public.presence set last_seen = now() - interval '91 seconds' where user_id = auth.uid();
end $$;

create or replace function public._is_online(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select last_seen > now() - interval '90 seconds' from public.presence where user_id = p_user), false);
$$;

-- ---------------------------------------------------------------------------
-- Friends
-- ---------------------------------------------------------------------------
-- Find players by the start of their name (names only, 10 at most).
create or replace function public.player_search(p_q text)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); q text := btrim(coalesce(p_q, ''));
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if char_length(q) < 2 then return; end if;
  q := replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_');
  return query select jsonb_build_object('name', p.name,
      'relation', case when f.status = 'accepted' then 'friend'
                       when f.status = 'pending' and f.requester = me then 'outgoing'
                       when f.status = 'pending' then 'incoming' else 'none' end)
    from public.profiles p
    left join public.friendships f on f.user_a = least(me, p.id) and f.user_b = greatest(me, p.id)
    where p.id <> me and not p.suspended and p.name::text ilike q || '%'
    order by char_length(p.name), p.name limit 10;
end $$;

create or replace function public.friend_request(p_name text)
returns text language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); other uuid; f public.friendships; a uuid; b uuid;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if exists (select 1 from public.profiles where id = me and suspended) then raise exception 'account_suspended'; end if;
  select id into other from public.profiles where name = btrim(coalesce(p_name, ''))::citext and not suspended;
  if other is null then raise exception 'player_not_found'; end if;
  if other = me then raise exception 'cannot_friend_self'; end if;
  a := least(me, other); b := greatest(me, other);
  select * into f from public.friendships where user_a = a and user_b = b for update;
  if found then
    if f.status = 'accepted' then raise exception 'already_friends'; end if;
    if f.status = 'pending' and f.requester = me then raise exception 'friend_request_pending'; end if;
    if f.status = 'pending' then   -- they already asked me: accept
      update public.friendships set status = 'accepted', updated_at = now() where user_a = a and user_b = b;
      return 'accepted';
    end if;
    -- After a refusal, the same person waits 7 days before asking again.
    if f.status = 'declined' and f.requester = me and f.updated_at > now() - interval '7 days' then
      raise exception 'friend_request_wait';
    end if;
  end if;
  if (select count(*) from public.friendships where requester = me and status = 'pending') >= 30 then
    raise exception 'too_many_requests';
  end if;
  if (select count(*) from public.friendships where me in (user_a, user_b) and status = 'accepted') >= 500 then
    raise exception 'too_many_friends';
  end if;
  insert into public.friendships (user_a, user_b, requester, status)
    values (a, b, me, 'pending')
    on conflict (user_a, user_b) do update set requester = me, status = 'pending', created_at = now(), updated_at = now();
  return 'pending';
end $$;

create or replace function public.friend_respond(p_user uuid, p_accept boolean)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  update public.friendships set status = case when p_accept then 'accepted' else 'declined' end, updated_at = now()
    where user_a = least(me, p_user) and user_b = greatest(me, p_user) and status = 'pending' and requester <> me;
  if not found then raise exception 'friend_request_not_found'; end if;
end $$;

-- Remove a friend, or cancel a request I sent.
create or replace function public.friend_remove(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  update public.friendships set status = 'removed', updated_at = now()
    where user_a = least(me, p_user) and user_b = greatest(me, p_user)
      and (status = 'accepted' or (status = 'pending' and requester = me));
end $$;

-- My friends and requests. Online status and current table are shown to accepted friends only.
create or replace function public.friends_list()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name,
      'status', case when f.status = 'accepted' then 'friend' when f.requester = me then 'outgoing' else 'incoming' end,
      'online', f.status = 'accepted' and public._is_online(p.id),
      'last_seen', case when f.status = 'accepted' then (select last_seen from public.presence where user_id = p.id) end,
      'table', case when f.status = 'accepted' then (
        select jsonb_build_object('id', t.id, 'status', t.status, 'size', t.size, 'mode', t.mode, 'target', t.target,
                                  'stake', t.stake, 'is_demo', t.is_demo,
                                  'seated', (select count(*) from public.table_seats x where x.table_id = t.id))
        from public.table_seats s join public.game_tables t on t.id = s.table_id
        where s.user_id = p.id and s.status = 'held' and t.status in ('waiting','playing') limit 1) end,
      'since', f.updated_at)
  from public.friendships f
  join public.profiles p on p.id = case when f.user_a = me then f.user_b else f.user_a end
  where me in (f.user_a, f.user_b) and f.status in ('accepted','pending')
  order by (f.status = 'pending' and f.requester <> me) desc,
           (f.status = 'accepted' and public._is_online(p.id)) desc, p.name;
end $$;

-- ---------------------------------------------------------------------------
-- Table invitations
-- ---------------------------------------------------------------------------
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
  if not exists (select 1 from public.friendships where user_a = least(me, p_friend) and user_b = greatest(me, p_friend) and status = 'accepted') then
    raise exception 'not_friends';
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

-- Invitations waiting for me (tables still open, last 15 minutes).
create or replace function public.my_invites()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object('id', i.id, 'table_id', t.id, 'from', p.name, 'size', t.size, 'mode', t.mode,
                            'target', t.target, 'stake', t.stake, 'is_demo', t.is_demo,
                            'seated', (select count(*) from public.table_seats x where x.table_id = t.id),
                            'created_at', i.created_at)
  from public.table_invites i
  join public.game_tables t on t.id = i.table_id
  join public.profiles p on p.id = i.from_user
  where i.to_user = auth.uid() and i.status = 'pending' and t.status = 'waiting'
    and i.created_at > now() - interval '15 minutes'
  order by i.created_at desc limit 10;
end $$;

-- Accept = join the table (same checks and stake as the lobby). Returns the table id.
create or replace function public.invite_respond(p_invite bigint, p_accept boolean)
returns uuid language plpgsql security definer set search_path = public as $$
declare i public.table_invites;
begin
  if auth.uid() is null then raise exception 'not_authenticated'; end if;
  select * into i from public.table_invites where id = p_invite and to_user = auth.uid() for update;
  if not found or i.status <> 'pending' then raise exception 'invite_not_found'; end if;
  if not p_accept then
    update public.table_invites set status = 'declined' where id = p_invite;
    return null;
  end if;
  perform public.table_join(i.table_id);
  update public.table_invites set status = 'accepted' where id = p_invite;
  return i.table_id;
end $$;

revoke execute on function public._is_online(uuid) from public, anon, authenticated;
revoke execute on function public.heartbeat(), public.presence_off(), public.player_search(text), public.friend_request(text),
  public.friend_respond(uuid, boolean), public.friend_remove(uuid), public.friends_list(),
  public.table_invite(uuid, uuid), public.my_invites(), public.invite_respond(bigint, boolean) from public, anon;
grant execute on function public.heartbeat(), public.presence_off(), public.player_search(text), public.friend_request(text),
  public.friend_respond(uuid, boolean), public.friend_remove(uuid), public.friends_list(),
  public.table_invite(uuid, uuid), public.my_invites(), public.invite_respond(bigint, boolean) to authenticated;
