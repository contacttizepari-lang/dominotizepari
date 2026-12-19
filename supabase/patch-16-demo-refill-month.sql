-- =============================================================================
-- patch-16-demo-refill-month.sql  (run AFTER patch-15-signup-webhook.sql, in the Supabase SQL Editor)
-- Brown (2026-12-18): a player can top up the demo wallet only ONCE A MONTH (was once an hour).
--
-- * Month = calendar month in Haiti (America/Port-au-Prince): used in December -> again from 1 January.
-- * Only "Rechaje token demo" counts. The sign-up demo tokens and tokens an admin sends do not.
-- * If the wallet is already full (>= demo_bonus), nothing happens and the monthly refill is not used.
-- * play_limits() now also says refill_used and refill_next (for the button).
-- Real tokens are not touched. Safe to run more than once.
-- =============================================================================

create or replace function public._month_start()
returns timestamptz language sql stable as $$
  select date_trunc('month', now() at time zone 'America/Port-au-Prince') at time zone 'America/Port-au-Prince';
$$;

create or replace function public._demo_refilled_this_month(p_user uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.ledger where user_id = p_user and kind = 'demo' and ref = 'rechaj'
                 and created_at >= public._month_start());
$$;

-- Tops the player's demo wallet back up to demo_bonus, at most once a calendar month.
create or replace function public.demo_refill()
returns bigint language plpgsql security definer set search_path = public as $$
declare p public.profiles; v_bonus bigint := public.setting_int('demo_bonus', 0);
begin
  select * into p from public.profiles where id = auth.uid() for update;
  if not found then raise exception 'not_authenticated'; end if;
  if p.suspended then raise exception 'account_suspended'; end if;
  if v_bonus <= 0 then raise exception 'demo_off'; end if;
  if p.demo_balance >= v_bonus then return p.demo_balance; end if;
  if public._demo_refilled_this_month(p.id) then raise exception 'demo_refill_wait'; end if;
  return public._ledger_move(p.id, v_bonus - p.demo_balance, 'demo', 'rechaj', null, null, 'Demo tokens', null);
end $$;

-- What the app shows: "2 / 5 pati demo jodi a", Pro end date.
create or replace function public.play_limits()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare me uuid := auth.uid(); v_pro boolean;
begin
  if me is null then raise exception 'not_authenticated'; end if;
  v_pro := public._is_pro(me);
  return jsonb_build_object(
    'pro', v_pro,
    'pro_until', (select pro_until from public.profiles where id = me),
    'demo_used', public._games_today(me, false),
    'demo_limit', case when v_pro then 0 else greatest(public.setting_int('demo_daily_games', 5), 0) end,
    'bot_used', public._games_today(me, true),
    'bot_limit', case when v_pro then 0 else greatest(public.setting_int('bot_daily_games', 5), 0) end,
    'demo_limit_base', greatest(public.setting_int('demo_daily_games', 5), 0),
    'bot_limit_base', greatest(public.setting_int('bot_daily_games', 5), 0),
    'badge_days', public.setting_int('badge_pro_days', 30),
    'refill_used', public._demo_refilled_this_month(me),
    'refill_next', public._month_start() + interval '1 month');
end $$;

revoke execute on function public._demo_refilled_this_month(uuid) from public, anon, authenticated;
revoke execute on function public.demo_refill(), public.play_limits() from public, anon;
grant execute on function public.demo_refill(), public.play_limits() to authenticated;
