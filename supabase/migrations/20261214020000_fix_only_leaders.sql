-- 32. 記録の修正は、店長と巡回だけ（2026-12-14 代表の指示「組織図を確認して店長もしくは巡回するアカウント以外は修正できないようにして下さい」）
-- 対象（保存済みの記録を消す・書き換える操作）：
--   ①手続きの完了時刻を直す・時刻を指定して完了にする　②押し間違いの取り消し（出勤・退勤・応援スタッフ・卓・予約）
--   ③受付の取り消し（来店区分の選び直しを含む）　④成約の取り消し（「1つ前に戻る」で成約の前まで戻す）
-- 修正できるのは、staff.can_fix の人（組織図の店長・店長役割・SV・巡回・本部長）。
--   ・その人の個人IDでログインした端末は、そのまま修正できる
--   ・ほかの端末では、その人がIDとパスワードを入れると、その端末で5分間だけ修正できる（app_fix_auth）
-- 見本店は練習のため、誰でも修正できる。
-- 誰が確認したかは操作の履歴（events）に残す。

alter table public.staff add column if not exists can_fix boolean not null default false;
comment on column public.staff.can_fix is '記録の修正（完了時刻・取り消し・受付の取り消し・成約の取り消し）を確認できる人。組織図の店長・店長役割・SV・巡回・本部長';

create table if not exists public.fix_approvals (
  device_id uuid primary key references public.devices(id) on delete cascade,
  shop_id integer not null,
  staff_id integer not null references public.staff(staff_id),
  login_id text not null,
  approved_at timestamptz not null default now(),
  expires_at timestamptz not null
);
alter table public.fix_approvals enable row level security;
revoke all on public.fix_approvals from anon, authenticated;

-- 組織図（人員所属台帳 2026-11-06〜11-09）で、店長・店長役割・SV・巡回・本部長にあたる人
update public.staff set can_fix = true where staff_id in (
  53,  -- 黒崎（島倉） 芽：尼崎 店長役割
  51,  -- 青木 ちあき：天理 店長役割
  38,  -- 田中 悠暉：店長（天理・交野・和歌山のマネージャー）
  4,   -- 中嶋 宏太：店長（なめがわ店長・栗橋の責任者）
  41,  -- 菅野 雅人：さくら店長
  31,  -- 橋野 大輔：岸和田 店長役割
  44,  -- 西村 泰秀：西宮店長
  26,  -- 松原 大陽：関西外販の責任者（店長）
  36,  -- 浅井 隆介：店長／関西全店SV
  43,  -- 藤岡 颯人：関西全店SV
  55,  -- 松﨑 祥悟：本部長（関東）
  56, 57, 58, 59, 60  -- 巡回：中村 勇登・大倉 良太・谷口 楓雅・井上 翔太・内河 優菜
);

create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

-- この端末で、いま修正してよい人（内部用）。見本店は 0、修正できないときは null
create function public.app__fix_ok(p_device uuid, s integer) returns integer
language sql stable security definer set search_path = '' as $$
  select case
    when (select sh.is_demo from public.shops sh where sh.shop_id = s) then 0
    else coalesce(
      (select st.staff_id from public.devices d
         join public.accounts a on a.login_id = d.login_id and a.active
         join public.staff st on st.staff_id = a.staff_id and st.active and st.can_fix
        where d.id = p_device
          and (a.kind = 'hq' or a.shop_id = s or exists (select 1 from public.staff_shops ss where ss.staff_id = st.staff_id and ss.shop_id = s))),
      (select f.staff_id from public.fix_approvals f where f.device_id = p_device and f.shop_id = s and f.expires_at > now()))
  end
$$;
revoke execute on function public.app__fix_ok(uuid, integer) from public, anon, authenticated;

-- 店長・巡回の確認（入口）。p_id と p_password で確認し、この端末で5分間だけ修正できるようにする。p_id が空なら確認を終える
create function public.app_fix_auth(p_device uuid, p_secret text, p_id text, p_password text) returns json
language plpgsql security definer set search_path = '' as $$
declare s integer := public.app__wshop(p_device, p_secret); a public.accounts; st public.staff;
begin
  if coalesce(trim(p_id), '') = '' then
    delete from public.fix_approvals where device_id = p_device;
    return json_build_object('ok', true, 'ended', true);
  end if;
  select * into a from public.accounts where login_id = lower(trim(p_id)) and active;
  if a.login_id is null then perform pg_sleep(0.3); return json_build_object('error', 'login_failed'); end if;
  if a.locked_until is not null and a.locked_until > now() then return json_build_object('error', 'locked'); end if;
  if a.pass_hash is null then return json_build_object('error', 'need_setup'); end if;
  if p_password is null or a.pass_hash <> extensions.crypt(p_password, a.pass_hash) then
    update public.accounts set failed = case when failed + 1 >= 5 then 0 else failed + 1 end,
           locked_until = case when failed + 1 >= 5 then now() + interval '5 minutes' end where login_id = a.login_id;
    insert into public.events(shop_id,device_id,action,target_table,target_id) values (s, p_device, 'fix_auth.failed', 'accounts', a.login_id);
    return json_build_object('error', 'login_failed');
  end if;
  update public.accounts set failed = 0, locked_until = null where login_id = a.login_id;
  select * into st from public.staff where staff_id = a.staff_id and active;
  if st.staff_id is null or not st.can_fix
     or not (a.kind = 'hq' or a.shop_id = s or exists (select 1 from public.staff_shops ss where ss.staff_id = st.staff_id and ss.shop_id = s)) then
    insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id) values (s, p_device, a.staff_id, 'fix_auth.not_allowed', 'accounts', a.login_id);
    return json_build_object('error', 'not_allowed');
  end if;
  insert into public.fix_approvals(device_id, shop_id, staff_id, login_id, approved_at, expires_at)
    values (p_device, s, st.staff_id, a.login_id, now(), now() + interval '5 minutes')
    on conflict (device_id) do update set shop_id = excluded.shop_id, staff_id = excluded.staff_id, login_id = excluded.login_id,
      approved_at = excluded.approved_at, expires_at = excluded.expires_at;
  insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,reason)
    values (s, p_device, st.staff_id, 'fix_auth.ok', 'accounts', a.login_id, '記録の修正の確認（5分間）');
  return json_build_object('ok', true, 'name', st.display_name, 'until', public.app__ms(now() + interval '5 minutes'));
