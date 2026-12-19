-- =============================================================================
-- patch-19-champ-grants.sql  (run AFTER patch-18-champion-badge.sql, in the Supabase SQL Editor)
-- Security audit 2026-12-19, finding M1.
--
-- Supabase gives every new table ALL privileges (including TRUNCATE) to anon and authenticated.
-- Patch-17 forgot to take them back on its three tables. RLS already blocked inserts, updates and
-- deletes, but TRUNCATE ignores RLS, so a player able to send raw SQL could have emptied them.
--
-- Same rule as every other table: players read championships only (needed by Realtime);
-- entries and matches are reached only through the champ_* functions, which run as the owner,
-- so nothing changes for the app.
-- Safe to run more than once.
-- =============================================================================

revoke all on public.championships, public.championship_entries, public.championship_matches from anon, authenticated;
grant select on public.championships to authenticated;
