-- 20261206010000_hearing_min_types_hearing_report.sql を元に戻す手順
-- 順番：先に画面（index.html / kanri.html）を前の版に戻してから、このSQLを実行する。
-- 年代（age_band）の「空は不可」は戻さない（年代が未選択のヒアリングがすでに保存されていると戻せないため。空のままでも害はない）。
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$  if h is not null and jsonb_typeof(h) = 'object' and (h->>'age' is not null or h->>'purpose' is not null or h->>'carrier' is not null or h->>'lines' is not null or h->>'net' is not null) then$a$,
  $b$  if h is not null and jsonb_typeof(h) = 'object' and h->>'age' is not null then$b$);
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$    if h->>'carrier' is null or (coalesce(ex.visit_type, p_visit->>'type', '') not in ('out','fix','event')
        and (h->>'age' is null or h->>'purpose' is null or h->>'lines' is null or h->>'net' is null)) then$a$,
  $b$    if h->>'purpose' is null or h->>'carrier' is null or h->>'lines' is null or h->>'net' is null then$b$);

-- app__floor_full の「年代未記入」と app_report の年代別「未記入」は、年代が空の記録が残るため戻さない（戻すとお知らせの文が消える）。

-- 管理画面のヒアリングの集計を外す
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$  -- ヒアリングの回答（1組 × 質問）。未選択は「未記入」として数える
  hq as (
    select v.id as visit_id, v.shop_id, v.result, q.k, coalesce(q.a, '未記入') as a
      from v join public.visit_hearings h on h.visit_id = v.id
      cross join lateral (values ('carrier', h.carrier), ('lines', h.family_lines), ('net', h.home_net)) q(k, a)),
$a$, '');
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$    'hear', json_build_object(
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
$a$, '');
