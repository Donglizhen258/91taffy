-- 91taffy 领奖：最小权限收紧（2026-12-26）
-- campaigns 只允许公开 SELECT；items / entries 仍对 anon/authenticated 零权限；
-- 公开 RPC 仅明确授予 anon / authenticated / service_role，不留给 PUBLIC。

revoke all on public.forum_claim_campaigns from anon, authenticated;
grant select on public.forum_claim_campaigns to anon, authenticated;

revoke all on public.forum_claim_items from anon, authenticated;
revoke all on public.forum_claim_entries from anon, authenticated;

revoke all on function public.claim_get_state(uuid, text) from public;
grant execute on function public.claim_get_state(uuid, text) to anon, authenticated, service_role;

revoke all on function public.claim_item(uuid, text) from public;
grant execute on function public.claim_item(uuid, text) to anon, authenticated, service_role;

revoke all on function public.claim_get_entries(uuid) from public;
grant execute on function public.claim_get_entries(uuid) to anon, authenticated, service_role;

revoke all on function public.create_claim_post(text, text, text, jsonb, text, timestamptz, integer) from public, anon;
grant execute on function public.create_claim_post(text, text, text, jsonb, text, timestamptz, integer) to authenticated, service_role;

notify pgrst, 'reload schema';
