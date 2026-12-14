-- 32本目（20261214020000_fix_only_leaders.sql）を元に戻す。先に画面（public/index.html）を前の版に戻してから実行する。
-- can_fix の列と fix_approvals の表は残す（記録は消さない）。修正の制限だけを外す。
begin;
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
  return (f || jsonb_build_object('role', r))::json;
end $function$

;
CREATE OR REPLACE FUNCTION public.app_undo(p_device uuid, p_secret text, p_kind text, p_id text)
 RETURNS json
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare s integer := public.app__wshop(p_device, p_secret); d date := (now() at time zone 'Asia/Tokyo')::date;
  sid integer; uid uuid; a public.attendance; h public.helpers; t public.tables; r public.reservations;
begin
  if p_kind = 'clock_in' and p_id ~ '^s[0-9]{1,9}$' then
    sid := substr(p_id, 2)::integer;
    select * into a from public.attendance where shop_id = s and work_date = d and staff_id = sid;
    if a.id is null then return json_build_object('error', 'not_found'); end if;
    if exists (select 1 from public.visits v where v.shop_id = s and (v.started_at at time zone 'Asia/Tokyo')::date = d
                and (v.reception_staff_id = sid or exists (select 1 from public.visit_segments g where g.visit_id = v.id and g.staff_id = sid)
                     or exists (select 1 from public.visit_procedures vp where vp.visit_id = v.id and vp.staff_id = sid))) then
      return json_build_object('error', 'in_use');
    end if;
    delete from public.attendance where id = a.id;
    insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,reason)
      values (s, p_device, sid, 'attendance.undo', 'attendance', p_id, to_jsonb(a), '押し間違いの取り消し');
  elsif p_kind = 'clock_out' and (p_id ~ '^s[0-9]{1,9}$' or p_id ~ '^h[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$') then
    if p_id like 's%' then
      select * into a from public.attendance where shop_id = s and work_date = d and staff_id = substr(p_id, 2)::integer;
    else
      select x.* into a from public.attendance x join public.helpers hh on hh.id = x.helper_id where x.helper_id = substr(p_id, 2)::uuid and hh.shop_id = s;
    end if;
    if a.id is null or a.clocked_out_at is null then return json_build_object('error', 'not_found'); end if;
    update public.attendance set clocked_out_at = null, out_call = null, out_stop = null, fix_call = null, fix_talk = null, cards = null, counts_at = null where id = a.id;
    if a.counts_at is not null then
      perform public.app__slack_queue(s, 'day_close_undo', a.work_date, p_id, (select
               '【退勤の取り消し】' || sh.name || '　' || coalesce((select st.display_name from public.staff st where st.staff_id = a.staff_id), (select hp.name from public.helpers hp where hp.id = a.helper_id))
               || 'さん　' || to_char(a.work_date, 'FMMM/FMDD') || E'\n先ほどの「本日の数字」は取り消されました。退勤のときに入れ直されます。'
          from public.shops sh where sh.shop_id = s));
    end if;
    insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,reason)
      values (s, p_device, a.staff_id, 'attendance.clock_out_undo', 'attendance', p_id, to_jsonb(a), '押し間違いの取り消し');
  elsif p_kind in ('helper','table','reservation') and p_id ~ '^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' then
    uid := p_id::uuid;
    if p_kind = 'helper' then
      select * into h from public.helpers where id = uid and shop_id = s;
      if h.id is null then return json_build_object('error', 'not_found'); end if;
      if exists (select 1 from public.visits v where v.reception_helper_id = uid)
         or exists (select 1 from public.visit_segments g where g.helper_id = uid)
         or exists (select 1 from public.visit_procedures vp where vp.helper_id = uid)
         or exists (select 1 from public.events e where e.actor_helper_id = uid) then
        return json_build_object('error', 'in_use');
      end if;
      delete from public.attendance where helper_id = uid;
      delete from public.helpers where id = uid;
      insert into public.events(shop_id,device_id,action,target_table,target_id,before,reason)
        values (s, p_device, 'helper.undo', 'helpers', p_id, to_jsonb(h), '押し間違いの取り消し');
    elsif p_kind = 'table' then
      select * into t from public.tables where id = uid and shop_id = s and removed_at is null;
      if t.id is null then return json_build_object('error', 'not_found'); end if;
      if t.is_auto then return json_build_object('error', 'auto_table'); end if;
      if exists (select 1 from public.visits v where v.table_id = uid and v.ended_at is null) then return json_build_object('error', 'in_use'); end if;
      if (select count(*) from public.tables x where x.shop_id = s and x.removed_at is null and not x.is_auto) <= 1 then
        return json_build_object('error', 'last_table');
      end if;
      if exists (select 1 from public.visits v where v.table_id = uid) then
        update public.tables set removed_at = now() where id = uid;   -- 過去の接客がある卓は、接客の記録を守るため行は残す
      else
        delete from public.tables where id = uid;
      end if;
      insert into public.events(shop_id,device_id,action,target_table,target_id,before,reason)
        values (s, p_device, 'table.undo', 'tables', p_id, to_jsonb(t), '押し間違いの取り消し');
    else
      select * into r from public.reservations where id = uid and shop_id = s;
      if r.id is null then return json_build_object('error', 'not_found'); end if;
      if r.status not in ('booked','seated') or exists (select 1 from public.visits v where v.reservation_id = uid)
         or exists (select 1 from public.tables x join public.visits v on v.table_id = x.id where x.reservation_id = uid) then
        return json_build_object('error', 'in_use');
      end if;
      delete from public.tables where reservation_id = uid;
      delete from public.reservations where id = uid;
      insert into public.events(shop_id,device_id,action,target_table,target_id,before,reason)
        values (s, p_device, 'reservation.undo', 'reservations', p_id, to_jsonb(r), '登録の間違いの取り消し');
    end if;
  else
    return json_build_object('error', 'bad_request');
  end if;
  return public.app_floor(p_device, p_secret);
end $function$

;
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
      checks = case when p_visit ? 'chk' then public.app__clean_checks(p_visit->'chk', checks) else checks end,
      handover = case when pw then null when p_visit ? 'ho' then public.app__clean_handover(p_visit->'ho', handover) else handover end,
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
      insert into public.visit_procedures(visit_id,kind,started_at,ended_at,skipped,staff_id,helper_id,items)
        values (vid, k, public.app__ts(p_visit->k->>'s'), public.app__ts(p_visit->k->>'e'), coalesce((p_visit->k->>'none')::boolean, false),
                (select ss.staff_id from public.staff_shops ss where ss.shop_id = s and (p_visit->k->>'by') ~ '^s[0-9]{1,9}$' and ss.staff_id::text = substr(p_visit->k->>'by', 2)),
                (select hp.id from public.helpers hp where hp.shop_id = s and (p_visit->k->>'by') ~ '^h[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' and hp.id::text = lower(substr(p_visit->k->>'by', 2))),
                public.app__clean_items(k, p_visit->k->'it'))
        on conflict (visit_id, kind) do update set
          items = case when (p_visit->k) ? 'it' then excluded.items else public.visit_procedures.items end,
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
drop function if exists public.app_fix_auth(uuid,text,text,text);
drop function if exists public.app__fix_ok(uuid,integer);
delete from public.fix_approvals;
commit;
