-- Tize Pari patch 01: custom targets (1 to 15 pati, 5 to 200 pwen).
-- Run once in the Supabase SQL Editor. Safe to run again. Changes no data.
alter table public.game_tables drop constraint if exists game_tables_check;
alter table public.game_tables drop constraint if exists game_tables_target_check;
alter table public.game_tables add constraint game_tables_target_check
  check ((mode = 'pati' and target between 1 and 15) or (mode = 'pwen' and target between 5 and 200));

create or replace function public._create_table(p_user uuid, p_size int, p_mode public.match_mode, p_target int, p_stake bigint, p_rematch_of uuid)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_id uuid;
begin
  if p_size not in (2, 4) then raise exception 'invalid_size'; end if;
  if p_target is null or not ((p_mode = 'pati' and p_target between 1 and 15) or (p_mode = 'pwen' and p_target between 5 and 200)) then
    raise exception 'invalid_target';
  end if;
  insert into public.game_tables(created_by, size, mode, target, stake, rematch_of, names,
      two_player_draw, kabes_same_ends, turn_seconds, reveal_seconds)
    values (p_user, p_size, p_mode, p_target, p_stake, p_rematch_of, array_fill(null::text, array[p_size]),
      public.setting_bool('two_player_draw', true), public.setting_bool('kabes_same_ends', true),
      public.setting_int('turn_seconds', 45), public.setting_int('reveal_seconds', 8))
    returning id into v_id;
  perform public._seat_user(v_id, p_user, 0);
  return v_id;
end $$;
