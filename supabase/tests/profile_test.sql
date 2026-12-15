-- Tests for patch-08-profile.sql (photo path, name change, city, bio, phone). THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql (or schema + patches), then this file.
\set ON_ERROR_STOP 1
insert into auth.users(id, email, raw_user_meta_data) values
 ('00000000-0000-0000-0000-0000000000a1', 'p1@x.ht', '{"name":"Paulo","adult":true}'),
 ('00000000-0000-0000-0000-0000000000a2', 'p2@x.ht', '{"name":"Rosie","adult":true}');

create or replace function pg_temp.as_user(u uuid) returns void language sql as $$
  select set_config('request.jwt.claim.sub', u::text, false);
$$;
create or replace function pg_temp.expect(p_sql text, p_err text) returns void language plpgsql as $$
begin
  execute p_sql;
  raise exception 'FAIL expected % from %', p_err, p_sql;
exception when others then
  if sqlerrm like 'FAIL%' then raise; end if;
  if sqlerrm <> p_err then raise exception 'FAIL % gave % instead of %', p_sql, sqlerrm, p_err; end if;
end $$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000000a1'; b uuid := '00000000-0000-0000-0000-0000000000a2'; p public.profiles; tid uuid;
begin
  perform pg_temp.as_user(a);
  -- City, bio, phone cleaned and saved; same name = no name change recorded.
  perform public.profile_update('Paulo', '  Pòtoprens  ', E'Mwen renmen\n domino', '3712 3456');
  select * into p from public.profiles where id = a;
  if p.city <> 'Pòtoprens' or p.bio <> 'Mwen renmen domino' or p.phone <> '+50937123456' or p.name_changed_at is not null then
    raise exception 'FAIL saved % % % %', p.city, p.bio, p.phone, p.name_changed_at;
  end if;
  perform pg_temp.expect($q$ select public.profile_update('Paulo', null, null, '12345') $q$, 'invalid_phone');
  raise notice 'profile fields OK';
end $$;

do $$
declare a uuid := '00000000-0000-0000-0000-0000000000a1'; b uuid := '00000000-0000-0000-0000-0000000000a2'; p public.profiles; tid uuid;
begin
  perform pg_temp.as_user(a);
  -- Long text is cut, not refused.
  perform public.profile_update('Paulo', repeat('x', 50), repeat('y', 200), '+50937123456');
  select * into p from public.profiles where id = a;
  if char_length(p.city) <> 40 or char_length(p.bio) <> 120 then raise exception 'FAIL cut'; end if;

  -- Phone owned by someone else.
  perform pg_temp.as_user(b);
  perform pg_temp.expect($q$ select public.profile_update('Rosie', null, null, '509-3712-3456') $q$, 'phone_taken');

  -- Name rules: format, taken (any case), then 30-day wait after a change.
  perform pg_temp.expect($q$ select public.profile_update('a!', null, null, null) $q$, 'invalid_name');
  perform pg_temp.expect($q$ select public.profile_update('PAULO', null, null, null) $q$, 'name_taken');
  perform public.profile_update('Rosie Lou', null, null, null);
  if (select name::text from public.profiles where id = b) <> 'Rosie Lou' then raise exception 'FAIL rename'; end if;
  perform pg_temp.expect($q$ select public.profile_update('RosieB', null, null, null) $q$, 'name_change_wait');
  -- Other fields still editable during the wait.
  perform public.profile_update('Rosie Lou', 'Okap', null, null);
  if (select city from public.profiles where id = b) <> 'Okap' then raise exception 'FAIL edit during wait'; end if;

  -- No rename while seated.
  perform pg_temp.as_user(a);
  tid := public.table_create(2, 'pati', 1, 10, true);
  perform pg_temp.expect($q$ select public.profile_update('Paulo2', null, null, null) $q$, 'name_change_at_table');
  perform public.table_leave(tid);
  perform public.profile_update('Paulo2', null, null, null);

  -- Photo path must be inside my own folder.
  perform public.profile_set_avatar(a::text || '/1734300000.jpg');
  perform pg_temp.expect(format('select public.profile_set_avatar(%L)', b::text || '/x.jpg'), 'invalid_avatar');
  perform pg_temp.expect(format('select public.profile_set_avatar(%L)', a::text || '/../x.jpg'), 'invalid_avatar');
  perform pg_temp.expect(format('select public.profile_set_avatar(%L)', a::text || '/x.svg'), 'invalid_avatar');
  if (select avatar_path from public.profiles where id = a) <> a::text || '/1734300000.jpg' then raise exception 'FAIL avatar'; end if;

  -- Not an admin: cannot clear someone else's profile.
  perform pg_temp.expect(format('select public.admin_clear_profile(%L)', b), 'not_admin');
  -- Balances untouched.
  if (select demo_balance from public.profiles where id = a) <> (select coalesce(sum(delta), 0) from public.ledger where user_id = a and wallet = 'demo') then raise exception 'FAIL ledger'; end if;
  raise notice 'profile checks OK';
end $$;

-- Players cannot write profiles directly.
set role authenticated;
select set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000000a1', false);
do $$ begin
  begin update public.profiles set name = 'Hack' where id = auth.uid(); raise exception 'FAIL direct update'; exception when insufficient_privilege then null; end;
  begin perform public._normalize_phone('37123456'); raise exception 'FAIL internal callable'; exception when insufficient_privilege then null; end;
  raise notice 'profile RLS OK';
end $$;
reset role;
