-- Tize Pari: RESET. Efase tout tab, tip ak fonksyon Tize yo nan schema public.
-- Itilize l SELMAN sou pwojè Tize a, lè l vid (pa gen vrè jwè ni vrè lajan ladan l).
-- Apre sa, kouri schema.sql ankò.

drop trigger if exists on_auth_user_created on auth.users;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname like 'tize%';
  end if;
end $$;

drop table if exists
  public.fraud_flags, public.login_events, public.admin_audit, public.payment_events,
  public.payments, public.token_packs, public.game_stock, public.game_hands,
  public.table_seats, public.ledger, public.game_tables, public.profiles, public.settings
cascade;

drop type if exists
  public.ledger_kind, public.table_status, public.match_mode, public.finish_kind,
  public.seat_status, public.payment_status, public.payment_provider, public.user_role
cascade;

-- Tout fonksyon nan public ki pa pou yon extension (citext, elatriye)
do $$ declare r record; begin
  for r in
    select p.oid::regprocedure as sig
    from pg_proc p
    where p.pronamespace = 'public'::regnamespace
      and not exists (select 1 from pg_depend d where d.objid = p.oid and d.deptype = 'e')
  loop
    execute 'drop function if exists ' || r.sig || ' cascade';
  end loop;
end $$;

-- Bot accounts (patch-14): removed with the rest, schema.sql creates them again.
delete from auth.users where email like '%@bots.tize.invalid';
