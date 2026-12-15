-- =============================================================================
-- patch-08-profile.sql  (run AFTER patch-07-friends.sql, in the Supabase SQL Editor)
-- Player profile: photo, change user name, city, short bio, phone.
--
-- * Photos go to the Storage bucket "avatars" (public read, 1 MB max, jpg/png/webp).
--   A player can only write inside the folder named with their own id.
-- * profile_update() checks every field on the server. The name can change once
--   every 30 days, and not while sitting at a table.
-- * admin_clear_profile() lets an admin remove a bad photo or bio (audited).
-- Nothing here moves tokens. Safe to run more than once.
-- =============================================================================

alter table public.profiles add column if not exists avatar_path text check (avatar_path is null or char_length(avatar_path) <= 120);
alter table public.profiles add column if not exists city text check (city is null or char_length(city) <= 40);
alter table public.profiles add column if not exists bio text check (bio is null or char_length(bio) <= 120);
alter table public.profiles add column if not exists name_changed_at timestamptz;

-- Storage bucket + rules (skipped on a plain Postgres test database without Supabase Storage).
do $$
begin
  if to_regclass('storage.buckets') is null then raise notice 'storage not found: avatars bucket skipped'; return; end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
    values ('avatars', 'avatars', true, 1048576, array['image/jpeg','image/png','image/webp'])
    on conflict (id) do update set public = true, file_size_limit = 1048576, allowed_mime_types = array['image/jpeg','image/png','image/webp'];
  drop policy if exists avatars_select_own on storage.objects;
  drop policy if exists avatars_insert_own on storage.objects;
  drop policy if exists avatars_update_own on storage.objects;
  drop policy if exists avatars_delete_own on storage.objects;
  create policy avatars_select_own on storage.objects for select to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_insert_own on storage.objects for insert to authenticated
    with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_update_own on storage.objects for update to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
  create policy avatars_delete_own on storage.objects for delete to authenticated
    using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
end $$;

-- Phone: "3712 3456", "509-3712-3456" or "+50937123456" -> "+50937123456". Empty -> null.
create or replace function public._normalize_phone(p text)
returns text language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p, ''), '[^0-9+]', '', 'g');
begin
  if d = '' then return null; end if;
  if d ~ '^[0-9]{8}$' then d := '+509' || d;
  elsif d ~ '^509[0-9]{8}$' then d := '+' || d;
  end if;
  if d !~ '^\+509[0-9]{8}$' then raise exception 'invalid_phone'; end if;
  return d;
end $$;

-- Clean free text: trim, no control characters, collapse spaces.
create or replace function public._clean_text(p text, p_max int)
returns text language sql immutable as $$
  select nullif(left(btrim(regexp_replace(regexp_replace(coalesce(p, ''), '[[:cntrl:]]', ' ', 'g'), '\s+', ' ', 'g')), p_max), '');
$$;

create or replace function public.profile_update(p_name text, p_city text default null, p_bio text default null, p_phone text default null)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid(); p public.profiles; v_name text := btrim(coalesce(p_name, '')); v_phone text;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  select * into p from public.profiles where id = me for update;
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if v_name is distinct from p.name::text then
    if v_name !~ '^[[:alnum:]_ ]{3,16}$' then raise exception 'invalid_name'; end if;
    if exists (select 1 from public.profiles where name = v_name::citext and id <> me) then raise exception 'name_taken'; end if;
    if p.name_changed_at is not null and p.name_changed_at > now() - interval '30 days' then raise exception 'name_change_wait'; end if;
    if exists (select 1 from public.table_seats where user_id = me and status = 'held') then raise exception 'name_change_at_table'; end if;
  end if;
  v_phone := public._normalize_phone(p_phone);
  if v_phone is not null and exists (select 1 from public.profiles where phone = v_phone and id <> me) then raise exception 'phone_taken'; end if;
  update public.profiles set
    name = case when v_name is distinct from p.name::text then v_name else name end,
    name_changed_at = case when v_name is distinct from p.name::text then now() else name_changed_at end,
    city = public._clean_text(p_city, 40),
    bio = public._clean_text(p_bio, 120),
    phone = v_phone
  where id = me;
end $$;

-- Photo: the app uploads to avatars/<my id>/<file>, then saves the path here. null = remove.
create or replace function public.profile_set_avatar(p_path text)
returns void language plpgsql security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  if p_path is not null and p_path !~ ('^' || me::text || '/[A-Za-z0-9_-]{1,40}\.(jpg|jpeg|png|webp)$') then
    raise exception 'invalid_avatar';
  end if;
  update public.profiles set avatar_path = p_path where id = me;
end $$;

-- Admin: remove a player's photo and bio (for bad content). Audited.
create or replace function public.admin_clear_profile(p_user uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  perform public._require_admin();
  update public.profiles set avatar_path = null, bio = null where id = p_user;
  perform public._audit('clear_profile', p_user::text, '{}');
end $$;

-- My friends and requests. Online status and current table are shown to accepted friends only.
create or replace function public.friends_list()
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid();
begin
  if me is null then raise exception 'not_authenticated'; end if;
  return query
  select jsonb_build_object(
      'id', p.id, 'name', p.name, 'avatar', p.avatar_path,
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


revoke execute on function public._normalize_phone(text), public._clean_text(text, int) from public, anon, authenticated;
revoke execute on function public.profile_update(text, text, text, text), public.profile_set_avatar(text),
  public.admin_clear_profile(uuid) from public, anon;
grant execute on function public.profile_update(text, text, text, text), public.profile_set_avatar(text),
  public.admin_clear_profile(uuid) to authenticated;
