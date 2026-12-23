-- 33. 管理画面のダッシュボード（試行）。2026-12-23 代表「さくら店を見本を参考に実装してみて下さい（またすぐ元に戻せるように）」
-- ・店舗ごとの切り替え：shops.board_on（ダッシュボードを使う）、shops.board_staff（その店舗の卓用・スタッフのIDでも見られる）
--   最初は さくら（shop 11）だけ。見本店は練習のため、いつでも見られる。
-- ・入口 app_board：1店舗・期間（最大93日）と、比べるための直前の同じ日数の「1組ずつの記録」を返す。集計は画面側で行う。
--   お客様の情報は年代だけ。アンケートの回答は返さない。
-- ・元に戻す：update public.shops set board_on = false, board_staff = false;（画面は自動で使えなくなる。記録は何も変わらない）

alter table public.shops add column if not exists board_on boolean not null default false;
alter table public.shops add column if not exists board_staff boolean not null default false;
comment on column public.shops.board_on is '管理画面のダッシュボード（試行）を使う店舗';
comment on column public.shops.board_staff is 'ダッシュボードを、その店舗の卓用・スタッフのIDでも見られる';
update public.shops set board_on = true, board_staff = true where shop_id = 11;

create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

create function public.app_board(p_device uuid, p_secret text, p_from date, p_to date, p_shop integer) returns json
language plpgsql security definer set search_path = '' as $$
declare dv public.devices; ms integer[]; ids integer[]; s integer; me integer; f0 date; t date; f date;
begin
  select * into dv from public.devices d where d.id = p_device and d.revoked_at is null
     and d.secret_hash = encode(sha256(convert_to(p_secret,'UTF8')),'hex');
  if dv.id is null then raise exception 'device_not_registered' using errcode = '28000'; end if;
  if dv.role = 'demo' then perform public.app__demo_history(); end if;
  select a.staff_id into me from public.accounts a where a.login_id = dv.login_id and a.active;
  if dv.role = 'manager' then
    select array_agg(distinct a2.shop_id) into ms from public.accounts a1
      join public.accounts a2 on a2.staff_id = a1.staff_id and a2.kind = 'manager' and a2.active
     where a1.login_id = dv.login_id and a1.staff_id is not null and a1.kind = 'manager';
    ms := coalesce(ms, '{}') || dv.shop_id;
  end if;
  select array_agg(sh.shop_id order by sh.shop_id) into ids from public.shops sh
   where sh.active and case dv.role
     when 'manager' then sh.shop_id = any(ms) and sh.board_on
     when 'hq' then not sh.is_demo and sh.board_on
     when 'table' then sh.shop_id = dv.shop_id and sh.board_on and sh.board_staff
     when 'demo' then sh.is_demo
     else false end;
  if ids is null then raise exception 'board_off' using errcode = '42501'; end if;
  s := case when p_shop = any(ids) then p_shop when dv.shop_id = any(ids) then dv.shop_id else ids[1] end;
  t := least(coalesce(p_to, (now() at time zone 'Asia/Tokyo')::date), (now() at time zone 'Asia/Tokyo')::date);
  f := coalesce(p_from, t - 6);
  if f > t then f := t; end if;
  if t - f > 92 then f := t - 92; end if;
  f0 := f - (t - f + 1);
  return (
  with v as (
    select v.* from public.visits v
     where v.shop_id = s and (v.started_at at time zone 'Asia/Tokyo')::date between f0 and t),
  seg as (
    select g.id, g.visit_id, g.stage, coalesce('s'||g.staff_id, 'h'||g.helper_id) as p, g.started_at,
           lead(g.started_at) over (partition by g.visit_id order by g.started_at, g.id) as nx
      from public.visit_segments g where g.visit_id in (select id from v)),
  sv as (
    select seg.visit_id, json_agg(json_array(seg.p,
             round((extract(epoch from (least(coalesce(seg.nx, 'infinity'::timestamptz), coalesce(v.won_at, v.ended_at, 'infinity'::timestamptz)) - seg.started_at)) / 60)::numeric, 1))
             order by seg.started_at) as parts
      from seg join v on v.id = seg.visit_id
     where seg.stage = 'serve' and least(coalesce(seg.nx, 'infinity'::timestamptz), coalesce(v.won_at, v.ended_at, 'infinity'::timestamptz)) < 'infinity'::timestamptz
     group by seg.visit_id),
  pp as (
    select seg.visit_id, json_agg(json_array(seg.p, sp.product_key, sp.proposed_at is not null, case when sp.won_at is not null then coalesce(sp.qty, 1) else 0 end)) as rows,
           sum(case when sp.product_key = 'carrier' and sp.won_at is not null then coalesce(sp.qty, 1) else 0 end) as q
      from seg join public.segment_products sp on sp.segment_id = seg.id
     group by seg.visit_id),
  pr as (
    select p.visit_id, p.kind, json_build_object(
             'p', coalesce('s'||p.staff_id, 'h'||p.helper_id),
             'm', case when not coalesce(p.skipped, false) and p.started_at is not null and p.ended_at is not null
                       then round((extract(epoch from (p.ended_at - p.started_at)) / 60)::numeric, 1) end,
             'sk', coalesce(p.skipped, false), 'st', public.app__ms(p.started_at), 'fx', coalesce(p.fix_count, 0), 'it', p.items) as o
      from public.visit_procedures p where p.visit_id in (select id from v)),
  rows as (
    select v.started_at, json_build_object(
      'id', left(v.id::text, 8), 't', public.app__ms(v.started_at), 'ty', v.visit_type, 'hb', v.hearing_by, 'age', h.age_band,
      'r', v.result, 'wa', public.app__ms(v.won_at), 'ea', public.app__ms(v.ended_at), 'ac', coalesce(v.auto_closed, false),
      'rc', coalesce('s'||v.reception_staff_id, 'h'||v.reception_helper_id),
      'hm', case when v.hearing_by <> 'none' and h.answered_at is not null and h.answered_at >= v.started_at
                 then round((extract(epoch from (h.answered_at - v.started_at)) / 60)::numeric, 1) end,
      'sv', coalesce(sv.parts, '[]'::json), 'su', su.o, 'mv', mv.o, 'pp', coalesce(pp.rows, '[]'::json), 'q', coalesce(pp.q, 0),
      'ck', v.checks, 'ho', (v.handover->>'chg')::boolean, 'rs', v.reservation_id is not null, 'tb', tb.name) as o
      from v left join public.visit_hearings h on h.visit_id = v.id
      left join sv on sv.visit_id = v.id left join pp on pp.visit_id = v.id
      left join pr su on su.visit_id = v.id and su.kind = 'setup'
      left join pr mv on mv.visit_id = v.id and mv.kind = 'move'
      left join public.tables tb on tb.id = v.table_id),
  keys as (
    select 's'||st.staff_id as k from public.staff st
     where st.active and (st.shop_id = s or exists (select 1 from public.staff_shops x where x.staff_id = st.staff_id and x.shop_id = s))
    union select 's'||reception_staff_id from v where reception_staff_id is not null
    union select 'h'||reception_helper_id from v where reception_helper_id is not null
    union select p from seg where p is not null
    union select o->>'p' from pr where o->>'p' is not null),
  people as (
    select k.k, coalesce(st.display_name, case when he.id is not null then coalesce(nullif(he.name, ''), oc.name, he.company_other, '応援') || '（応援）' end, '不明') as n,
           coalesce(st.role, case when he.id is not null then '応援' end) as r,
           st.staff_id is not null and (st.shop_id = s or exists (select 1 from public.staff_shops x where x.staff_id = st.staff_id and x.shop_id = s)) as home,
           coalesce(st.sort, 999) as so
      from keys k
      left join public.staff st on k.k like 's%' and st.staff_id = substr(k.k, 2)::integer
      left join public.helpers he on k.k like 'h%' and he.id::text = substr(k.k, 2)
      left join public.outsource_companies oc on oc.company_id = he.company_id)
  select json_build_object(
    'now', public.app__ms(now()), 'role', dv.role, 'me', case when me is not null then 's'||me end,
    'shops', (select json_agg(json_build_object('id', sh.shop_id, 'name', sh.name) order by sh.shop_id) from public.shops sh where sh.shop_id = any(ids)),
    'shop', s, 'from', f, 'to', t, 'prevFrom', f0,
    'people', coalesce((select json_agg(json_build_object('k', k, 'n', n, 'r', r, 'home', home) order by not home, so, n) from people), '[]'::json),
    'types', (select json_agg(json_build_object('k', key, 'l', label, 'g', grp, 'sh', skips_hearing) order by sort) from public.m_visit_types where active),
    'products', (select json_agg(json_build_object('k', key, 'l', coalesce(short, label)) order by sort) from public.m_products where active),
    'visits', coalesce((select json_agg(o order by started_at) from rows), '[]'::json))
  );
end $$;
revoke execute on function public.app_board(uuid, text, date, date, integer) from public, authenticated;
grant execute on function public.app_board(uuid, text, date, date, integer) to anon;

-- 管理画面と卓の画面に「ダッシュボードを使える店舗か」を返す（入口の切り替えにだけ使う）
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$json_build_object('id',s.shop_id,'name',s.name) order by s.shop_id) from public.shops s$a$,
  $b$json_build_object('id',s.shop_id,'name',s.name,'board',s.board_on or s.is_demo) order by s.shop_id) from public.shops s$b$);
select pg_temp.patch('public.app_floor(uuid,text)',
  $a$  return (f || jsonb_build_object('role', r))::json;$a$,
  $b$  f := f || jsonb_build_object('board', coalesce((select sh.is_demo or (sh.board_on and (r <> 'table' or sh.board_staff))
                                              from public.shops sh where sh.shop_id = (f->'shop'->>'id')::integer), false));
  return (f || jsonb_build_object('role', r))::json;$b$);
