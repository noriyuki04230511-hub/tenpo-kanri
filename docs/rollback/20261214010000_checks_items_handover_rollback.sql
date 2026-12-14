-- 元に戻す手順：20261214010000_checks_items_handover（2026-12-14）
-- 先に画面（public/index.html・public/kanri.html）を 1つ前のコミットに戻してから実行する。追加した列（visits.checks・visits.handover・visit_procedures.items）は残す（記録を消さないため）。
CREATE OR REPLACE FUNCTION public.app_save_visit(p_device uuid, p_secret text, p_visit jsonb)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  s integer := public.app__wshop(p_device, p_secret);
  vid uuid := (p_visit->>'id')::uuid;
  ex public.visits; tb public.tables; seg jsonb; gid uuid; k text;
  pr public.visit_procedures; fx jsonb; ne timestamptz; fat timestamptz; fsid integer; fhid uuid;
  recv text := p_visit->>'recv'; h jsonb := p_visit->'h';
  closed boolean := coalesce((p_visit->>'closed')::boolean, false);
  ost integer; ohid uuid; ofound boolean;
  pw boolean := coalesce(p_visit->>'phase', '') in ('hearing','ready','serving');
begin
  select * into ex from public.visits where id = vid;
  if ex.id is not null and ex.shop_id <> s then raise exception 'forbidden' using errcode = '42501'; end if;
  if ex.id is not null and ex.rev_device is distinct from p_device and (ex.ended_at is not null
     or (jsonb_typeof(p_visit->'rev') = 'number' and (p_visit->>'rev')::integer < ex.rev)) then
    insert into public.events(shop_id,device_id,action,target_table,target_id,before,after,reason)
      values (s, p_device, 'visit.conflict', 'visits', vid::text, jsonb_build_object('rev', ex.rev, 'phase', ex.phase, 'ended', ex.ended_at is not null),
              jsonb_build_object('rev', p_visit->'rev', 'phase', p_visit->'phase', 'void', p_visit->'void', 'closed', p_visit->'closed'), '別の端末で先に保存されていたため、この保存は反映していません');
    return (public.app_floor(p_device, p_secret)::jsonb || jsonb_build_object('conflict', vid))::json;
  end if;
  -- 「1つ前に戻る」で受付そのものを取り消したとき。記録は消すが、取り消した事実と中身は操作の履歴に残す
  if coalesce((p_visit->>'void')::boolean, false) then
    if ex.id is not null and ex.ended_at is null then
      delete from public.visit_procedures where visit_id = vid;
      delete from public.segment_actions where segment_id in (select id from public.visit_segments where visit_id = vid);
      delete from public.segment_products where segment_id in (select id from public.visit_segments where visit_id = vid);
      delete from public.visit_segments where visit_id = vid;
      delete from public.visit_hearings where visit_id = vid;
      delete from public.surveys where visit_id = vid;
      delete from public.visits where id = vid;
      update public.reservations set status = 'seated', arrived_at = null where id = ex.reservation_id and status = 'arrived';
      insert into public.events(shop_id,device_id,action,target_table,target_id,before,reason)
        values (s, p_device, 'visit.void', 'visits', vid::text, to_jsonb(ex), '1つ前に戻る');
    end if;
    return public.app_floor(p_device, p_secret);
  end if;
  if ex.id is not null then
    if ex.ended_at is not null then return public.app_floor(p_device, p_secret); end if;
  else
    select * into tb from public.tables where id = (p_visit->>'tid')::uuid and shop_id = s and removed_at is null;
    if not found then raise exception 'table_not_found' using errcode = '42501'; end if;
    insert into public.visits(id,shop_id,table_id,visit_type,reception_staff_id,reception_helper_id,started_at,reservation_id,device_id)
      values (vid, s, tb.id, p_visit->>'type',
              case when recv like 's%' then substr(recv,2)::integer end, case when recv like 'h%' then substr(recv,2)::uuid end,
              coalesce(public.app__ts(p_visit->>'at'), now()), tb.reservation_id, p_device);
    update public.reservations set status = 'arrived', arrived_at = now() where id = tb.reservation_id and status in ('booked','seated');
  end if;

  update public.visits set
      hearing_by = coalesce(p_visit->>'by', hearing_by),
      phase = case when closed then 'closed' else coalesce(p_visit->>'phase', phase) end,
      result = case when pw then (case when closed then 'lost' end) else coalesce(p_visit->>'result', result) end,
      won_at = case when pw then null when p_visit->>'result' = 'won' then coalesce(won_at, now()) else won_at end,
      ended_at = case when closed then now() end,
      rev = rev + 1, rev_device = p_device, rev_at = now()
   where id = vid;

  if h is not null and jsonb_typeof(h) = 'object' and (h->>'age' is not null or h->>'purpose' is not null or h->>'carrier' is not null or h->>'lines' is not null or h->>'net' is not null) then
    if h->>'carrier' is null or (coalesce(ex.visit_type, p_visit->>'type', '') not in ('out','fix','event')
        and (h->>'age' is null or h->>'purpose' is null or h->>'lines' is null or h->>'net' is null)) then
      raise exception 'hearing_incomplete' using errcode = '22023';
    end if;
    insert into public.visit_hearings(visit_id,age_band,purpose,carrier,family_lines,home_net,source,owner_present,extras)
      values (vid, h->>'age', h->>'purpose', h->>'carrier', h->>'lines', h->>'net', left(h->>'src', 60), left(h->>'own', 20),
              array(select jsonb_array_elements_text(case when jsonb_typeof(h->'extra') = 'array' then h->'extra' else '[]'::jsonb end)))
      on conflict (visit_id) do update set age_band = excluded.age_band, purpose = excluded.purpose, carrier = excluded.carrier,
              family_lines = excluded.family_lines, home_net = excluded.home_net, source = excluded.source, owner_present = excluded.owner_present, extras = excluded.extras;
  end if;

  for seg in select * from jsonb_array_elements(case when jsonb_typeof(p_visit->'segs') = 'array' then p_visit->'segs' else '[]'::jsonb end) loop
    gid := (seg->>'id')::uuid;
    insert into public.visit_segments(id,visit_id,staff_id,helper_id,stage,started_at)
      values (gid, vid, case when seg->>'sid' like 's%' then substr(seg->>'sid',2)::integer end,
              case when seg->>'sid' like 'h%' then substr(seg->>'sid',2)::uuid end, coalesce(seg->>'stage','serve'), clock_timestamp())
      on conflict (id) do nothing;
    if not exists (select 1 from public.visit_segments where id = gid and visit_id = vid) then
      raise exception 'forbidden' using errcode = '42501';
    end if;
    insert into public.segment_products(segment_id,product_key,proposed_at,won_at)
      select gid, q.key,
             case when q.key in (select jsonb_array_elements_text(coalesce(seg->'p','[]'::jsonb))) then now() end,
             case when q.key in (select jsonb_array_elements_text(coalesce(seg->'w','[]'::jsonb))) then now() end
        from (select distinct jsonb_array_elements_text(coalesce(seg->'p','[]'::jsonb) || coalesce(seg->'w','[]'::jsonb)) as key) q
      on conflict (segment_id, product_key) do update set
        proposed_at = case when excluded.proposed_at is null then null else coalesce(public.segment_products.proposed_at, excluded.proposed_at) end,
        won_at = case when excluded.won_at is null then null else coalesce(public.segment_products.won_at, excluded.won_at) end;
    update public.segment_products sp
       set qty = case when sp.won_at is not null and (seg->'q'->>sp.product_key) ~ '^[1-9][0-9]?$' then (seg->'q'->>sp.product_key)::integer else 1 end
     where sp.segment_id = gid;
    delete from public.segment_products sp where sp.segment_id = gid
       and sp.product_key not in (select jsonb_array_elements_text(coalesce(seg->'p','[]'::jsonb) || coalesce(seg->'w','[]'::jsonb)));
    insert into public.segment_actions(segment_id,action_key)
      select gid, case a when 'est' then 'estimate' when 'pros' then 'prospect' else 'card' end
        from jsonb_array_elements_text(coalesce(seg->'a','[]'::jsonb)) a
      on conflict (segment_id, action_key) do update set undone_at = null;
    update public.segment_actions sa set undone_at = now() where sa.segment_id = gid and sa.undone_at is null
       and sa.action_key not in (select case a when 'est' then 'estimate' when 'pros' then 'prospect' else 'card' end
                                   from jsonb_array_elements_text(coalesce(seg->'a','[]'::jsonb)) a);
  end loop;
  -- 「1つ前に戻る」で担当の選択を取り消したとき：送られてきた内容に無い担当の区間は消す
  if jsonb_typeof(p_visit->'segs') = 'array' then
    delete from public.segment_actions where segment_id in (select g.id from public.visit_segments g where g.visit_id = vid
        and g.id::text not in (select e->>'id' from jsonb_array_elements(p_visit->'segs') e));
    delete from public.segment_products where segment_id in (select g.id from public.visit_segments g where g.visit_id = vid
        and g.id::text not in (select e->>'id' from jsonb_array_elements(p_visit->'segs') e));
    delete from public.visit_segments g where g.visit_id = vid
        and g.id::text not in (select e->>'id' from jsonb_array_elements(p_visit->'segs') e);
  end if;

  if pw then delete from public.visit_procedures where visit_id = vid; end if;
  foreach k in array array['setup','move'] loop
    if not pw and jsonb_typeof(p_visit->k) = 'object' and p_visit->k = '{}'::jsonb then
      delete from public.visit_procedures where visit_id = vid and kind = k;
    end if;
    if not pw and jsonb_typeof(p_visit->k) = 'object' and p_visit->k <> '{}'::jsonb then
      select p.staff_id, p.helper_id, true into ost, ohid, ofound from public.visit_procedures p where p.visit_id = vid and p.kind = k;
      insert into public.visit_procedures(visit_id,kind,started_at,ended_at,skipped,staff_id,helper_id)
        values (vid, k, public.app__ts(p_visit->k->>'s'), public.app__ts(p_visit->k->>'e'), coalesce((p_visit->k->>'none')::boolean, false),
                (select ss.staff_id from public.staff_shops ss where ss.shop_id = s and (p_visit->k->>'by') ~ '^s[0-9]{1,9}$' and ss.staff_id::text = substr(p_visit->k->>'by', 2)),
                (select hp.id from public.helpers hp where hp.shop_id = s and (p_visit->k->>'by') ~ '^h[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' and hp.id::text = lower(substr(p_visit->k->>'by', 2))))
        on conflict (visit_id, kind) do update set
          staff_id = case when excluded.staff_id is not null or excluded.helper_id is not null then excluded.staff_id else public.visit_procedures.staff_id end,
          helper_id = case when excluded.staff_id is not null or excluded.helper_id is not null then excluded.helper_id else public.visit_procedures.helper_id end,
          started_at = coalesce(public.visit_procedures.started_at, excluded.started_at),
          ended_at = coalesce(public.visit_procedures.ended_at, excluded.ended_at),
          skipped = excluded.skipped;
      if coalesce(ofound, false) and (ost is not null or ohid is not null)
         and exists (select 1 from public.visit_procedures p where p.visit_id = vid and p.kind = k and p.ended_at is null
                      and (p.staff_id is distinct from ost or p.helper_id is distinct from ohid)) then
        insert into public.events(shop_id,device_id,action,target_table,target_id,before,after,reason)
          select s, p_device, 'procedure.handover', 'visit_procedures', vid::text||':'||k,
                 jsonb_build_object('by', coalesce('s'||ost, 'h'||ohid)), jsonb_build_object('by', coalesce('s'||p.staff_id, 'h'||p.helper_id)), '手続きの担当の交代'
            from public.visit_procedures p where p.visit_id = vid and p.kind = k;
      end if;
      ofound := false; ost := null; ohid := null;
      fx := p_visit->k->'fx';
      if jsonb_typeof(fx) = 'object' then
        select * into pr from public.visit_procedures where visit_id = vid and kind = k;
        ne := public.app__ts(p_visit->k->>'e'); fat := public.app__ts(fx->>'at');
        if pr.started_at is not null and ne is not null and fat is not null
           and (pr.fixed_at is null or fat > pr.fixed_at + interval '50 milliseconds') then
          if ne < pr.started_at - interval '1 second' then raise exception 'bad_proc_time' using errcode = '22023'; end if;
          fsid := (select ss.staff_id from public.staff_shops ss where ss.shop_id = s and (fx->>'by') ~ '^s[0-9]{1,9}$' and ss.staff_id::text = substr(fx->>'by', 2));
          fhid := (select hp.id from public.helpers hp where hp.shop_id = s and (fx->>'by') ~ '^h[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' and hp.id::text = lower(substr(fx->>'by', 2)));
          if fsid is null and fhid is null then raise exception 'bad_request' using errcode = '22023'; end if;
          update public.visit_procedures set ended_at = greatest(ne, started_at),
                 pressed_at = coalesce(pressed_at, public.app__ts(fx->>'from'), pr.ended_at),
                 fixed_at = fat, fixed_staff_id = fsid, fixed_helper_id = fhid, fix_count = fix_count + 1
           where visit_id = vid and kind = k;
          insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,after,reason)
            values (s, p_device, fsid, 'procedure.end_fix', 'visit_procedures', vid::text||':'||k,
              jsonb_build_object('ended_at', case when pr.fixed_at is null then coalesce(public.app__ts(fx->>'from'), pr.ended_at) else pr.ended_at end),
              jsonb_build_object('ended_at', greatest(ne, pr.started_at), 'started_at', pr.started_at, 'fixed_at', fat, 'by', fx->>'by', 'count', pr.fix_count + 1),
              '完了の押し忘れ：完了時刻の修正');
        end if;
      end if;
    end if;
  end loop;

  if not pw and (p_visit->>'result') = 'won' and not exists (select 1 from public.visit_segments g join public.segment_products sp on sp.segment_id = g.id
                  where g.visit_id = vid and sp.won_at is not null) then
    raise exception 'won_needs_product' using errcode = '22023';
  end if;
  if closed and (select v.result from public.visits v where v.id = vid) is distinct from 'won'
     and exists (select 1 from public.visit_segments g join public.segment_products sp on sp.segment_id = g.id
                  where g.visit_id = vid and sp.won_at is not null) then
    raise exception 'won_product_needs_won_close' using errcode = '22023';
  end if;
  if closed then
    update public.tables t set removed_at = now() where t.id = (select table_id from public.visits where id = vid) and t.is_auto;
    update public.reservations set status = 'done', closed_at = now()
     where id = (select reservation_id from public.visits where id = vid) and status = 'arrived';
  end if;
  insert into public.events(shop_id,device_id,action,target_table,target_id,after)
    values (s, p_device, case when closed then 'visit.close' else 'visit.save' end, 'visits', vid::text, p_visit);
  return public.app_floor(p_device, p_secret);
