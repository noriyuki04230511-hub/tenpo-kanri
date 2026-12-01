-- 18. 個人ごとのIDの「持ち主」を画面で使う（2026-12-01 代表の指示「システムにも実装して」）
--  1) ログインの記録に、誰のIDかを残す
--  2) 卓の画面に、この端末のIDの持ち主を返す（その店の名簿にいるときだけ）
--  3) 管理画面に、個人ごとのIDの状況（パスワードが決まっているか・最後のログイン）を返す
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 50); end if;
  execute replace(d, a, b);
end $$;

-- 1) ログイン
select pg_temp.patch('public.app_login(text,text,text)',
  E'insert into public.events(shop_id,device_id,action,target_table,target_id) values (a.shop_id, did, ''login.ok'', ''accounts'', a.login_id);',
  E'insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id) values (a.shop_id, did, a.staff_id, ''login.ok'', ''accounts'', a.login_id);');

-- 2) フロア
select pg_temp.patch('public.app__floor_full(uuid,text)',
  E'    ''now'', public.app__ms(now()),',
  E'    ''now'', public.app__ms(now()),
    ''me'', (select ''s''||a.staff_id from public.devices dv join public.accounts a on a.login_id = dv.login_id
              join public.staff st on st.staff_id = a.staff_id
             where dv.id = p_device and st.active
               and exists (select 1 from public.staff_shops ss where ss.staff_id = st.staff_id and ss.shop_id = s)),');

-- 3) 管理画面
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'    ''act'', public.app__act_report(ids, p_from, p_to),',
  E'    ''ids'', case when dv.role in (''manager'',''hq'') then coalesce((
        select json_agg(json_build_object(''shop'', sh.name, ''name'', st.display_name, ''id'', a.login_id, ''kind'', a.kind,
                 ''set'', a.pass_hash is not null,
                 ''last'', (select public.app__ms(max(d2.registered_at)) from public.devices d2 where d2.login_id = a.login_id))
               order by a.shop_id, st.sort, st.staff_id)
          from public.accounts a join public.staff st on st.staff_id = a.staff_id join public.shops sh on sh.shop_id = a.shop_id
         where a.active and a.shop_id = any(ids)), ''[]''::json) else ''[]''::json end,
    ''act'', public.app__act_report(ids, p_from, p_to),');
