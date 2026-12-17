-- =============================================================================
-- patch-13-delete-user.sql  (run once in Supabase SQL Editor, after patch-12)
--
-- Why "Delete user" fails in the Supabase dashboard:
--   every account has token history in public.ledger (at least the demo signup
--   tokens), and the ledger is append-only on purpose, so money history can
--   never disappear. Postgres therefore refuses to delete the profile.
--
-- This patch adds delete_test_user(email) for the SQL Editor ONLY
-- (no player and no admin page can call it):
--     select public.delete_test_user('non@egzanp.com');
--
-- Safety rules:
--   * refuses admins;
--   * refuses any account with REAL money history (real ledger rows,
--     any payment, any withdrawal): those accounts must stay; suspend them;
--   * refuses an account sitting at a table or owning a table still open;
--   * removes only the account's demo history, demo tables it created
--     (finished/cancelled) and its personal rows, then the auth user.
-- Everything runs in one transaction: if any step fails, nothing is deleted.
-- =============================================================================

create or replace function public.delete_test_user(p_email text)
returns text language plpgsql security definer set search_path = public, auth as $$
declare
  v_id   uuid;
  v_name text;
  v_tbl  uuid[];
begin
  select u.id into v_id from auth.users u where lower(u.email) = lower(trim(p_email));
  if v_id is null then raise exception 'user_not_found: %', p_email; end if;
  select name into v_name from public.profiles where id = v_id;

  if exists (select 1 from public.profiles where id = v_id and role = 'admin') then
    raise exception 'cannot_delete_admin: remove the admin role first';
  end if;
  if exists (select 1 from public.ledger where user_id = v_id and wallet = 'real')
     or exists (select 1 from public.payments where user_id = v_id)
     or exists (select 1 from public.withdrawals where user_id = v_id) then
    raise exception 'has_real_money_history: this account must stay. Suspend it instead (Admin > Jwè).';
  end if;
  if exists (select 1 from public.table_seats where user_id = v_id and status = 'held') then
    raise exception 'user_at_table: wait until the match ends';
  end if;
  if exists (select 1 from public.game_tables where created_by = v_id and status in ('waiting','playing')) then
    raise exception 'user_has_open_table: wait until the table ends';
  end if;
  if exists (select 1 from public.game_tables where created_by = v_id and not is_demo) then
    raise exception 'has_real_money_history: this account created a real-money table. Suspend it instead.';
  end if;

  -- demo tables this account created (all finished or cancelled here)
  select coalesce(array_agg(id), '{}') into v_tbl from public.game_tables where created_by = v_id;
  update public.game_tables set rematch_of = null where rematch_of = any(v_tbl);
  delete from public.table_seats where table_id = any(v_tbl);
  delete from public.game_tables where id = any(v_tbl);          -- cascades hands, stock, invites, emotes

  -- its place in other (demo) tables
  delete from public.game_hands  where user_id = v_id;
  delete from public.table_seats where user_id = v_id;
  update public.game_tables set winner_id = null where winner_id = v_id;

  delete from public.login_events where user_id = v_id;

  -- demo-only ledger rows (real rows were refused above)
  alter table public.ledger disable trigger ledger_no_update;
  delete from public.ledger where user_id = v_id and wallet = 'demo';
  alter table public.ledger enable trigger ledger_no_update;

  delete from auth.users where id = v_id;                        -- cascades profile, friends, presence, invites, emotes
  return 'deleted ' || coalesce(v_name, '') || ' <' || p_email || '>';
end $$;

revoke all on function public.delete_test_user(text) from public;
do $$ begin
  execute 'revoke all on function public.delete_test_user(text) from anon, authenticated';
exception when undefined_object then null; end $$;
