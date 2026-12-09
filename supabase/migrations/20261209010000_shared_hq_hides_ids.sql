-- 28. 閲覧用の全店ID（2026-12-09 代表の指示「デモ全店舗の結果が見れるアカウント」）
-- 個人に紐づかない全店用のID（staff_id が無い hq）では、管理画面の「ログインIDの状況」を返さない。
-- 理由：パスワード未設定の個人IDは、IDを知った人が先にパスワードを決められるため、人に見せる閲覧用のIDに一覧を出さない。
-- 個人の全店用ID（松﨑さん等）と、店舗の責任者用IDの見え方は変えない。
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 60); end if;
  execute replace(d, a, b);
end $$;

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'''ids'', case when dv.role in (''manager'',''hq'') then',
  E'''ids'', case when dv.role = ''manager'' or (dv.role = ''hq'' and exists (select 1 from public.accounts ax where ax.login_id = dv.login_id and ax.staff_id is not null)) then');
