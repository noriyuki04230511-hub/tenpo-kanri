-- 29. 閲覧用の全店ID（allmobile-demo など、個人に紐づかない全店用のID）で、卓の画面も見られるようにする（2026-12-09 代表の指示）
-- ・個人に紐づかない全店用のIDは、すべての店舗（見本店を除く）から「見る店舗」を選べる
-- ・そのIDの端末からの書き込み（出勤・退勤・受付・接客・卓・予約・アンケート・取り消しなど）は、すべて断る（view_only）
-- 読み出し（app_floor・app_day_progress）は、これまでどおり app__shop を使う。書き込みの入口10本は app__wshop に切り替える。
-- 表・列は足さない。
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

-- 書き込み用の店舗の確認：閲覧用の端末は断る
create function public.app__wshop(p_device uuid, p_secret text) returns integer
language plpgsql security definer set search_path = '' as $$
declare v integer := public.app__shop(p_device, p_secret);
begin
  if exists (select 1 from public.devices d join public.accounts a on a.login_id = d.login_id
              where d.id = p_device and d.role = 'hq' and a.staff_id is null) then
    raise exception 'view_only' using errcode = '42501';
  end if;
  return v;
end $$;
revoke execute on function public.app__wshop(uuid,text) from public, anon, authenticated;

do $$
declare f text; fid regprocedure;
begin
  foreach f in array array['app_add_helper','app_clock_in','app_clock_out','app_day_close','app_day_start',
                           'app_reservation','app_save_visit','app_survey','app_table','app_undo'] loop
    select p.oid::regprocedure into fid from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = f;
    if fid is null then raise exception 'function not found: %', f; end if;
    perform pg_temp.patch(fid, 'public.app__shop(p_device, p_secret)', 'public.app__wshop(p_device, p_secret)');
    fid := null;
  end loop;
end $$;

-- 見る店舗の選択：個人に紐づかない全店用のIDは全店（見本店を除く）
select pg_temp.patch('public.app_work_shop(uuid,text,integer)',
  E'   where ss.staff_id = sid and s.active and not s.is_demo;\n',
  E'   where ss.staff_id = sid and s.active and not s.is_demo;\n'
  || E'  if sid is null and exists (select 1 from public.accounts a where a.login_id = dv.login_id and a.active and a.staff_id is null) then\n'
  || E'    select coalesce(array_agg(s.shop_id), ''{}'') into ok from public.shops s where s.active and not s.is_demo;\n'
  || E'  end if;\n');
select pg_temp.patch('public.app_work_shop(uuid,text,integer)',
  E'  return json_build_object(''current'', dv.shop_id,',
  E'  return json_build_object(''current'', dv.shop_id, ''view'', sid is null,');
