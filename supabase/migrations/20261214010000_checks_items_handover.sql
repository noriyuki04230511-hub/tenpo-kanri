-- 31. 工程ごとの確認事項・手続きの内容・引き継ぎ（2026-12-14 代表の指示）
-- ①70歳以上のお客様：登録担当を入れた時点で「ご家族への架電」の確認、YM契約は登録完了後に「レンサ様フォローコールの案内のサイン」の確認
-- ②顧客登録：SIM登録・端末登録の台数／初期設定（旧「データ移行」）：データ移行の有無と5項目 → 内容ごと・スタッフごとの平均時間
-- ③成約時の引き継ぎ：担当者が変わるか、施策（CB）・キャンペーン・割引・設定手数料・予約番号・注意事項（記入）
-- 受け取る値は決まった項目だけに絞って保存する（それ以外は捨てる）。注意事項の記入は400文字まで。
-- 古い画面（この項目を送らない画面）からの保存では、既存の値を消さない。
alter table public.visits
  add column if not exists checks jsonb,
  add column if not exists handover jsonb;
alter table public.visit_procedures
  add column if not exists items jsonb;
comment on column public.visits.checks is '工程ごとの確認事項 {fam:{by,at} ご家族への架電, fc:{ym,ok,by,at} フォローコールの案内のサイン}';
comment on column public.visits.handover is '成約時の引き継ぎ {chg, cb[], cp[], dc[], fee, rno, note, txt(400字まで), by, at}';
comment on column public.visit_procedures.items is '手続きの内容 顧客登録{sim,dev 0〜6（6＝6台以上）}／初期設定{data y|n, card, content, cont, sup, cp}';

create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

-- 決まった項目だけを残す（内部用）
create function public.app__clean_checks(p jsonb, old jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select nullif(jsonb_strip_nulls(jsonb_build_object(
    'fam', case when jsonb_typeof(p->'fam') = 'object' and (p->'fam'->>'by') ~ '^(s[0-9]{1,9}|h[0-9a-fA-F-]{36})$'
                then jsonb_build_object('by', p->'fam'->>'by', 'at', coalesce(old->'fam'->'at', to_jsonb(public.app__ms(now())))) end,
    'fc', case when jsonb_typeof(p->'fc') = 'object' and jsonb_typeof(p->'fc'->'ym') = 'boolean'
               then jsonb_strip_nulls(jsonb_build_object(
                 'ym', p->'fc'->'ym',
                 'ok', case when (p->'fc'->>'ym') = 'true' and (p->'fc'->>'ok') = 'true' then true end,
                 'by', case when (p->'fc'->>'by') ~ '^(s[0-9]{1,9}|h[0-9a-fA-F-]{36})$' then p->'fc'->>'by' end,
                 'at', coalesce(old->'fc'->'at', to_jsonb(public.app__ms(now()))))) end
  )), '{}'::jsonb)
$$;

create function public.app__clean_handover(p jsonb, old jsonb) returns jsonb
language sql stable security definer set search_path = '' as $$
  select case
    when jsonb_typeof(p) <> 'object' then null
    when (p->>'chg') = 'false' then jsonb_build_object('chg', false, 'at', coalesce(old->'at', to_jsonb(public.app__ms(now()))))
    when (p->>'chg') = 'true' then jsonb_strip_nulls(jsonb_build_object(
      'chg', true,
      'cb', (select coalesce(jsonb_agg(distinct x), '[]'::jsonb) from jsonb_array_elements_text(case when jsonb_typeof(p->'cb') = 'array' then p->'cb' else '[]'::jsonb end) x where x in ('dev','cash')),
      'cp', (select coalesce(jsonb_agg(distinct x), '[]'::jsonb) from jsonb_array_elements_text(case when jsonb_typeof(p->'cp') = 'array' then p->'cp' else '[]'::jsonb end) x where x in ('intro','hikari','denki')),
      'dc', (select coalesce(jsonb_agg(distinct x), '[]'::jsonb) from jsonb_array_elements_text(case when jsonb_typeof(p->'dc') = 'array' then p->'dc' else '[]'::jsonb end) x where x in ('net','oyako','denki','card')),
      'fee', case when p->>'fee' in ('y','n') then p->>'fee' end,
      'rno', case when p->>'rno' in ('y','n') then p->>'rno' end,
      'note', case when p->>'note' in ('y','n') then p->>'note' end,
      'txt', case when p->>'note' = 'y' then nullif(left(btrim(p->>'txt'), 400), '') end,
      'by', case when (p->>'by') ~ '^(s[0-9]{1,9}|h[0-9a-fA-F-]{36})$' then p->>'by' end,
      'at', coalesce(old->'at', to_jsonb(public.app__ms(now())))))
    else old end
$$;

create function public.app__clean_items(k text, p jsonb) returns jsonb
language sql immutable security definer set search_path = '' as $$
  select case
    when jsonb_typeof(p) <> 'object' then null
    when k = 'setup' then nullif(jsonb_strip_nulls(jsonb_build_object(
      'sim', case when (p->>'sim') ~ '^[0-6]$' then (p->>'sim')::integer end,
      'dev', case when (p->>'dev') ~ '^[0-6]$' then (p->>'dev')::integer end)), '{}'::jsonb)
    else nullif(jsonb_strip_nulls(jsonb_build_object(
      'data', case when p->>'data' in ('y','n') then p->>'data' end,
      'card', case when (p->>'card') = 'true' then true end,
      'content', case when (p->>'content') = 'true' then true end,
      'cont', case when (p->>'cont') = 'true' then true end,
      'sup', case when (p->>'sup') = 'true' then true end,
      'cp', case when (p->>'cp') = 'true' then true end)), '{}'::jsonb) end
$$;
revoke execute on function public.app__clean_checks(jsonb,jsonb) from public, anon, authenticated;
revoke execute on function public.app__clean_handover(jsonb,jsonb) from public, anon, authenticated;
revoke execute on function public.app__clean_items(text,jsonb) from public, anon, authenticated;

-- 保存：確認事項・引き継ぎ（成約の前まで戻したら引き継ぎは消す）
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'      rev = rev + 1, rev_device = p_device, rev_at = now()\n   where id = vid;',
  E'      checks = case when p_visit ? ''chk'' then public.app__clean_checks(p_visit->''chk'', checks) else checks end,\n'
  || E'      handover = case when pw then null when p_visit ? ''ho'' then public.app__clean_handover(p_visit->''ho'', handover) else handover end,\n'
  || E'      rev = rev + 1, rev_device = p_device, rev_at = now()\n   where id = vid;');

