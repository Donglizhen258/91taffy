-- 91taffy 领奖功能（免登录 · 防君子 · 每设备每贴最多 3 次）2026-12-26
-- 与抽奖完全独立：只新增表、函数、策略，不改 forum_lotteries / entries / winners 及旧 RPC。
-- 幂等，可重复执行。

-- ============================================================
-- 1) 领奖活动（一帖一活动，公开可读）
-- ============================================================
create table if not exists public.forum_claim_campaigns (
  post_id uuid primary key references public.forum_posts(id) on delete cascade,
  prize_name text not null,
  total_count integer not null check (total_count >= 1),
  claimed_count integer not null default 0,
  max_per_device integer not null default 3 check (max_per_device >= 1),
  claim_note text not null default '',
  deadline timestamptz,
  status text not null default 'active' check (status in ('active','ended','cancelled')),
  created_by uuid references public.profiles(id) on delete set null,
  created_at timestamptz not null default now()
);
comment on table public.forum_claim_campaigns is '91taffy 领奖活动：一帖一活动，免登录，按设备最多领取 max_per_device 次';

-- ============================================================
-- 2) 奖品库存池（每份一行，兑换码不公开）
-- ============================================================
create table if not exists public.forum_claim_items (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_claim_campaigns(post_id) on delete cascade,
  seq integer not null,
  code text not null,
  claimed_at timestamptz,
  claimed_device text,
  unique (post_id, seq)
);
create index if not exists idx_claim_items_unclaimed
  on public.forum_claim_items(post_id, seq) where claimed_at is null;
comment on table public.forum_claim_items is '领奖兑换码池：每份奖品一个 code，领取时逐个分配';

-- ============================================================
-- 3) 领取记录（按设备防君子，最多 3 次）
-- ============================================================
create table if not exists public.forum_claim_entries (
  id uuid primary key default gen_random_uuid(),
  post_id uuid not null references public.forum_claim_campaigns(post_id) on delete cascade,
  device_id text not null,
  seq integer not null,
  code text not null,
  prize_name text not null default '',
  created_at timestamptz not null default now(),
  unique (post_id, device_id, seq)
);
create index if not exists idx_claim_entries_dev
  on public.forum_claim_entries(post_id, device_id, created_at);
comment on table public.forum_claim_entries is '领奖领取记录：device_id 为浏览器本地随机 ID，防君子用';

-- ============================================================
-- 4) RLS
-- ============================================================
alter table public.forum_claim_campaigns enable row level security;
alter table public.forum_claim_items enable row level security;
alter table public.forum_claim_entries enable row level security;

drop policy if exists "public read claim campaigns" on public.forum_claim_campaigns;
create policy "public read claim campaigns"
  on public.forum_claim_campaigns for select using (true);
-- items / entries 不建 policy：直接 select 拿不到，只能走下面的 security definer RPC

revoke all on public.forum_claim_items from anon, authenticated;
revoke all on public.forum_claim_entries from anon, authenticated;

-- ============================================================
-- 5) 发布领奖贴 RPC（仅 owner/admin，前端不开放入口，由塔菲运维脚本调用）
-- ============================================================
create or replace function public.create_claim_post(
  p_title text,
  p_content text,
  p_prize_name text,
  p_codes jsonb,
  p_claim_note text default '',
  p_deadline timestamptz default null,
  p_max_per_device integer default 3
)
returns uuid
language plpgsql security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_role text;
  v_post_id uuid;
  v_code text;
  v_seq integer := 0;
