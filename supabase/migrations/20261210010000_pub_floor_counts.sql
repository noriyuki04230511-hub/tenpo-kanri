-- 30本目：会員アプリ（ALLMobile）向けの「いまの接客状況」の読み取り口
-- 2026-12-10 代表の指示：会員アプリの店舗混雑状況に、店舗管理システムの実際の接客状況を出す
--   （スタッフが何人出勤で、何人が対応中か、の人数だけ）。
--
-- ・返すのは、店舗ごとの「出勤中の人数」と「対応中の人数」と時刻だけ。名前・接客の内容・お客様の情報は返さない。
-- ・読み取りだけ。この関数は何も書き換えない（卓の画面の app_floor と違い、日付またぎの自動の区切りもしない）。
-- ・対象は、見本店を除く営業中の店舗のうち、直近7日に出勤の記録がある店舗（＝このシステムを使っている店舗）。
--   使い始めていない店舗を「出勤0人」と見せないため。使い始めた店舗は自動で対象に入る。
-- ・出勤中：今日（日本時間）出勤を押していて、まだ退勤を押していない人（応援スタッフを含む）。
--   出勤を押し忘れたまま接客している人も、現に店にいるので数える。
-- ・対応中：今日始まって終わっていない接客で、いま担当している人（接客の担当、顧客登録・データ移行の担当）。
-- ・会員アプリの画面から直接呼ぶため、公開用の鍵（anon）で呼べる入口にする。表を直接読む権利は付けない。

create or replace function public.pub_floor_counts()
returns json
language sql
stable
security definer
set search_path to ''
as $function$
  with d as (select (now() at time zone 'Asia/Tokyo')::date as day),
  sh as (
    select s.shop_id, s.code, s.name
      from public.shops s
     where s.active and not s.is_demo and s.code is not null
       and exists (select 1 from public.attendance a, d
                    where a.shop_id = s.shop_id and a.work_date > d.day - 7)
  ),
  duty as (
    select a.shop_id, coalesce('s'||a.staff_id, 'h'||a.helper_id) as person
      from public.attendance a, d
     where a.work_date = d.day and a.clocked_in_at is not null and a.clocked_out_at is null
  ),
  ov as (
    select v.id, v.shop_id
      from public.visits v, d
     where v.ended_at is null and v.started_at >= (d.day::timestamp at time zone 'Asia/Tokyo')
  ),
  busy as (
    select ov.shop_id, coalesce('s'||g.staff_id, 'h'||g.helper_id) as person
      from ov join public.visit_segments g on g.visit_id = ov.id
     where g.ended_at is null
    union
    select ov.shop_id, coalesce('s'||p.staff_id, 'h'||p.helper_id)
      from ov join public.visit_procedures p on p.visit_id = ov.id
     where p.started_at is not null and p.ended_at is null and not coalesce(p.skipped, false)
  )
  select json_build_object(
    'asOf', to_char(now() at time zone 'Asia/Tokyo', 'YYYY-MM-DD"T"HH24:MI:SS"+09:00"'),
    'shops', coalesce((
      select json_agg(json_build_object(
               'code', sh.code,
               'name', sh.name,
               'onDuty', (select count(distinct x.person)
                            from (select du.person from duty du where du.shop_id = sh.shop_id
                                  union
                                  select b.person from busy b where b.shop_id = sh.shop_id) x
                           where x.person is not null),
               'serving', (select count(distinct b.person) from busy b
                            where b.shop_id = sh.shop_id and b.person is not null)
             ) order by sh.shop_id)
        from sh), '[]'::json));
$function$;

revoke all on function public.pub_floor_counts() from public;
revoke all on function public.pub_floor_counts() from anon, authenticated;
grant execute on function public.pub_floor_counts() to anon, authenticated;

comment on function public.pub_floor_counts() is
  '会員アプリ向け：店舗ごとの出勤中・対応中の人数だけを返す読み取り口（名前・接客内容・お客様情報は返さない）。2026-12-10';
