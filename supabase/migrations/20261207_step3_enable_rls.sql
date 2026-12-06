-- =====================================================================
-- awander 安全改造 · 第 3 步：开启 RLS、收紧权限
-- 前提：PR #12（登录改用 Supabase Auth）已上线。
-- 说明：Supabase 后台（Table Editor / SQL Editor）用的是管理员身份，不受这些规则影响。
-- =====================================================================

-- ---------- 0. 先收回前端角色的所有表权限，再按需逐一授予 ----------
-- 注意：TRUNCATE（清空整张表）不受 RLS 限制，必须靠收回权限来防住。
revoke all on all tables in schema public from anon, authenticated;

-- ---------- 1. 辅助函数：当前登录者是不是管理员 ----------
grant usage on schema private to authenticated;

create or replace function private.is_admin()
returns boolean
language sql stable security definer set search_path = ''
as $$
  select coalesce((select is_admin from public.users where id = auth.uid()), false);
$$;
revoke all on function private.is_admin() from public, anon;
grant execute on function private.is_admin() to authenticated;

-- ---------- 2. 所有表开启 RLS ----------
alter table public.users            enable row level security;
alter table public.user_profiles    enable row level security;  -- Lovable 遗留，不再使用，不建任何规则 = 前端完全不可访问
alter table public.products         enable row level security;
alter table public.levels           enable row level security;
alter table public.routes           enable row level security;
alter table public.assets           enable row level security;
alter table public.tags_asset_level enable row level security;
alter table public.app_config       enable row level security;
alter table public.user_products    enable row level security;
alter table public.user_progress    enable row level security;
alter table public.treasure_notes   enable row level security;

-- ---------- 3. users：只能读自己的资料；管理员能读所有人（AdminNotes 用显示名） ----------
-- 不开放增改删：显示名、is_admin 只能在后台改。
alter table public.users drop column password_hash;   -- 密码已在 Supabase Auth，这列不再需要
grant select (id, username, display_name, is_admin, created_at) on public.users to authenticated;
create policy users_select_self_or_admin on public.users
  for select to authenticated
  using (id = (select auth.uid()) or (select private.is_admin()));

-- 新用户触发器同步去掉 password_hash
create or replace function private.create_user_row()
returns trigger language plpgsql security definer set search_path = '' as $$
declare uname text := split_part(new.email, '@', 1);
begin
  if new.email like '%@virtual.awander.invalid' then
    insert into public.users (id, username, display_name)
    values (new.id, uname, coalesce(new.raw_user_meta_data->>'display_name', uname))
    on conflict do nothing;
  end if;
  return new;
end $$;

-- ---------- 4. 内容类表：登录用户只读 ----------
grant select on public.products, public.levels, public.routes, public.assets, public.tags_asset_level
  to authenticated;
create policy products_read         on public.products         for select to authenticated using (true);
create policy levels_read           on public.levels           for select to authenticated using (true);
create policy routes_read           on public.routes           for select to authenticated using (true);
create policy assets_read           on public.assets           for select to authenticated using (true);
create policy tags_asset_level_read on public.tags_asset_level for select to authenticated using (true);

-- app_config：登录页的标题文案也要用，所以未登录也能读
grant select on public.app_config to anon, authenticated;
create policy app_config_read on public.app_config for select to anon, authenticated using (true);

-- ---------- 5. user_products：只能看自己开通了哪些产品（开通只在后台做） ----------
grant select on public.user_products to authenticated;
create policy user_products_select_self_or_admin on public.user_products
  for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_admin()));

-- ---------- 6. user_progress：只能读、新增、更新自己的播放进度 ----------
grant select, insert, update on public.user_progress to authenticated;
create policy user_progress_select_own on public.user_progress
  for select to authenticated using (user_id = (select auth.uid()));
create policy user_progress_insert_own on public.user_progress
  for insert to authenticated with check (user_id = (select auth.uid()));
create policy user_progress_update_own on public.user_progress
  for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));

-- ---------- 7. treasure_notes：只能读自己的（管理员可读全部），只能以自己名义新增 ----------
grant select, insert on public.treasure_notes to authenticated;
create policy treasure_notes_select_own_or_admin on public.treasure_notes
  for select to authenticated
  using (user_id = (select auth.uid()) or (select private.is_admin()));
create policy treasure_notes_insert_own on public.treasure_notes
  for insert to authenticated with check (user_id = (select auth.uid()));

-- ---------- 8. “其他人的笔记”：通过函数读取，规则在数据库里强制执行 ----------
-- 只有同时满足：① 自己在该关卡写过笔记 ② 开通了该关卡所属产品，才返回数据。
-- 只返回 id、内容、时间，不返回 user_id，不含自己的笔记。
create or replace function public.get_other_notes(p_level_id uuid, p_offset int default 0, p_limit int default 10)
returns table (id uuid, content text, created_at timestamp)
language sql stable security definer set search_path = ''
as $$
  select n.id, n.content, n.created_at
  from public.treasure_notes n
  where n.level_id = p_level_id
    and n.user_id <> auth.uid()
    and exists (select 1 from public.treasure_notes mine
                where mine.level_id = p_level_id and mine.user_id = auth.uid())
    and exists (select 1 from public.user_products up
                join public.levels l on l.product_id = up.product_id
                where l.id = p_level_id and up.user_id = auth.uid())
  order by n.created_at desc
  offset greatest(coalesce(p_offset, 0), 0)
  limit least(greatest(coalesce(p_limit, 10), 1), 50);
$$;
revoke all on function public.get_other_notes(uuid, int, int) from public, anon;
grant execute on function public.get_other_notes(uuid, int, int) to authenticated;

-- ---------- 9. Lovable 遗留函数：禁止前端调用（第 4 步再删除） ----------
revoke execute on function public.handle_new_user() from public, anon, authenticated;