end $function$
;
CREATE OR REPLACE FUNCTION public.app__visit(v visits)
 RETURNS json
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select json_build_object(
    'id', v.id, 'tid', v.table_id,
    'recv', coalesce('s'||v.reception_staff_id, 'h'||v.reception_helper_id),
    'type', v.visit_type, 'at', public.app__ms(v.started_at), 'phase', v.phase, 'by', v.hearing_by,
    'rev', v.rev, 'rd', v.rev_device, 'ru', public.app__ms(v.rev_at),
    'result', case when v.phase in ('hearing','ready','serving') then null else v.result end, 'rid', v.reservation_id,
    'h', (select json_build_object('age',h.age_band,'purpose',h.purpose,'carrier',h.carrier,'lines',h.family_lines,'net',h.home_net,'src',h.source,'own',h.owner_present,'extra',to_json(h.extras))
            from public.visit_hearings h where h.visit_id = v.id),
    'segs', coalesce((select json_agg(json_build_object(
              'id', g.id, 'sid', coalesce('s'||g.staff_id, 'h'||g.helper_id), 'stage', g.stage,
              'p', coalesce((select json_agg(sp.product_key) from public.segment_products sp where sp.segment_id = g.id and sp.proposed_at is not null), '[]'::json),
              'w', coalesce((select json_agg(sp.product_key) from public.segment_products sp where sp.segment_id = g.id and sp.won_at is not null), '[]'::json),
              'q', coalesce((select json_object_agg(sp.product_key, sp.qty) from public.segment_products sp where sp.segment_id = g.id and sp.won_at is not null and sp.qty > 1), '{}'::json),
              'a', coalesce((select json_agg(case sa.action_key when 'estimate' then 'est' when 'prospect' then 'pros' else 'card' end)
                              from public.segment_actions sa where sa.segment_id = g.id and sa.undone_at is null), '[]'::json)
            ) order by g.started_at, g.id) from public.visit_segments g where g.visit_id = v.id), '[]'::json),
    'setup', coalesce((select json_strip_nulls(json_build_object('s',public.app__ms(p.started_at),'e',public.app__ms(p.ended_at),'by',coalesce('s'||p.staff_id, 'h'||p.helper_id),'fx',case when p.fixed_at is not null then json_build_object('from',public.app__ms(p.pressed_at),'at',public.app__ms(p.fixed_at),'by',coalesce('s'||p.fixed_staff_id, 'h'||p.fixed_helper_id)) end))
                         from public.visit_procedures p where p.visit_id = v.id and p.kind = 'setup'), '{}'::json),
    'move', coalesce((select json_strip_nulls(json_build_object('s',public.app__ms(p.started_at),'e',public.app__ms(p.ended_at),'by',coalesce('s'||p.staff_id, 'h'||p.helper_id),'fx',case when p.fixed_at is not null then json_build_object('from',public.app__ms(p.pressed_at),'at',public.app__ms(p.fixed_at),'by',coalesce('s'||p.fixed_staff_id, 'h'||p.fixed_helper_id)) end,'none',nullif(p.skipped,false)))
                         from public.visit_procedures p where p.visit_id = v.id and p.kind = 'move'), '{}'::json),
    'survey', exists(select 1 from public.surveys sv where sv.visit_id = v.id)) $function$
