-- 25. ヒアリングの必須項目を来店区分で分ける ＋ ヒアリングの内容を管理画面で集計する（2026-12-06 佐藤代表の指示）
-- ① アウトバウンド・什器付き・イベントは「今お使いの携帯会社」だけ必須。年代・ご用件・ご家族の台数・自宅のネットは、未選択でも次へ進める。
--    それ以外の来店区分（インバウンド各種・見込再来店）は、これまでどおり5問とも必須。
-- ② 管理画面（app_report）に、ヒアリングの回答ごとの組数を足す：携帯会社別・ご家族の台数別・自宅のネット別（全体と店舗別。未選択は「未記入」）。
-- 表の列は足さない。年代（age_band）の「空は不可」を外すだけ。権限・入口の関数の数は変えない。
-- 適用順：このSQL → 画面（index.html / kanri.html）。SQLだけ先に当てても、いまの画面はそのまま動く（5問とも送ってくるため）。
-- 元に戻す手順：docs/rollback/20261206010000_hearing_min_types_hearing_report_rollback.sql（先に画面を戻す）
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

-- 年代が未選択のヒアリングも保存できるようにする
alter table public.visit_hearings alter column age_band drop not null;

-- 保存：携帯会社はどの区分でも必須。アウトバウンド・什器付き・イベントは、それ以外は任意
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$  if h is not null and jsonb_typeof(h) = 'object' and h->>'age' is not null then$a$,
  $b$  if h is not null and jsonb_typeof(h) = 'object' and (h->>'age' is not null or h->>'purpose' is not null or h->>'carrier' is not null or h->>'lines' is not null or h->>'net' is not null) then$b$);
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  $a$    if h->>'purpose' is null or h->>'carrier' is null or h->>'lines' is null or h->>'net' is null then$a$,
  $b$    if h->>'carrier' is null or (coalesce(ex.visit_type, p_visit->>'type', '') not in ('out','fix','event')
        and (h->>'age' is null or h->>'purpose' is null or h->>'lines' is null or h->>'net' is null)) then$b$);

-- ヒアリングのお知らせ：年代が未選択でも文が消えないようにする
select pg_temp.patch('public.app__floor_full(uuid,text)',
  $a$t.name||'　'||h.age_band||'　ご用件：'$a$,
  $b$t.name||'　'||coalesce(h.age_band,'年代未記入')||'　ご用件：'$b$);

-- 管理画面：年代別に「未記入」を出す
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$select h.age_band age, count(*) n,$a$,
  $b$select coalesce(h.age_band, '未記入') age, count(*) n,$b$);

-- 管理画面：ヒアリングの回答（1組 × 質問）
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$  -- 1組 × 担当した人 × 商材$a$,
  $b$  -- ヒアリングの回答（1組 × 質問）。未選択は「未記入」として数える
  hq as (
    select v.id as visit_id, v.shop_id, v.result, q.k, coalesce(q.a, '未記入') as a
      from v join public.visit_hearings h on h.visit_id = v.id
      cross join lateral (values ('carrier', h.carrier), ('lines', h.family_lines), ('net', h.home_net)) q(k, a)),
  -- 1組 × 担当した人 × 商材$b$);
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  $a$    'byStaff', coalesce($a$,
  $b$    'hear', json_build_object(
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
    'byStaff', coalesce($b$);
