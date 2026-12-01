-- 19. 責任者のIDで複数の店舗の管理画面を見る／全店用の個人ごとのID（2026-12-01 代表の指示）
--  1) 責任者のIDを2つ以上の店舗で持つ人は、どのIDで入っても、その店舗すべての管理画面を見られる
--     （対象の店舗＝その人が「責任者用の個人ごとのID」を持っている店舗。店舗共通の責任者用IDはこれまでどおり1店）
--  2) 管理画面の「ログインIDの状況」に、全店用の個人ごとのIDも出す（経営層用・全店用のIDで見たときだけ）
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 50); end if;
  execute replace(d, a, b);
end $$;

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'declare dv public.devices; ids integer[]; out json;',
  E'declare dv public.devices; ids integer[]; ms integer[]; out json;');

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'  select array_agg(s.shop_id) into ids from public.shops s',
  E'  if dv.role = ''manager'' then
    select array_agg(distinct a2.shop_id) into ms from public.accounts a1
      join public.accounts a2 on a2.staff_id = a1.staff_id and a2.kind = ''manager'' and a2.active
     where a1.login_id = dv.login_id and a1.staff_id is not null and a1.kind = ''manager'';
    ms := coalesce(ms, ''{}'') || dv.shop_id;
  end if;
  select array_agg(s.shop_id) into ids from public.shops s');

-- 2か所（対象の店舗、店舗の選択肢）を同時に置き換える
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'case dv.role when ''manager'' then s.shop_id = dv.shop_id when ''hq'' then not s.is_demo else s.is_demo end',
  E'case dv.role when ''manager'' then s.shop_id = any(ms) when ''hq'' then not s.is_demo else s.is_demo end');

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'and (p_shop is null or dv.role = ''manager'' or s.shop_id = p_shop);',
  E'and (p_shop is null or s.shop_id = p_shop or (dv.role = ''manager'' and not (p_shop = any(ms))));');

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'select json_agg(json_build_object(''shop'', sh.name, ''name'', st.display_name,',
  E'select json_agg(json_build_object(''shop'', coalesce(sh.name, ''全店''), ''name'', st.display_name,');
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'order by a.shop_id, st.sort, st.staff_id)
          from public.accounts a join public.staff st on st.staff_id = a.staff_id join public.shops sh on sh.shop_id = a.shop_id
         where a.active and a.shop_id = any(ids)), ''[]''::json)',
  E'order by a.shop_id nulls first, st.sort, st.staff_id)
          from public.accounts a join public.staff st on st.staff_id = a.staff_id left join public.shops sh on sh.shop_id = a.shop_id
         where a.active and (a.shop_id = any(ids) or (a.shop_id is null and dv.role = ''hq'' and p_shop is null))), ''[]''::json)');