;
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
CREATE OR REPLACE FUNCTION public.app__day_text(p_att uuid, p_redo boolean)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a public.attendance; nm text; shop text; n integer; w integer; r integer; ro integer; rf integer; row_ integer; rfw integer;
  types text; prods text; pp integer; pw integer; pq integer; act text; t text;
begin
  select * into a from public.attendance where id = p_att;
  if a.id is null then return null; end if;
  select coalesce((select st.display_name from public.staff st where st.staff_id = a.staff_id),
                  (select hp.name from public.helpers hp where hp.id = a.helper_id)) into nm;
  select sh.name into shop from public.shops sh where sh.shop_id = a.shop_id;
  -- 接客した組（担当として記録が1つでもある組）と、そのうち成約した組。来店区分ごとにも出す
  with sv as (
    select v.visit_type, v.result from public.visits v
     where v.shop_id = a.shop_id and (v.started_at at time zone 'Asia/Tokyo')::date = a.work_date
       and exists (select 1 from public.visit_segments g where g.visit_id = v.id
                    and ((a.staff_id is not null and g.staff_id = a.staff_id) or (a.helper_id is not null and g.helper_id = a.helper_id))))
  select (select count(*) from sv), (select count(*) from sv where result = 'won'),
         (select string_agg(mt.label || '：' || c.n || '組→成約 ' || c.w || '組', E'\n' order by mt.sort)
            from public.m_visit_types mt join (select visit_type, count(*) n, count(*) filter (where result = 'won') w from sv group by 1) c on c.visit_type = mt.key)
    into n, w, types;
  -- 受付した組（アウトバウンド・什器付きは、成約した組も）
  select count(*), count(*) filter (where v.visit_type = 'out'), count(*) filter (where v.visit_type = 'fix'),
         count(*) filter (where v.visit_type = 'out' and v.result = 'won'), count(*) filter (where v.visit_type = 'fix' and v.result = 'won')
    into r, ro, rf, row_, rfw
    from public.visits v
   where v.shop_id = a.shop_id and (v.started_at at time zone 'Asia/Tokyo')::date = a.work_date
     and ((a.staff_id is not null and v.reception_staff_id = a.staff_id) or (a.helper_id is not null and v.reception_helper_id = a.helper_id));
  -- 商材ごとの提案→獲得（組で数える。件数は別に出す）。扱っている商材はすべて並べる
  with x as (
    select sp.product_key k,
           count(distinct g.visit_id) filter (where sp.proposed_at is not null) pn,
           count(distinct g.visit_id) filter (where sp.won_at is not null) wn,
           coalesce(sum(sp.qty) filter (where sp.won_at is not null), 0) q
      from public.visits v join public.visit_segments g on g.visit_id = v.id join public.segment_products sp on sp.segment_id = g.id
     where v.shop_id = a.shop_id and (v.started_at at time zone 'Asia/Tokyo')::date = a.work_date
       and ((a.staff_id is not null and g.staff_id = a.staff_id) or (a.helper_id is not null and g.helper_id = a.helper_id))
     group by 1)
  select string_agg(coalesce(p.short, p.label) || '：提案 ' || coalesce(x.pn, 0) || '組'
           || case when coalesce(x.pn, 0) > 0 or coalesce(x.wn, 0) > 0
                   then '→獲得 ' || coalesce(x.wn, 0) || '組' || case when x.q > x.wn then '（' || x.q || '件）' else '' end
                        || case when x.pn > 0 then '　' || round(100.0 * x.wn / x.pn, 1) || '%' else '' end
                   else '' end, E'\n' order by p.sort),
         coalesce(sum(x.pn), 0), coalesce(sum(x.wn), 0), coalesce(sum(x.q), 0)
    into prods, pp, pw, pq
    from public.m_products p left join x on x.k = p.key where p.active;
  select '見積書お渡し ' || count(*) filter (where sa.action_key = 'estimate') || '・名刺お渡し ' || count(*) filter (where sa.action_key = 'card')
         || '・見込み登録 ' || count(*) filter (where sa.action_key = 'prospect') into act
    from public.visits v join public.visit_segments g on g.visit_id = v.id join public.segment_actions sa on sa.segment_id = g.id
   where v.shop_id = a.shop_id and (v.started_at at time zone 'Asia/Tokyo')::date = a.work_date and sa.undone_at is null
     and ((a.staff_id is not null and g.staff_id = a.staff_id) or (a.helper_id is not null and g.helper_id = a.helper_id));
  t := '【退勤' || case when p_redo then '・入れ直し' else '' end || '】' || shop || '　' || nm || 'さん　'
       || to_char(a.work_date, 'FMMM/FMDD') || '（' || (array['日','月','火','水','木','金','土'])[extract(dow from a.work_date)::integer + 1] || '）' || E'\n'
       || '■接客' || E'\n'
       || '接客 ' || n || '組／成約 ' || w || '組' || case when n > 0 then '（成約率 ' || round(100.0 * w / n, 1) || '%）' else '' end || '／受付 ' || r || '組' || E'\n'
       || '■来店区分ごと（接客した組→成約）' || E'\n' || coalesce(types, '接客なし') || E'\n'
       || '■商材ごと（提案→獲得）' || E'\n' || coalesce(prods, 'なし') || E'\n'
       || '合計：提案 のべ' || pp || '組→獲得 のべ' || pw || '組（' || pq || '件）' || E'\n'
       || '■卓での記録' || E'\n' || act || E'\n'
       || '■手続き（担当した分）' || E'\n' || (
            select '顧客登録 ' || count(*) filter (where vp.kind = 'setup') || '件'
                   || coalesce('（平均 ' || round(avg(extract(epoch from (vp.ended_at - vp.started_at))/60) filter (where vp.kind = 'setup')) || '分）', '')
                   || '／データ移行 ' || count(*) filter (where vp.kind = 'move') || '件'
                   || coalesce('（平均 ' || round(avg(extract(epoch from (vp.ended_at - vp.started_at))/60) filter (where vp.kind = 'move')) || '分）', '')
              from public.visits v join public.visit_procedures vp on vp.visit_id = v.id
             where v.shop_id = a.shop_id and (v.started_at at time zone 'Asia/Tokyo')::date = a.work_date
               and vp.started_at is not null and vp.ended_at is not null
               and ((a.staff_id is not null and vp.staff_id = a.staff_id) or (a.helper_id is not null and vp.helper_id = a.helper_id)));
  if a.goals_at is not null then
    t := t || E'\n' || '■目標と実績' || E'\n' || (
      select 'アウト着座：目標 ' || a.goal_out || '件／実績 ' || (pg->>'outSeat') || '件'
             || case when a.goal_out > 0 then '／達成率 ' || round(100.0 * (pg->>'outSeat')::numeric / a.goal_out) || '%' else '' end || E'\n'
             || 'モバイル契約：目標 ' || a.goal_mobile || '件／実績 ' || (pg->>'mobile') || '件'
             || case when a.goal_mobile > 0 then '／達成率 ' || round(100.0 * (pg->>'mobile')::numeric / a.goal_mobile) || '%' else '' end
        from (select public.app__day_progress(a.id) pg) q);
  end if;
  if a.counts_at is not null then
    t := t || E'\n' || '■声かけ（退勤時の入力）' || E'\n'
       || 'アウトバウンド：声かけ ' || a.out_call || '→立ち止まり ' || a.out_stop
       || case when a.out_call > 0 then '（' || round(100.0 * a.out_stop / a.out_call, 1) || '%）' else '' end || '→受付 ' || ro || '組→成約 ' || row_ || '組' || E'\n'
       || '什器付き：声かけ ' || a.fix_call || '→立ち話 ' || a.fix_talk
       || case when a.fix_call > 0 then '（' || round(100.0 * a.fix_talk / a.fix_call, 1) || '%）' else '' end || '→受付 ' || rf || '組→成約 ' || rfw || '組' || E'\n'
       || '名刺お渡し：' || a.cards || '枚';
  end if;
  return t;