-- 保存：手続きの内容
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'      insert into public.visit_procedures(visit_id,kind,started_at,ended_at,skipped,staff_id,helper_id)\n        values (vid, k, public.app__ts(p_visit->k->>''s''), public.app__ts(p_visit->k->>''e''), coalesce((p_visit->k->>''none'')::boolean, false),',
  E'      insert into public.visit_procedures(visit_id,kind,started_at,ended_at,skipped,staff_id,helper_id,items)\n        values (vid, k, public.app__ts(p_visit->k->>''s''), public.app__ts(p_visit->k->>''e''), coalesce((p_visit->k->>''none'')::boolean, false),');
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'and hp.id::text = lower(substr(p_visit->k->>''by'', 2))))\n        on conflict (visit_id, kind) do update set',
  E'and hp.id::text = lower(substr(p_visit->k->>''by'', 2))),\n                public.app__clean_items(k, p_visit->k->''it''))\n        on conflict (visit_id, kind) do update set\n          items = case when (p_visit->k) ? ''it'' then excluded.items else public.visit_procedures.items end,');

-- 読み出し
select pg_temp.patch('public.app__visit(public.visits)',
  E'''rev'', v.rev,',
  E'''chk'', v.checks, ''ho'', v.handover, ''rev'', v.rev,');
select pg_temp.patch('public.app__visit(public.visits)',
  E'''h''||p.fixed_helper_id)) end))',
  E'''h''||p.fixed_helper_id)) end,''it'',p.items))');
select pg_temp.patch('public.app__visit(public.visits)',
  E'''none'',nullif(p.skipped,false)))',
  E'''none'',nullif(p.skipped,false),''it'',p.items))');