end $$;
revoke execute on function public.app_fix_auth(uuid, text, text, text) from public, authenticated;
grant execute on function public.app_fix_auth(uuid, text, text, text) to anon;

-- 卓の画面に「この端末でいま修正できるか」を返す
select pg_temp.patch('public.app_floor(uuid,text)',
  $a$  return (f || jsonb_build_object('role', r))::json;$a$,
  $b$  f := f || jsonb_build_object('fix', (
    select jsonb_build_object('own', exists (select 1 from public.devices d join public.accounts a on a.login_id = d.login_id and a.active
                                              join public.staff st on st.staff_id = a.staff_id and st.active and st.can_fix
                                             where d.id = p_device),
                              'name', (select st.display_name from public.fix_approvals fa join public.staff st on st.staff_id = fa.staff_id
                                        where fa.device_id = p_device and fa.expires_at > now()),
                              'until', (select public.app__ms(fa.expires_at) from public.fix_approvals fa where fa.device_id = p_device and fa.expires_at > now()))));
  return (f || jsonb_build_object('role', r))::json;$b$);

-- ②押し間違いの取り消し
select pg_temp.patch('public.app_undo(uuid,text,text,text)',
  $a$begin
  if p_kind = 'clock_in'$a$,
  $b$begin
  if public.app__fix_ok(p_device, s) is null then return json_build_object('error', 'fix_not_allowed'); end if;
  insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,reason)
    values (s, p_device, nullif(public.app__fix_ok(p_device, s), 0), 'fix.approved', 'undo', p_kind || ':' || coalesce(p_id, ''), '取り消しの確認');
  if p_kind = 'clock_in'$b$);

-- ③受付の取り消し
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$    if ex.id is not null and ex.ended_at is null then
      delete from public.visit_procedures where visit_id = vid;$a$,
  $b$    if ex.id is not null and ex.ended_at is null then
      if public.app__fix_ok(p_device, s) is null then raise exception 'fix_not_allowed' using errcode = '42501'; end if;
      delete from public.visit_procedures where visit_id = vid;$b$);
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$        values (s, p_device, 'visit.void', 'visits', vid::text, to_jsonb(ex), '1つ前に戻る');$a$,
  $b$        values (s, p_device, 'visit.void', 'visits', vid::text, to_jsonb(ex) || jsonb_build_object('approved_by', nullif(public.app__fix_ok(p_device, s), 0)), '1つ前に戻る');$b$);

-- ④成約の取り消し（成約した接客を、成約の前の段階へ戻す保存）
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$  if ex.id is not null then
    if ex.ended_at is not null then return public.app_floor(p_device, p_secret); end if;
  else$a$,
  $b$  if ex.id is not null then
    if ex.ended_at is not null then return public.app_floor(p_device, p_secret); end if;
    if ex.result = 'won' and pw then
      if public.app__fix_ok(p_device, s) is null then raise exception 'fix_not_allowed' using errcode = '42501'; end if;
      insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,reason)
        values (s, p_device, nullif(public.app__fix_ok(p_device, s), 0), 'visit.unwon', 'visits', vid::text,
                jsonb_build_object('result', ex.result, 'won_at', ex.won_at, 'phase', ex.phase), '成約の取り消し（1つ前に戻る）');
    end if;
  else$b$);

-- ①手続きの完了時刻の修正・時刻を指定して完了
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$          if ne < pr.started_at - interval '1 second' then raise exception 'bad_proc_time' using errcode = '22023'; end if;$a$,
  $b$          if ne < pr.started_at - interval '1 second' then raise exception 'bad_proc_time' using errcode = '22023'; end if;
          if public.app__fix_ok(p_device, s) is null then raise exception 'fix_not_allowed' using errcode = '42501'; end if;$b$);
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$'by', fx->>'by', 'count', pr.fix_count + 1),$a$,
  $b$'by', fx->>'by', 'count', pr.fix_count + 1, 'approved_by', nullif(public.app__fix_ok(p_device, s), 0)),$b$);