end $function$
;
CREATE OR REPLACE FUNCTION public.app__ops_eval(m jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 IMMUTABLE
 SET search_path TO ''
AS $function$
declare s jsonb; shops jsonb := '[]'; ing jsonb := '[]'; iwn jsonb := '[]'; chk jsonb; st text; nm text; rs text;
  att int; goals int; counts int; visits int; opn int; closed int; shortn int; base int; pnone int; proc int; over30 int; fixes int;
  svt int; sva int; idt int; ids int; dev int; okn int; apn int; n int := 0; used int := 0;
  t_att int := 0; t_counts int := 0; t_visits int := 0; t_won int := 0; t_mobile int := 0; t_goal_mobile int := 0;
  ngn int; wnn int; head1 text; head2 text; tone text; iss jsonb;
  hx boolean; shift int; sales int; units int; won int; mobile int; psales int; pwon int; nopen int := 0; offd boolean;
begin
  for s in select * from jsonb_array_elements(m->'shops') loop
    n := n + 1; nm := s->>'name'; rs := case when coalesce(s->>'resp', '') = '' then '店舗責任者' else (s->>'resp') || 'さん' end;
    att := (s->>'att')::int; goals := (s->>'goals')::int; counts := (s->>'counts')::int; visits := (s->>'visits')::int;
    opn := (s->>'opn')::int; closed := (s->>'closed')::int; shortn := (s->>'shortn')::int; base := (s->>'base')::int; pnone := (s->>'prop_none')::int;
    proc := (s->>'proc')::int; over30 := (s->>'over30')::int; fixes := (s->>'fixes')::int; svt := (s->>'sv_total')::int; sva := (s->>'sv_ans')::int;
    idt := (s->>'id_total')::int; ids := (s->>'id_set')::int; dev := (s->>'dev')::int;
    hx := s ? 'shift'; shift := coalesce((s->>'shift')::int, 0); sales := coalesce((s->>'sales')::int, 0); units := coalesce((s->>'units')::int, 0);
    won := (s->>'won')::int; mobile := (s->>'mobile')::int;
    offd := hx and shift = 0 and att = 0 and visits = 0;
    if not offd then nopen := nopen + 1; end if;
    t_att := t_att + att; t_counts := t_counts + counts; t_visits := t_visits + visits; t_won := t_won + (s->>'won')::int;
    t_mobile := t_mobile + (s->>'mobile')::int; t_goal_mobile := t_goal_mobile + (s->>'goal_mobile')::int;
    if att > 0 and visits > 0 then used := used + 1; end if;
    chk := '[]';

    -- 1) システムを使った
    st := case when offd then 'na' when att = 0 then 'ng' when visits = 0 then 'warn' else 'ok' end;
    chk := chk || jsonb_build_object('label', 'システムを使った（出勤・来店）', 'st', st, 'tx', case when offd then '休み' else att || '人・' || visits || '組' end);
    if st = 'ng' then ing := ing || jsonb_build_object('shop', nm, 'lv', 'ng',
        'tx', '出勤の記録が0人です。この日はシステムが使われていません。' || case when dev = 0 then 'ログイン済みの端末も0台です。' else '' end,
        'act', rs || '：翌営業日の開店時に、' || case when dev = 0 then '店舗のiPadでログインし、' else '' end || '出勤する全員が「出勤」を押す。');
    elsif st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '出勤' || att || '人に対して、来店の記録が0組です。', 'act', rs || '：翌営業日は、最初の来店から卓のiPadで受付を押す。');
    end if;

    -- 2) 出勤時の目標入力
    st := case when att = 0 then 'na' when goals = att then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '出勤時の目標入力', 'st', st, 'tx', case when att = 0 then '' else goals || '/' || att || '人' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '出勤時の目標が未入力の人が' || (att - goals) || '人います（出勤' || att || '人）。', 'act', '本人：出勤のカードの「目標を入力」から入れる。');
    end if;

    -- 3) 退勤と本日の数字
    st := case when att = 0 then 'na' when counts = att then 'ok' when counts * 2 >= att then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '退勤と本日の数字の入力', 'st', st, 'tx', case when att = 0 then '' else counts || '/' || att || '人' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', '退勤時の「本日の数字」が未入力の人が' || (att - counts) || '人います（出勤' || att || '人）。',
        'act', rs || '：翌営業日の朝、カードの「数字を入力」から本人に入れてもらう。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 4) 接客の終了
    st := case when visits = 0 then 'na' when opn = 0 then 'ok' else 'ng' end;
    chk := chk || jsonb_build_object('label', '接客の終了（押し忘れなし）', 'st', st, 'tx', case when visits = 0 then '' else '未終了' || opn || '件' end);
    if st = 'ng' then ing := ing || jsonb_build_object('shop', nm, 'lv', 'ng',
        'tx', '終了していない接客が' || opn || '件あります（来店' || visits || '組のうち）。', 'act', rs || '：閉店前に、卓の一覧で使用中の卓が0になっているか確認する。');
    end if;

    -- 5) 接客中に記録
    st := case when closed = 0 then 'na' when shortn = 0 then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '接客中に記録（2分未満の記録）', 'st', st, 'tx', case when closed = 0 then '' else shortn || '件' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '受付から2分未満で終わった記録が' || shortn || '件あります（まとめ入力・押し間違いの目安）。', 'act', rs || '：接客が始まった時点で卓を押す。あとからまとめて入れない。');
    end if;

    -- 6) 提案の記録
    st := case when base = 0 then 'na' when pnone = 0 then 'ok' when pnone * 5 <= base then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '提案の記録（記録なしの組）', 'st', st, 'tx', case when base = 0 then '' else 'なし' || pnone || '/' || base || '組' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', '提案の記録がない接客が' || pnone || '組あります（操作説明を除く、終了した' || base || '組のうち）。',
        'act', '担当者：提案した商材は、接客の画面でその場でチェックを入れる。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 7) 手続きの完了
    st := case when proc = 0 then 'na' when over30 = 0 and fixes = 0 then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '手続きの完了（30分超・修正）', 'st', st, 'tx', case when proc = 0 then '' else '超過' || over30 || '・修正' || fixes end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '手続き' || proc || '件のうち、30分を超えたものが' || over30 || '件、完了時刻の修正が' || fixes || '件あります。',
        'act', '担当者：顧客登録・データ移行が終わったら、すぐ「完了」を押す。');
    end if;

    -- 8) お客様アンケート
    st := case when svt = 0 then 'na' when sva * 2 >= svt then 'ok' when sva * 4 >= svt then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', 'お客様アンケートの回答', 'st', st, 'tx', case when svt = 0 then '' else sva || '/' || svt || '件' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st, 'tx', 'お客様アンケートの回答が' || sva || '/' || svt || '件です。',
        'act', '担当者：手続きが終わったら、iPadをお客様に渡して回答をお願いする。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 9) 個人IDのパスワード
    st := case when idt = 0 then 'na' when ids = idt then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '個人IDのパスワード設定', 'st', st, 'tx', case when idt = 0 then '' else ids || '/' || idt || '件' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '個人IDのパスワード設定が' || ids || '/' || idt || '件です（累計）。', 'act', rs || '：未設定の人に、最初のログインでパスワードを決めてもらう。');
    end if;

    -- 10) 出勤の押下（シフトの人数との差）
    st := case when not hx or shift = 0 then 'na' when att >= shift then 'ok' when att * 2 >= shift then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '出勤の押下（シフトの人数との差）', 'st', st, 'tx', case when not hx then '未取得' when shift = 0 then '' else att || '/' || shift || '人' end);
    if st in ('ng', 'warn') and att > 0 then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', 'シフトでは' || shift || '人の勤務ですが、「出勤」を押したのは' || att || '人です。',
        'act', rs || '：翌営業日の開店時に、出勤した全員が「出勤」を押したか確認する。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 11) 記録もれ（販売登録との差・当日）
    st := case when not hx or sales = 0 then 'na' when won >= sales then 'ok' when won * 2 >= sales then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '記録もれ（販売登録との差・当日）', 'st', st, 'tx', case when not hx then '未取得' when sales = 0 then '' else won || '/' || sales || '件' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', 'ALL Mobileの販売登録' || sales || '件（回線' || units || '台）に対して、成約の記録は' || won || '組（モバイル' || mobile || '件）です。',
        'act', rs || '：成約した接客は、卓のiPadで「成約へ」まで進めてから卓を空ける。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 前日の確定値（販売登録は翌日に増えることがあるため）
    if s ? 'p_sales' then
      psales := (s->>'p_sales')::int; pwon := (s->>'p_won')::int;
      if psales > pwon then
        iss := jsonb_build_object('shop', nm, 'lv', case when pwon * 2 >= psales then 'warn' else 'ng' end,
          'tx', '前日（' || coalesce(m->>'plabel', '') || '）の確定値：販売登録' || psales || '件に対して、成約の記録は' || pwon || '組でした。',
          'act', rs || '：前日に記録していない成約がないか、担当者に確認する。');
        if pwon * 2 >= psales then iwn := iwn || iss; else ing := ing || iss; end if;
      end if;
    end if;

    select count(*) filter (where e->>'st' = 'ok'), count(*) filter (where e->>'st' <> 'na') into okn, apn from jsonb_array_elements(chk) e;
    shops := shops || (s || jsonb_build_object('checks', chk, 'ok', okn, 'ap', apn));
  end loop;

  ngn := jsonb_array_length(ing); wnn := jsonb_array_length(iwn); iss := ing || iwn;
  tone := case when ngn > 0 then 'ng' when wnn > 0 then 'warn' else 'ok' end;
  head1 := case when ngn = 0 and wnn = 0 then n || '店とも、確認した項目はすべて実践できています。'
                else case when nopen < n then '営業' else '' end || nopen || '店中' || used || '店で、出勤と来店の記録がありました。要対応' || ngn || '件・注意' || wnn || '件。'
                     || case when nopen < n then '（休み' || (n - nopen) || '店）' else '' end end;
  head2 := case when jsonb_array_length(iss) = 0 then '課題はありません。'
                else '最優先：' || (iss->0->>'shop') || '｜' || (iss->0->>'tx') end;
  return m || jsonb_build_object('shops', shops, 'issues', iss, 'tone', tone, 'head1', head1, 'head2', head2,
    'total', jsonb_build_object('att', t_att, 'counts', t_counts, 'visits', t_visits, 'won', t_won, 'mobile', t_mobile, 'goal_mobile', t_goal_mobile, 'ng', ngn, 'warn', wnn),
    'subject', '【店舗管理システム】運営レポート ' || (m->>'label') || '｜来店' || t_visits || '組・成約' || t_won || '組｜要対応' || ngn || '件・注意' || wnn || '件');
end $function$
;
drop function if exists public.app__check_report(integer[],date,date);
drop function if exists public.app__clean_checks(jsonb,jsonb);
drop function if exists public.app__clean_handover(jsonb,jsonb);
drop function if exists public.app__clean_items(text,jsonb);
