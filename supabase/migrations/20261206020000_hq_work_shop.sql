-- 26. 全店用の個人ごとのIDで卓の画面を使う：稼働する店舗を選ぶ（2026-12-06 佐藤代表の指示）
-- 症状：全店用のID（店舗が決まっていない）で管理画面の「卓の画面へ」を押すと、卓の画面が開けず管理画面に戻される（行き来が止まって見える）。
-- 決まり：全店用の個人ごとのIDは、その人の「働く店舗」（staff_shops）に登録された店舗の中から、稼働する店舗を選んで卓の画面を使える。
--   ・選んだ店舗は端末ごとに覚える（devices.shop_id）。選び直すと、その端末の卓の画面は新しい店舗に切り替わる
--   ・役割は「全店用」のまま。管理画面で見られる範囲（全店）は変わらない
--   ・登録のない店舗は選べない。全店用以外のID（店舗のID・責任者のID）では使えない
-- 表・列は足さない。入口の関数を1本足す（app_work_shop）。
-- 元に戻す手順：docs/rollback/20261206020000_hq_work_shop_rollback.sql（先に画面を戻す）
create function public.app_work_shop(p_device uuid, p_secret text, p_shop integer) returns json
language plpgsql security definer set search_path = '' as $$
declare dv public.devices; sid integer; ok integer[];
begin
  select * into dv from public.devices d where d.id = p_device and d.revoked_at is null
     and d.secret_hash = encode(sha256(convert_to(p_secret,'UTF8')),'hex');
  if dv.id is null then raise exception 'device_not_registered' using errcode = '28000'; end if;
  if dv.role <> 'hq' then raise exception 'forbidden' using errcode = '42501'; end if;
  select a.staff_id into sid from public.accounts a where a.login_id = dv.login_id and a.active;
  select coalesce(array_agg(ss.shop_id), '{}') into ok
    from public.staff_shops ss join public.shops s on s.shop_id = ss.shop_id
    join public.staff st on st.staff_id = ss.staff_id and st.active
   where ss.staff_id = sid and s.active and not s.is_demo;
  if p_shop is not null then
    if not (p_shop = any(ok)) then raise exception 'forbidden' using errcode = '42501'; end if;
    if dv.shop_id is distinct from p_shop then
      update public.devices set shop_id = p_shop where id = dv.id;
      insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,after,reason)
        values (p_shop, dv.id, sid, 'device.work_shop', 'devices', dv.id::text,
                jsonb_build_object('shop_id', dv.shop_id), jsonb_build_object('shop_id', p_shop), '稼働する店舗の選択');
      dv.shop_id := p_shop;
    end if;
  elsif dv.shop_id is not null and not (dv.shop_id = any(ok)) then
    -- 働く店舗の登録から外れた店舗は、選んだままにしない
    update public.devices set shop_id = null where id = dv.id;
    dv.shop_id := null;
  end if;
  return json_build_object('current', dv.shop_id,
    'name', (select st.display_name from public.staff st where st.staff_id = sid),
    'shops', coalesce((select json_agg(json_build_object('id', s.shop_id, 'name', s.name) order by s.shop_id)
                         from public.shops s where s.shop_id = any(ok)), '[]'::json));
end $$;
revoke execute on function public.app_work_shop(uuid,text,integer) from public, authenticated;
grant execute on function public.app_work_shop(uuid,text,integer) to anon;
