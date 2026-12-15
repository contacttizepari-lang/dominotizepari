-- =============================================================================
-- patch-09-admin-send.sql  (run AFTER patch-08-profile.sql, in the Supabase SQL Editor)
-- Admin sends tokens by hand to any player, real or demo.
--
-- * admin_send_tokens(player, amount, wallet, reason): amount 1..1 000 000 per send,
--   reason required (5+ characters). Real tokens go in the ledger as 'adjust' (with the
--   admin's id), demo tokens as 'demo'. Every send is written to the admin audit log.
-- * Same rules as the rest of the admin panel: role admin + 2-step code (aal2).
-- Nothing else changes. Safe to run more than once.
-- =============================================================================

create or replace function public.admin_send_tokens(p_user uuid, p_amount bigint, p_wallet text, p_reason text)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_admin uuid := public._require_admin(); v_bal bigint; v_reason text := btrim(coalesce(p_reason, ''));
begin
  if p_amount is null or p_amount < 1 or p_amount > 1000000 then raise exception 'send_amount_invalid'; end if;
  if p_wallet not in ('real', 'demo') then raise exception 'send_wallet_invalid'; end if;
  if char_length(v_reason) < 5 then raise exception 'reason_required'; end if;
  if not exists (select 1 from public.profiles where id = p_user) then raise exception 'player_not_found'; end if;
  v_bal := public._ledger_move(p_user, p_amount, case when p_wallet = 'demo' then 'demo' else 'adjust' end::public.ledger_kind,
                               'admin', null, null, v_reason, v_admin);
  perform public._audit('send_tokens', p_user::text, jsonb_build_object('amount', p_amount, 'wallet', p_wallet, 'reason', v_reason));
  return v_bal;
end $$;

revoke execute on function public.admin_send_tokens(uuid, bigint, text, text) from public, anon;
grant execute on function public.admin_send_tokens(uuid, bigint, text, text) to authenticated;