begin
  if v_uid is null then
    raise exception '请先登录喵';
  end if;
  select role into v_role from public.profiles where id = v_uid;
  if v_role is null or v_role not in ('owner','admin') then
    raise exception '只有站长/管理员能发布领奖贴喵';
  end if;
  if coalesce(trim(p_title), '') = '' then
    raise exception '标题不能为空喵';
  end if;
  if coalesce(trim(p_prize_name), '') = '' then
    raise exception '奖品名不能为空喵';
  end if;
  if p_codes is null or jsonb_typeof(p_codes) <> 'array' or jsonb_array_length(p_codes) < 1 then
    raise exception '至少要有一个兑换码喵';
  end if;
  if coalesce(p_max_per_device, 3) < 1 or coalesce(p_max_per_device, 3) > 20 then
    raise exception '每台设备领取次数要在 1~20 之间喵';
  end if;

  insert into public.forum_posts (title, content, image_url, author_id, post_type, is_pinned)
  values (trim(p_title), coalesce(p_content, ''), '', v_uid, 'post', false)
  returning id into v_post_id;

  insert into public.forum_claim_campaigns
    (post_id, prize_name, total_count, max_per_device, claim_note, deadline, created_by)
  values
    (v_post_id, trim(p_prize_name), jsonb_array_length(p_codes), coalesce(p_max_per_device, 3),
     coalesce(p_claim_note, ''), p_deadline, v_uid);

  for v_code in select trim(x) from jsonb_array_elements_text(p_codes) as x loop
    if coalesce(v_code, '') = '' then
      raise exception '兑换码不能有空行喵';
    end if;
    v_seq := v_seq + 1;
    insert into public.forum_claim_items (post_id, seq, code)
    values (v_post_id, v_seq, v_code);
  end loop;

  return v_post_id;
end;
$$;

revoke all on function public.create_claim_post(text, text, text, jsonb, text, timestamptz, integer) from public;
revoke all on function public.create_claim_post(text, text, text, jsonb, text, timestamptz, integer) from anon;
grant execute on function public.create_claim_post(text, text, text, jsonb, text, timestamptz, integer) to authenticated;

-- ============================================================
-- 6) 查询本设备领取状态 RPC（免登录）
-- ============================================================
create or replace function public.claim_get_state(p_post_id uuid, p_device_id text)
returns jsonb
language plpgsql security definer
set search_path = public
as $$
declare
  v_c record;
  v_device text := left(coalesce(trim(p_device_id), ''), 80);
  v_my integer := 0;
  v_entries jsonb := '[]'::jsonb;
begin
  select * into v_c from public.forum_claim_campaigns where post_id = p_post_id;
  if v_c.post_id is null then
    return null;
  end if;

  if length(v_device) >= 6 then
    select count(*),
           coalesce(jsonb_agg(jsonb_build_object('seq', seq, 'code', code, 'created_at', created_at) order by seq), '[]'::jsonb)
      into v_my, v_entries
      from public.forum_claim_entries
     where post_id = p_post_id and device_id = v_device;
  end if;

  return jsonb_build_object(
    'post_id', v_c.post_id,
    'prize_name', v_c.prize_name,
    'total_count', v_c.total_count,
    'claimed_count', v_c.claimed_count,
    'max_per_device', v_c.max_per_device,
    'claim_note', v_c.claim_note,
    'deadline', v_c.deadline,
    'status', v_c.status,
    'my_count', v_my,
    'my_entries', v_entries,
    'remaining', greatest(v_c.total_count - v_c.claimed_count, 0)
  );
end;
$$;
grant execute on function public.claim_get_state(uuid, text) to anon, authenticated;

-- ============================================================
-- 7) 领取 RPC（免登录；每设备最多 max_per_device 次；库存原子扣减）
-- ============================================================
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

  update public.forum_claim_items
     set claimed_at = v_now, claimed_device = v_device
   where id = v_item.id;

  insert into public.forum_claim_entries (post_id, device_id, seq, code, prize_name)
  values (p_post_id, v_device, v_item.seq, v_item.code, v_c.prize_name)
  returning id into v_entry_id;

  update public.forum_claim_campaigns
     set claimed_count = claimed_count + 1
   where post_id = p_post_id;

  return jsonb_build_object(
    'ok', true,
    'seq', v_item.seq,
    'code', v_item.code,
    'prize_name', v_c.prize_name,
    'my_count', v_my + 1,
    'max_per_device', v_c.max_per_device,
    'claimed_count', v_c.claimed_count + 1,
    'total_count', v_c.total_count,
    'repeated', (v_my > 0)
  );
end;
$$;
grant execute on function public.claim_item(uuid, text) to anon, authenticated;

-- 让 PostgREST 立即识别新表/新关系
notify pgrst, 'reload schema';
