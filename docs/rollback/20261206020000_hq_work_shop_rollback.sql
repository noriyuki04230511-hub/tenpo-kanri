-- 20261206020000_hq_work_shop.sql を元に戻す手順
-- 順番：先に画面（index.html / kanri.html）を前の版に戻してから、このSQLを実行する。
-- 全店用のIDの端末に残った「稼働する店舗」を外してから、関数を消す（外さないと、前の版の画面で卓の画面が開いてしまうことはないが、端末の数の集計に残る）。
update public.devices set shop_id = null where role = 'hq' and shop_id is not null;
drop function public.app_work_shop(uuid,text,integer);
