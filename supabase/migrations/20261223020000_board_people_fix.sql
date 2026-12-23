-- 34. 33本目の不具合修正：応援スタッフ（helpers）が記録に入っている店舗で、名前の表を作るときに失敗していた
--     （スタッフの番号と応援の番号を同じ式で数字に直そうとしていた）。名前の引き方だけを直す。
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;
select pg_temp.patch('public.app_board(uuid,text,date,date,integer)',
  $a$      left join public.staff st on k.k like 's%' and st.staff_id = substr(k.k, 2)::integer
      left join public.helpers he on k.k like 'h%' and he.id::text = substr(k.k, 2)$a$,
  $b$      left join public.staff st on st.staff_id::text = case when k.k like 's%' then substr(k.k, 2) end
      left join public.helpers he on he.id::text = case when k.k like 'h%' then substr(k.k, 2) end$b$);
