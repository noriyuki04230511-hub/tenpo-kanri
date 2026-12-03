-- 25. 端末をまたぐ引き継ぎ（2026-12-03 代表の指示）
-- ヒアリング・顧客登録・データ移行などで担当が変わるとき、操作する端末も変わることがある。
-- ・接客の記録に「版」（rev）と、最後に保存した端末・時刻を持つ
-- ・古い版を元にした別の端末からの保存（上書き）は断り、最新の状態を返す（conflict）。同じ端末からの続けての保存は通す
-- ・顧客登録・データ移行の担当の交代を、操作の記録（procedure.handover）に残す
alter table public.visits
  add column if not exists rev integer not null default 0,
  add column if not exists rev_device uuid,
  add column if not exists rev_at timestamptz;
comment on column public.visits.rev is '保存のたびに1増える版。古い版を元にした別の端末からの上書きを断るために使う';
comment on column public.visits.rev_device is '最後に保存した端末';

create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

-- 変数
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  pw boolean := ',
  E'  ost integer; ohid uuid; ofound boolean;\n  pw boolean := ');

-- 古い版を元にした、別の端末からの保存は断る（受付の取り消しも含む）
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  if ex.id is not null and ex.shop_id <> s then raise exception ''forbidden'' using errcode = ''42501''; end if;\n',
  E'  if ex.id is not null and ex.shop_id <> s then raise exception ''forbidden'' using errcode = ''42501''; end if;\n'
  || E'  if ex.id is not null and ex.rev_device is distinct from p_device and (ex.ended_at is not null\n'
  || E'     or (jsonb_typeof(p_visit->''rev'') = ''number'' and (p_visit->>''rev'')::integer < ex.rev)) then\n'
  || E'    insert into public.events(shop_id,device_id,action,target_table,target_id,before,after,reason)\n'
  || E'      values (s, p_device, ''visit.conflict'', ''visits'', vid::text, jsonb_build_object(''rev'', ex.rev, ''phase'', ex.phase, ''ended'', ex.ended_at is not null),\n'
  || E'              jsonb_build_object(''rev'', p_visit->''rev'', ''phase'', p_visit->''phase'', ''void'', p_visit->''void'', ''closed'', p_visit->''closed''), ''別の端末で先に保存されていたため、この保存は反映していません'');\n'
  || E'    return (public.app_floor(p_device, p_secret)::jsonb || jsonb_build_object(''conflict'', vid))::json;\n'
  || E'  end if;\n');

-- 保存のたびに版を進める
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'      ended_at = case when closed then now() end\n   where id = vid;',
  E'      ended_at = case when closed then now() end,\n      rev = rev + 1, rev_device = p_device, rev_at = now()\n   where id = vid;');

-- 手続きの担当の交代を記録する
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'    if not pw and jsonb_typeof(p_visit->k) = ''object'' and p_visit->k <> ''{}''::jsonb then\n      insert into public.visit_procedures',
  E'    if not pw and jsonb_typeof(p_visit->k) = ''object'' and p_visit->k <> ''{}''::jsonb then\n'
  || E'      select p.staff_id, p.helper_id, true into ost, ohid, ofound from public.visit_procedures p where p.visit_id = vid and p.kind = k;\n'
  || E'      insert into public.visit_procedures');
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'      fx := p_visit->k->''fx'';',
  E'      if coalesce(ofound, false) and (ost is not null or ohid is not null)\n'
  || E'         and exists (select 1 from public.visit_procedures p where p.visit_id = vid and p.kind = k and p.ended_at is null\n'
  || E'                      and (p.staff_id is distinct from ost or p.helper_id is distinct from ohid)) then\n'
  || E'        insert into public.events(shop_id,device_id,action,target_table,target_id,before,after,reason)\n'
  || E'          select s, p_device, ''procedure.handover'', ''visit_procedures'', vid::text||'':''||k,\n'
  || E'                 jsonb_build_object(''by'', coalesce(''s''||ost, ''h''||ohid)), jsonb_build_object(''by'', coalesce(''s''||p.staff_id, ''h''||p.helper_id)), ''手続きの担当の交代''\n'
  || E'            from public.visit_procedures p where p.visit_id = vid and p.kind = k;\n'
  || E'      end if;\n'
  || E'      ofound := false; ost := null; ohid := null;\n'
  || E'      fx := p_visit->k->''fx'';');

-- 読み出しに版・最後に保存した端末・時刻を足す
select pg_temp.patch('public.app__visit(public.visits)',
  E'''result'', case when',
  E'''rev'', v.rev, ''rd'', v.rev_device, ''ru'', public.app__ms(v.rev_at),\n    ''result'', case when');
