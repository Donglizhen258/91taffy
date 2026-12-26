-- 91taffy 领奖：同一访客（同一 device_id）显示固定访客编号 2026-12-26
-- 之前每次 claim 随机 new 访客号，导致同一设备领 3 次出现 3 个不同访客。
-- 现改为由 device_id 的 md5 派生 4 位数字，稳定且确定。幂等。

create or replace function public.claim_item(p_post_id uuid, p_device_id text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  v_c record;
  v_item record;
  v_device text := left(coalesce(trim(p_device_id), ''), 80);
  v_my integer := 0;
  v_entry_id uuid;
  v_now timestamptz := now();
  v_uid uuid := auth.uid();
  v_claimer text;
begin
  if length(v_device) < 6 then
    raise exception '设备标识无效，请刷新页面后再试喵';
  end if;

  select * into v_c from public.forum_claim_campaigns where post_id = p_post_id for update;
  if v_c.post_id is null then
    raise exception '这个领奖贴不存在喵';
  end if;
  if v_c.status <> 'active' then
    raise exception '这个领奖已经结束啦喵';
  end if;
  if v_c.deadline is not null and v_c.deadline < v_now then
    raise exception '这个领奖已经截止啦喵';
  end if;
  if v_c.claimed_count >= v_c.total_count then
    raise exception '奖品已经领完啦喵';
  end if;

  select count(*) into v_my
    from public.forum_claim_entries
   where post_id = p_post_id and device_id = v_device;
  if v_my >= v_c.max_per_device then
    raise exception '这台设备已经领满 % 次啦喵', v_c.max_per_device;
  end if;

  select * into v_item
    from public.forum_claim_items
   where post_id = p_post_id and claimed_at is null
   order by seq
   limit 1
   for update skip locked;
  if v_item.id is null then
    raise exception '奖品已经领完啦喵';
  end if;

  -- 领取人：登录用户显示昵称/用户名；未登录按 device_id 派生固定 4 位访客号
  if v_uid is not null then
    select coalesce(nullif(trim(p.nickname), ''), nullif(trim(p.username), ''))
      into v_claimer
      from public.profiles p
     where p.id = v_uid;
  end if;
  if coalesce(trim(v_claimer), '') = '' then
    v_claimer := '访客' || lpad(
      ((('x' || substr(md5(v_device), 1, 8))::bit(32)::bigint % 9000) + 1000)::text, 4, '0'
    );
  end if;

  update public.forum_claim_items
     set claimed_at = v_now, claimed_device = v_device
   where id = v_item.id;

  insert into public.forum_claim_entries (post_id, device_id, seq, code, prize_name, claimer)
  values (p_post_id, v_device, v_item.seq, v_item.code, v_c.prize_name, v_claimer)
  returning id into v_entry_id;

  update public.forum_claim_campaigns
     set claimed_count = claimed_count + 1
   where post_id = p_post_id;

  return jsonb_build_object(
    'ok', true,
    'seq', v_item.seq,
    'code', v_item.code,
    'prize_name', v_c.prize_name,
    'claimer', v_claimer,
    'my_count', v_my + 1,
    'max_per_device', v_c.max_per_device,
    'claimed_count', v_c.claimed_count + 1,
    'total_count', v_c.total_count,
    'repeated', (v_my > 0)
  );
end;
$$;
grant execute on function public.claim_item(uuid, text) to anon, authenticated;

notify pgrst, 'reload schema';
