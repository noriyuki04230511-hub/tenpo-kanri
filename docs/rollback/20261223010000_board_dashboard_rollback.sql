-- 33本目（20261223010000_board_dashboard.sql）と34本目（20261223020000_board_people_fix.sql）を元に戻す。
-- いちばん簡単な戻し方は、下の update の1行だけ（ダッシュボードが開けなくなるだけで、記録は何も変わらない）。
-- 完全に戻すときは、先に画面（public/board.html の削除、index.html・kanri.html の入口）を前の版に戻してから、全部を実行する。
begin;
update public.shops set board_on = false, board_staff = false;
CREATE OR REPLACE FUNCTION public.app_report(p_device uuid, p_secret text, p_from date, p_to date, p_shop integer)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare dv public.devices; ids integer[]; ms integer[]; out json;
begin
  select * into dv from public.devices d where d.id = p_device and d.revoked_at is null
     and d.secret_hash = encode(sha256(convert_to(p_secret,'UTF8')),'hex');
  if dv.id is null then raise exception 'device_not_registered' using errcode = '28000'; end if;
  if dv.role = 'table' then raise exception 'forbidden' using errcode = '42501'; end if;
  if dv.role = 'demo' then perform public.app__demo_history(); end if;
  if dv.role = 'manager' then
    select array_agg(distinct a2.shop_id) into ms from public.accounts a1
      join public.accounts a2 on a2.staff_id = a1.staff_id and a2.kind = 'manager' and a2.active
     where a1.login_id = dv.login_id and a1.staff_id is not null and a1.kind = 'manager';
    ms := coalesce(ms, '{}') || dv.shop_id;
  end if;
  select array_agg(s.shop_id) into ids from public.shops s
   where s.active and case dv.role when 'manager' then s.shop_id = any(ms) when 'hq' then not s.is_demo else s.is_demo end
     and (p_shop is null or s.shop_id = p_shop or (dv.role = 'manager' and not (p_shop = any(ms))));
  ids := coalesce(ids, '{}');
  if p_to - p_from > 92 then p_from := p_to - 92; end if;
  with sh as (select shop_id, name, coalesce(area, 'エリア未設定') as area from public.shops where shop_id = any(ids)),
  v as (
    select v.*, (v.started_at at time zone 'Asia/Tokyo')::date as day,
           exists (select 1 from public.visit_segments g join public.segment_products sp on sp.segment_id = g.id
                    where g.visit_id = v.id and sp.proposed_at is not null) as proposed
      from public.visits v where v.shop_id = any(ids) and (v.started_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
  sv as (select s.* from public.surveys s where s.shop_id = any(ids) and (s.created_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
  -- ヒアリングの回答（1組 × 質問）。未選択は「未記入」として数える
  hq as (
    select v.id as visit_id, v.shop_id, v.result, q.k, coalesce(q.a, '未記入') as a
      from v join public.visit_hearings h on h.visit_id = v.id
      cross join lateral (values ('carrier', h.carrier), ('lines', h.family_lines), ('net', h.home_net)) q(k, a)),
  -- 1組 × 担当した人 × 商材
  gp as (
    select v.id as visit_id, v.shop_id, coalesce('s'||g.staff_id, 'h'||g.helper_id) as person, sp.product_key as k,
           bool_or(sp.proposed_at is not null) as p, bool_or(sp.won_at is not null) as w,
           coalesce(sum(sp.qty) filter (where sp.won_at is not null), 0)::integer as q
      from v join public.visit_segments g on g.visit_id = v.id join public.segment_products sp on sp.segment_id = g.id
     group by 1, 2, 3, 4),
  -- 1組 × 商材（担当が代わっても1組は1組）
  vp as (select visit_id, shop_id, k, bool_or(p) as p, bool_or(w) as w, sum(q)::integer as q from gp group by 1, 2, 3),
  -- 人ごとの接客した組
  pn as (
    select coalesce('s'||g.staff_id, 'h'||g.helper_id) as person, coalesce(max(st.display_name), max(hp.name)) as name,
           string_agg(distinct sn.name, '・') as shop, count(distinct v.id) as n
      from v join public.visit_segments g on g.visit_id = v.id
      left join public.staff st on st.staff_id = g.staff_id left join public.helpers hp on hp.id = g.helper_id
      join public.shops sn on sn.shop_id = v.shop_id group by 1)
  select json_build_object(
    'now', public.app__ms(now()), 'role', dv.role, 'from', p_from, 'to', p_to,
    'allShops', coalesce((select json_agg(json_build_object('id',s.shop_id,'name',s.name) order by s.shop_id) from public.shops s
                  where s.active and case dv.role when 'manager' then s.shop_id = any(ms) when 'hq' then not s.is_demo else s.is_demo end), '[]'::json),
    'total', (select json_build_object('visits',count(*),'guide',count(*) filter (where visit_type = 'in_guide'),
                'proposed',count(*) filter (where proposed),'won',count(*) filter (where result = 'won'),'open',count(*) filter (where ended_at is null)) from v),
    'byShop', coalesce((select json_agg(json_build_object('id',sh.shop_id,'name',sh.name,'area',sh.area,'visits',c.n,'guide',c.g,'proposed',c.p,'won',c.w,'sat',c.sat,'satN',c.satn) order by sh.shop_id)
      from sh left join lateral (
        select count(*) n, count(*) filter (where visit_type = 'in_guide') g, count(*) filter (where proposed) p, count(*) filter (where result = 'won') w,
               (select count(*) from sv where sv.shop_id = sh.shop_id and sv.answered) satn,
               (select round(avg((q_service + q_clarity)/2.0),1) from sv where sv.shop_id = sh.shop_id and sv.answered) sat
          from v where v.shop_id = sh.shop_id) c on true), '[]'::json),
    'byDay', (select json_agg(json_build_object('day',dd::date,'visits',c.n,'proposed',c.p,'won',c.w) order by dd)
      from generate_series(p_from::timestamp, p_to::timestamp, interval '1 day') dd
      left join lateral (select count(*) n, count(*) filter (where proposed) p, count(*) filter (where result = 'won') w from v where v.day = dd::date) c on true),
    'byType', (select json_agg(json_build_object('label',t.label,'visits',c.n,'won',c.w,'key',t.key,'timed',c.e,'avgMin',c.am,'sumMin',c.sm,'longN',c.ln) order by t.sort)
      from public.m_visit_types t left join lateral (select count(*) n, count(*) filter (where result = 'won') w,
               count(*) filter (where not auto_closed and ended_at - started_at <= interval '4 hours') e,
               round(avg(extract(epoch from (ended_at - started_at))/60) filter (where not auto_closed and ended_at - started_at <= interval '4 hours')) am,
               coalesce(round(sum(extract(epoch from (ended_at - started_at))/60) filter (where not auto_closed and ended_at - started_at <= interval '4 hours')), 0) sm,
               count(*) filter (where auto_closed or ended_at - started_at > interval '4 hours') ln
          from v where v.visit_type = t.key) c on true),
    'byAge', coalesce((select json_agg(json_build_object('age',a.age,'visits',a.n,'won',a.w) order by a.age)
      from (select coalesce(h.age_band, '未記入') age, count(*) n, count(*) filter (where v.result = 'won') w from v join public.visit_hearings h on h.visit_id = v.id group by 1) a), '[]'::json),
    'bySource', coalesce((select json_agg(json_build_object('src',a.src,'visits',a.n,'won',a.w) order by a.n desc, a.src)
      from (select h.source src, count(*) n, count(*) filter (where v.result = 'won') w from v join public.visit_hearings h on h.visit_id = v.id where h.source is not null group by 1) a), '[]'::json),
    'byOwner', coalesce((select json_agg(json_build_object('own',a.own,'visits',a.n,'won',a.w) order by a.own)
      from (select h.owner_present own, count(*) n, count(*) filter (where v.result = 'won') w from v join public.visit_hearings h on h.visit_id = v.id where h.owner_present is not null group by 1) a), '[]'::json),
    'hear', json_build_object(
      'n', (select count(*) from v join public.visit_hearings h on h.visit_id = v.id),
      'all', coalesce((select json_object_agg(y.k, y.rows) from (
               select x.k, json_agg(json_build_object('label',x.a,'visits',x.n,'won',x.w) order by x.n desc, x.a) as rows
                 from (select k, a, count(*) n, count(*) filter (where result = 'won') w from hq group by 1, 2) x group by x.k) y), '{}'::json),
      'shops', coalesce((select json_agg(json_build_object('name',sh.name,'sub',sh.area,
                 'n', (select count(*) from v join public.visit_hearings h on h.visit_id = v.id where v.shop_id = sh.shop_id),
                 'cells', coalesce((select json_object_agg(y.k, y.o) from (
                            select x.k, json_object_agg(x.a, x.n) as o
                              from (select k, a, count(*) n from hq where hq.shop_id = sh.shop_id group by 1, 2) x group by x.k) y), '{}'::json))
                 order by sh.area, sh.shop_id) from sh), '[]'::json)),
    'byStaff', coalesce((select json_agg(json_build_object('name',x.name,'shop',x.shop,'visits',x.n,'proposed',x.p,'won',x.w) order by x.n desc, x.name)
      from (select pn.name, pn.shop, pn.n,
                   (select count(distinct gp.visit_id) from gp where gp.person = pn.person and gp.p) as p,
                   (select count(distinct gp.visit_id) from gp where gp.person = pn.person and gp.w) as w from pn) x), '[]'::json),
    'byProduct', (select json_agg(json_build_object('label',p.label,'proposed',coalesce(c.p,0),'won',coalesce(c.w,0)) order by p.sort)
      from public.m_products p left join (select k, count(*) filter (where p) p, count(*) filter (where w) w from vp group by k) c on c.k = p.key),
    'products', (select json_agg(json_build_object('k',p.key,'label',p.label,'short',coalesce(p.short,p.label)) order by p.sort) from public.m_products p where p.active),
    'prod', json_build_object(
      'all', json_build_object('name','全体','visits',(select count(*) from v),
        'cells', coalesce((select json_object_agg(c.k, json_build_object('p',c.p,'w',c.w,'q',c.q))
                   from (select k, count(*) filter (where p) p, count(*) filter (where w) w, coalesce(sum(q),0) q from vp group by k) c), '{}'::json)),
      'areas', coalesce((select json_agg(json_build_object('name',a.area,'sub',a.shops||'店','visits',a.n,'cells',a.cells) order by a.area)
        from (select x.area, count(*) as shops, (select count(*) from v join sh s2 on s2.shop_id = v.shop_id where s2.area = x.area) as n,
                     coalesce((select json_object_agg(c.k, json_build_object('p',c.p,'w',c.w,'q',c.q))
                        from (select vp.k, count(*) filter (where vp.p) p, count(*) filter (where vp.w) w, coalesce(sum(vp.q),0) q
                                from vp join sh s3 on s3.shop_id = vp.shop_id where s3.area = x.area group by vp.k) c), '{}'::json) as cells
                from sh x group by x.area) a), '[]'::json),
      'shops', coalesce((select json_agg(json_build_object('name',sh.name,'sub',sh.area,'visits',(select count(*) from v where v.shop_id = sh.shop_id),
                 'cells', coalesce((select json_object_agg(c.k, json_build_object('p',c.p,'w',c.w,'q',c.q))
                    from (select k, count(*) filter (where p) p, count(*) filter (where w) w, coalesce(sum(q),0) q from vp where vp.shop_id = sh.shop_id group by k) c), '{}'::json))
                 order by sh.area, sh.shop_id) from sh), '[]'::json),
      'staff', coalesce((select json_agg(json_build_object('name',pn.name,'sub',pn.shop,'visits',pn.n,
                 'cells', coalesce((select json_object_agg(c.k, json_build_object('p',c.p,'w',c.w,'q',c.q))
                    from (select k, count(*) filter (where p) p, count(*) filter (where w) w, coalesce(sum(q),0) q from gp where gp.person = pn.person group by k) c), '{}'::json))
                 order by pn.n desc, pn.name) from pn), '[]'::json)),
    'ids', case when dv.role = 'manager' or (dv.role = 'hq' and exists (select 1 from public.accounts ax where ax.login_id = dv.login_id and ax.staff_id is not null)) then coalesce((
        select json_agg(json_build_object('shop', coalesce(sh.name, '全店'), 'name', st.display_name, 'id', a.login_id, 'kind', a.kind,
                 'set', a.pass_hash is not null,
                 'last', (select public.app__ms(max(d2.registered_at)) from public.devices d2 where d2.login_id = a.login_id))
               order by a.shop_id nulls first, st.sort, st.staff_id)
          from public.accounts a join public.staff st on st.staff_id = a.staff_id left join public.shops sh on sh.shop_id = a.shop_id
         where a.active and (a.shop_id = any(ids) or (a.shop_id is null and dv.role = 'hq' and p_shop is null))), '[]'::json) else '[]'::json end,
    'act', public.app__act_report(ids, p_from, p_to),
    'goal', public.app__goal_report(ids, p_from, p_to),
    'chk', public.app__check_report(ids, p_from, p_to),
    'actions', coalesce((select json_object_agg(a.k, a.n) from (select sa.action_key k, count(*) n from v join public.visit_segments g on g.visit_id = v.id
              join public.segment_actions sa on sa.segment_id = g.id where sa.undone_at is null group by 1) a), '{}'::json),
    'proc', (select json_build_object(
        'setupN', count(*) filter (where p.kind = 'setup'), 'setupAvg', round(avg(extract(epoch from (p.ended_at - p.started_at))/60) filter (where p.kind = 'setup')),
        'setupOver', count(*) filter (where p.kind = 'setup' and p.ended_at - p.started_at > interval '30 minutes'),
        'moveN', count(*) filter (where p.kind = 'move'), 'moveAvg', round(avg(extract(epoch from (p.ended_at - p.started_at))/60) filter (where p.kind = 'move')),
        'moveOver', count(*) filter (where p.kind = 'move' and p.ended_at - p.started_at > interval '30 minutes'),
        'fixN', count(*) filter (where p.fixed_at is not null))
      from v join public.visit_procedures p on p.visit_id = v.id where p.started_at is not null and p.ended_at is not null),
    'fixes', coalesce((select json_agg(x) from (
        select public.app__ms(p.fixed_at) as at, sn.name as shop, tb.name as tbl, p.kind, public.app__ms(p.started_at) as s,
               public.app__ms(p.pressed_at) as pressed, public.app__ms(p.ended_at) as e, p.fix_count as n,
               coalesce(fs.display_name, fh.name) as by, coalesce(ps.display_name, ph.name) as staff
          from v join public.visit_procedures p on p.visit_id = v.id
          join public.shops sn on sn.shop_id = v.shop_id join public.tables tb on tb.id = v.table_id
          left join public.staff fs on fs.staff_id = p.fixed_staff_id left join public.helpers fh on fh.id = p.fixed_helper_id
          left join public.staff ps on ps.staff_id = p.staff_id left join public.helpers ph on ph.id = p.helper_id
         where p.fixed_at is not null order by p.fixed_at desc limit 50) x), '[]'::json),
    'resv', (select json_build_object('total',count(*),'came',count(*) filter (where status in ('arrived','done')),
        'noshow',count(*) filter (where status = 'noshow'),'cancel',count(*) filter (where status = 'cancel'))
      from public.reservations r where r.shop_id = any(ids) and (r.reserved_at at time zone 'Asia/Tokyo')::date between p_from and p_to),
    'survey', (select json_build_object('shown',count(*),'n',count(*) filter (where answered),
        'service', case when count(*) filter (where answered) >= 5 then round(avg(q_service),1) end,
        'clarity', case when count(*) filter (where answered) >= 5 then round(avg(q_clarity),1) end,
        'returnYes', case when count(*) filter (where answered) >= 5 then round(100.0 * count(*) filter (where q_return = 'yes') / count(*) filter (where answered)) end) from sv),
    'recent', coalesce((select json_agg(r) from (
        select public.app__ms(v.started_at) as at, sn.name as shop, tb.name as tbl, t.label as type, h.age_band as age, h.purpose, v.result, v.phase, v.auto_closed as auto,
               (select string_agg(distinct coalesce(st.display_name, hp.name), '・') from public.visit_segments g
                  left join public.staff st on st.staff_id = g.staff_id left join public.helpers hp on hp.id = g.helper_id where g.visit_id = v.id) as staff,
               (select count(*) from vp where vp.visit_id = v.id and vp.p) as p,
               (select count(*) from vp where vp.visit_id = v.id and vp.w) as w,
               (select coalesce(sum(vp.q),0) from vp where vp.visit_id = v.id and vp.w) as q
          from v join public.shops sn on sn.shop_id = v.shop_id join public.tables tb on tb.id = v.table_id
          join public.m_visit_types t on t.key = v.visit_type left join public.visit_hearings h on h.visit_id = v.id
         order by v.started_at desc limit 40) r), '[]'::json)
  ) into out;
  return out;
end $function$

;
CREATE OR REPLACE FUNCTION public.app_floor(p_device uuid, p_secret text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare f jsonb := public.app__floor_full(p_device, p_secret)::jsonb; r text;
begin
  select role into r from public.devices where id = p_device;
  update public.devices set last_seen_at = now() where id = p_device and (last_seen_at is null or last_seen_at < now() - interval '10 minutes');
  if r = 'table' then
    f := f || jsonb_build_object('closed', '[]'::jsonb, 'feed', '[]'::jsonb, 'surveys', null, 'surveyAvg', null);
  end if;
  f := f || jsonb_build_object('fix', (
    select jsonb_build_object('own', exists (select 1 from public.devices d join public.accounts a on a.login_id = d.login_id and a.active
                                              join public.staff st on st.staff_id = a.staff_id and st.active and st.can_fix
                                             where d.id = p_device),
                              'name', (select st.display_name from public.fix_approvals fa join public.staff st on st.staff_id = fa.staff_id
                                        where fa.device_id = p_device and fa.expires_at > now()),
                              'until', (select public.app__ms(fa.expires_at) from public.fix_approvals fa where fa.device_id = p_device and fa.expires_at > now()))));
  return (f || jsonb_build_object('role', r))::json;
end $function$

;
drop function if exists public.app_board(uuid,text,date,date,integer);
commit;
