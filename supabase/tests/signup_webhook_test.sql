-- Tests for patch-15-signup-webhook.sql. THROWAWAY database only.
-- Order: supabase_stub.sql, schema.sql, then this file. pg_net is replaced by a stub that records the calls.
\set ON_ERROR_STOP 1
create schema if not exists net;
create table if not exists net._calls(url text, body jsonb, headers jsonb);
create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
  headers jsonb default '{}', timeout_milliseconds int default 5000)
returns bigint language plpgsql as $$ begin insert into net._calls values (url, body, headers); return 1; end $$;

do $$
declare c net._calls; n int;
begin
  -- Format check used by the sign-up form.
  if public.phone_available('3712 3456') <> 'ok' then raise exception 'FAIL phone ok'; end if;
  if public.phone_available('123') <> 'invalid_phone' then raise exception 'FAIL phone invalid'; end if;
  if public.phone_available('') <> 'invalid_phone' then raise exception 'FAIL phone empty'; end if;

  insert into auth.users(id, email, raw_user_meta_data) values
    ('00000000-0000-0000-0000-0000000015a1', 'w15@x.ht', '{"name":"Web15","adult":true,"phone":"509 3712-3456"}');
  if (select phone from public.profiles where id = '00000000-0000-0000-0000-0000000015a1') <> '+50937123456' then raise exception 'FAIL phone saved'; end if;
  select * into c from net._calls order by ctid desc limit 1;
  if c.url not like 'https://oto.quest/%' then raise exception 'FAIL url %', c.url; end if;
  if c.body->>'phone' <> '+50937123456' or c.body->>'phone_local' <> '37123456' or c.body->>'email' <> 'w15@x.ht'
     or c.body->>'name' <> 'Web15' or c.body->>'event' <> 'signup' then raise exception 'FAIL body %', c.body; end if;
  if c.body ? 'password' then raise exception 'FAIL password sent'; end if;
  if c.headers->>'Content-Type' <> 'application/json' then raise exception 'FAIL headers'; end if;
  if public.phone_available('+50937123456') <> 'phone_taken' then raise exception 'FAIL phone taken'; end if;

  -- Same phone on a second account: refused, nothing sent.
  select count(*) into n from net._calls;
  begin
    insert into auth.users(email, raw_user_meta_data) values ('w15b@x.ht', '{"name":"Web15b","adult":true,"phone":"37123456"}');
    raise exception 'FAIL duplicate phone accepted';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; if sqlerrm <> 'phone_taken' then raise exception 'FAIL dup error %', sqlerrm; end if; end;
  begin
    insert into auth.users(email, raw_user_meta_data) values ('w15c@x.ht', '{"name":"Web15c","adult":true,"phone":"12"}');
    raise exception 'FAIL bad phone accepted';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; if sqlerrm <> 'invalid_phone' then raise exception 'FAIL bad error %', sqlerrm; end if; end;
  if (select count(*) from net._calls) <> n then raise exception 'FAIL sent for refused signup'; end if;

  -- No phone (old app version): account still created, phone null in the webhook.
  insert into auth.users(email, raw_user_meta_data) values ('w15d@x.ht', '{"name":"Web15d","adult":true}');
  select * into c from net._calls order by ctid desc limit 1;
  if c.body->>'email' <> 'w15d@x.ht' or c.body->'phone' <> 'null'::jsonb then raise exception 'FAIL no-phone body %', c.body; end if;

  -- Bots are never sent; empty URL = off.
  select count(*) into n from net._calls;
  insert into auth.users(email, raw_user_meta_data) values ('bot-x@bots.tize.invalid', '{"name":"Bot X15","adult":true}');
  update public.settings set value = '""' where key = 'signup_webhook_url';
  insert into auth.users(email, raw_user_meta_data) values ('w15e@x.ht', '{"name":"Web15e","adult":true}');
  if (select count(*) from net._calls) <> n then raise exception 'FAIL sent for bot or with webhook off'; end if;

  -- A broken webhook never blocks a sign-up.
  update public.settings set value = '"https://example.invalid/x"' where key = 'signup_webhook_url';
  create or replace function net.http_post(url text, body jsonb default '{}', params jsonb default '{}',
    headers jsonb default '{}', timeout_milliseconds int default 5000) returns bigint language plpgsql as $f$ begin raise exception 'boom'; end $f$;
  insert into auth.users(email, raw_user_meta_data) values ('w15f@x.ht', '{"name":"Web15f","adult":true,"phone":"44445555"}');
  if not exists (select 1 from public.profiles where name = 'Web15f') then raise exception 'FAIL signup blocked by webhook'; end if;
  raise notice 'signup webhook checks OK';
end $$;

-- Only https URLs in the admin setting; anon can call phone_available but not the webhook function.
do $$ begin
  insert into auth.users(id, email, raw_user_meta_data) values ('00000000-0000-0000-0000-0000000015ad', 'a15@x.ht', '{"name":"Adm15","adult":true}');
  update public.profiles set role = 'admin' where id = '00000000-0000-0000-0000-0000000015ad';
  perform set_config('request.jwt.claim.sub', '00000000-0000-0000-0000-0000000015ad', false);
  perform set_config('request.jwt.claims', '{"aal":"aal2"}', false);
  begin perform public.admin_set_setting('signup_webhook_url', '"http://insecure.example"'); raise exception 'FAIL http accepted';
  exception when others then if sqlerrm like 'FAIL%' then raise; end if; end;
  perform public.admin_set_setting('signup_webhook_url', '"https://oto.quest/api/public/flows/abc"');
  perform public.admin_set_setting('signup_webhook_url', '""');
  if has_function_privilege('anon', 'public._signup_webhook(uuid, text)', 'execute') then raise exception 'FAIL anon can call webhook fn'; end if;
  if not has_function_privilege('anon', 'public.phone_available(text)', 'execute') then raise exception 'FAIL anon phone_available'; end if;
  raise notice 'signup webhook admin checks OK';
end $$;
