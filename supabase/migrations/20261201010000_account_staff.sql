-- 17. 個人ごとのログインID（2026-12-01 代表の指示）
-- ログインIDが「誰のものか」を持てるようにする。店舗共通のID（従来の3種）は staff_id が空のまま。
-- 入口の関数は変えない（app_login は kind と shop_id だけを見る）。
alter table public.accounts add column if not exists staff_id integer references public.staff(staff_id);
comment on column public.accounts.staff_id is '個人ごとのIDの持ち主。店舗共通のIDは空';
create index if not exists accounts_staff_id_idx on public.accounts(staff_id) where staff_id is not null;