-- 管理画面の集計（内部用）
create function public.app__check_report(p_ids integer[], p_from date, p_to date) returns json
language sql stable security definer set search_path = '' as $$
  with v as (
    select v.*, h.age_band
      from public.visits v left join public.visit_hearings h on h.visit_id = v.id
     where v.shop_id = any(p_ids) and (v.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
  sr as (select * from v where v.age_band in ('70〜74歳','75〜79歳','80〜84歳','85歳以上')),
  pr as (
    select p.kind, p.items, extract(epoch from (p.ended_at - p.started_at))/60 as m,
           coalesce(st.display_name, hp.name) as name
      from v join public.visit_procedures p on p.visit_id = v.id
      left join public.staff st on st.staff_id = p.staff_id left join public.helpers hp on hp.id = p.helper_id
     where p.started_at is not null and p.ended_at is not null and not p.skipped),
  mi as (
    select it.k, pr.m from pr cross join lateral (values
      ('data_y', pr.items->>'data' = 'y'), ('data_n', pr.items->>'data' = 'n'), ('card', (pr.items->>'card') = 'true'),
      ('content', (pr.items->>'content') = 'true'), ('cont', (pr.items->>'cont') = 'true'), ('sup', (pr.items->>'sup') = 'true'),
      ('cp', (pr.items->>'cp') = 'true'), ('none', pr.items is null)) it(k, b)
     where pr.kind = 'move' and it.b),
  hi as (
    select x.k from v cross join lateral (
      select 'cb_'||e from jsonb_array_elements_text(coalesce(v.handover->'cb','[]'::jsonb)) e
      union all select 'cp_'||e from jsonb_array_elements_text(coalesce(v.handover->'cp','[]'::jsonb)) e
      union all select 'dc_'||e from jsonb_array_elements_text(coalesce(v.handover->'dc','[]'::jsonb)) e
      union all select 'fee_'||(v.handover->>'fee') where v.handover ? 'fee'
      union all select 'rno_'||(v.handover->>'rno') where v.handover ? 'rno'
      union all select 'note_'||(v.handover->>'note') where v.handover ? 'note') x(k)
     where (v.handover->>'chg') = 'true')
  select json_build_object(
    'senior', (select json_build_object('n', count(*),
        'reg', count(*) filter (where exists (select 1 from public.visit_procedures p where p.visit_id = sr.id and p.kind = 'setup' and p.started_at is not null)),
        'fam', count(*) filter (where sr.checks ? 'fam'),
        'fc', count(*) filter (where sr.checks ? 'fc'),
        'ym', count(*) filter (where (sr.checks->'fc'->>'ym') = 'true'),
        'sign', count(*) filter (where (sr.checks->'fc'->>'ok') = 'true')) from sr),
    'setup', (select coalesce(json_agg(json_build_object('k', x.k, 'v', x.val, 'n', x.n, 'avg', x.avg) order by case x.k when 'sim' then 1 when 'dev' then 2 else 3 end, x.val), '[]'::json) from (
        select 'sim' as k, (pr.items->>'sim')::integer as val, count(*) as n, round(avg(pr.m)) as avg from pr where pr.kind = 'setup' and pr.items ? 'sim' group by 2
        union all
        select 'dev', (pr.items->>'dev')::integer, count(*), round(avg(pr.m)) from pr where pr.kind = 'setup' and pr.items ? 'dev' group by 2
        union all
        select 'none', null, count(*), round(avg(pr.m)) from pr where pr.kind = 'setup' and pr.items is null) x where x.n > 0),
    'move', (select coalesce(json_object_agg(x.k, json_build_object('n', x.n, 'avg', x.avg)), '{}'::json) from (
        select mi.k, count(*) as n, round(avg(mi.m)) as avg from mi group by 1) x),
    'staff', (select coalesce(json_agg(json_build_object('name', x.name, 'sn', x.sn, 'sa', x.sa, 'mn', x.mn, 'ma', x.ma) order by x.sn + x.mn desc, x.name), '[]'::json) from (
        select pr.name, count(*) filter (where pr.kind = 'setup') as sn, round(avg(pr.m) filter (where pr.kind = 'setup')) as sa,
               count(*) filter (where pr.kind = 'move') as mn, round(avg(pr.m) filter (where pr.kind = 'move')) as ma
          from pr where pr.name is not null group by 1) x),
    'handover', (select json_build_object('won', count(*) filter (where v.result = 'won'),
        'asked', count(*) filter (where v.handover is not null),
        'chg', count(*) filter (where (v.handover->>'chg') = 'true'),
        'items', (select coalesce(json_object_agg(y.k, y.n), '{}'::json) from (select hi.k, count(*) as n from hi group by 1) y)) from v))
$$;
revoke execute on function public.app__check_report(integer[],date,date) from public, anon, authenticated;

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'    ''goal'', public.app__goal_report(ids, p_from, p_to),',
  E'    ''goal'', public.app__goal_report(ids, p_from, p_to),\n    ''chk'', public.app__check_report(ids, p_from, p_to),');

-- 「データ移行」の手続きは「初期設定」と呼ぶ（データ移行は初期設定の中の1項目）
select pg_temp.patch(p.oid::regprocedure, '／データ移行 ', '／初期設定 ') from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'app__day_text';
select pg_temp.patch(p.oid::regprocedure, '顧客登録・データ移行が終わったら', '顧客登録・初期設定が終わったら') from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'app__ops_eval';
