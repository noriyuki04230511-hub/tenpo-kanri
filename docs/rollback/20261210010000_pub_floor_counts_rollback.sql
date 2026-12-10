-- 30本目（会員アプリ向けの読み取り口）の取り消し。関数を消すだけで、表やデータには影響しない。
drop function if exists public.pub_floor_counts();
