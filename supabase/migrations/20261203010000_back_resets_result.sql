-- 24. 「1つ前に戻る」で成約の前まで戻したとき、データベース側の「成約」と手続きの記録も戻す（2026-12-03 和歌山店の不具合）
-- 症状：成約→顧客登録の完了のあと「1つ前に戻る」で接客の前まで戻すと、データベースには「成約」と顧客登録の完了が残ったままになる。
--       画面を読み直すと「成約」が復活し、「成約なしで終了」を押しても won_needs_product で断られ、卓に戻ってくる。
-- 決まり：送られてきた段階が 受付（hearing／ready／serving＝成約の前）なら、
--   ・結果は「未定」（終了の送信なら「成約なし」）にし、成約の時刻を消す
--   ・顧客登録・データ移行の記録は消す（成約の前には存在しないため）
--   段階が「成約後（after）」で、顧客登録・データ移行が空で送られてきたら、その手続きの記録を消す（「1つ前に戻る」で開始を取り消したとき）
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  closed boolean := coalesce((p_visit->>''closed'')::boolean, false);\n',
  E'  closed boolean := coalesce((p_visit->>''closed'')::boolean, false);\n  pw boolean := coalesce(p_visit->>''phase'', '''') in (''hearing'',''ready'',''serving'');\n');

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'      result = coalesce(p_visit->>''result'', result),\n      won_at = case when p_visit->>''result'' = ''won'' then coalesce(won_at, now()) else won_at end,',
  E'      result = case when pw then (case when closed then ''lost'' end) else coalesce(p_visit->>''result'', result) end,\n      won_at = case when pw then null when p_visit->>''result'' = ''won'' then coalesce(won_at, now()) else won_at end,');

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  foreach k in array array[''setup'',''move''] loop\n    if jsonb_typeof(p_visit->k) = ''object'' and p_visit->k <> ''{}''::jsonb then',
  E'  if pw then delete from public.visit_procedures where visit_id = vid; end if;\n  foreach k in array array[''setup'',''move''] loop\n    if not pw and jsonb_typeof(p_visit->k) = ''object'' and p_visit->k = ''{}''::jsonb then\n      delete from public.visit_procedures where visit_id = vid and kind = k;\n    end if;\n    if not pw and jsonb_typeof(p_visit->k) = ''object'' and p_visit->k <> ''{}''::jsonb then');

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  if (p_visit->>''result'') = ''won'' and not exists',
  E'  if not pw and (p_visit->>''result'') = ''won'' and not exists');

-- 読み出し側も、成約の前の段階では結果を返さない（古い記録が残っていても画面に「成約」を出さない）
select pg_temp.patch('public.app__visit(public.visits)',
  E'''result'', v.result,',
  E'''result'', case when v.phase in (''hearing'',''ready'',''serving'') then null else v.result end,');
