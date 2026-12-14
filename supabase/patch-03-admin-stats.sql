-- Patch 03: numbers for the new admin dashboard (Apèsi + Retrè screens).
-- READ ONLY: these two functions only read data. They change no table, balance, game or payment rule.
-- Run once in the Supabase SQL Editor after patch-02. Safe to run again.

-- Totals and a day-by-day series of deposits (confirmed payments) and withdrawals (sent), in HTG.
create or replace function public.admin_overview(p_days int default 14)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  d int := greatest(1, least(coalesce(p_days, 14), 90));
  t0 timestamptz := date_trunc('day', now());
  r jsonb;
begin
  perform public._require_admin();
  select jsonb_build_object(
    'days', d,
    'deposits', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed' and coalesce(decided_at, created_at) >= t0 - (d - 1) * interval '1 day'),
    'deposits_prev', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                        and coalesce(decided_at, created_at) >= t0 - (2 * d - 1) * interval '1 day' and coalesce(decided_at, created_at) < t0 - (d - 1) * interval '1 day'),
    'deposits_today', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed' and coalesce(decided_at, created_at) >= t0),
    'deposits_yesterday', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                        and coalesce(decided_at, created_at) >= t0 - interval '1 day' and coalesce(decided_at, created_at) < t0),
    'withdrawals', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status = 'sent' and coalesce(sent_at, updated_at) >= t0 - (d - 1) * interval '1 day'),
    'wd_open', (select count(*) from public.withdrawals where status in ('review','approved','sending')),
    'wd_open_htg', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status in ('review','approved','sending')),
    'wd_review', (select count(*) from public.withdrawals where status = 'review'),
    'tokens', (select coalesce(sum(balance), 0) from public.profiles),
    'accounts', (select count(*) from public.profiles),
    'new_today', (select count(*) from public.profiles where created_at >= t0),
    'new_yesterday', (select count(*) from public.profiles where created_at >= t0 - interval '1 day' and created_at < t0),
    'live_tables', (select count(*) from public.game_tables where status in ('waiting','playing')),
    'live_pot', (select coalesce(sum(pot), 0) from public.game_tables where status in ('waiting','playing')),
    'payments_waiting', (select count(*) from public.payments where status = 'submitted'),
    'flags', (select count(*) from public.fraud_flags where not reviewed),
    'series', (
      select coalesce(jsonb_agg(jsonb_build_object('day', g.day::date,
        'dep', (select coalesce(sum(price_htg), 0) from public.payments where status = 'confirmed'
                  and coalesce(decided_at, created_at) >= g.day and coalesce(decided_at, created_at) < g.day + interval '1 day'),
        'wd', (select coalesce(sum(amount_htg), 0) from public.withdrawals where status = 'sent'
                  and coalesce(sent_at, updated_at) >= g.day and coalesce(sent_at, updated_at) < g.day + interval '1 day'),
        'new', (select count(*) from public.profiles where created_at >= g.day and created_at < g.day + interval '1 day')
      ) order by g.day), '[]'::jsonb)
      from generate_series(t0 - (d - 1) * interval '1 day', t0, interval '1 day') as g(day))
  ) into r;
  return r;
end $$;

-- History of one withdrawal (requested, approved, sent, failed...), for the detail panel.
create or replace function public.admin_withdrawal_events(p_id uuid)
returns setof jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public._require_admin();
  return query select to_jsonb(e) from public.withdrawal_events e where e.withdrawal_id = p_id order by e.id;
end $$;

revoke execute on function public.admin_overview(int), public.admin_withdrawal_events(uuid) from public, anon;
grant execute on function public.admin_overview(int), public.admin_withdrawal_events(uuid) to authenticated;
