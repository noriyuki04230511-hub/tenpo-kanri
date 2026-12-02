-- 21. 運営レポート（毎日・3店）：実践できているかの確認と、課題の自動抽出（2026-12-02 代表の指示）
--  ・画面からは呼べない内部用の関数だけを足す（表・入口の関数は変えない）
--  ・app__ops_metrics … その日の数字を店舗ごとに集める
--  ・app__ops_eval    … 9つの確認項目に ○△×— を付け、課題と次の一手を文にする
--  ・app__ops_report_html … メールで読める形（HTML）にする
--  ・app__ops_report_mail … 件名・本文（HTML）・本文（文字だけ）を返す。毎日の定期タスクはこれを1回呼ぶ

create or replace function public.app__h(t text) returns text language sql immutable set search_path to '' as $fn$
  select replace(replace(replace(coalesce(t, ''), '&', '&amp;'), '<', '&lt;'), '>', '&gt;')
$fn$;

create or replace function public.app__ops_metrics(p_day date default null, p_shops integer[] default array[4,6,9])
returns jsonb language plpgsql stable security definer set search_path to '' as $fn$
declare d date := coalesce(p_day, (now() at time zone 'Asia/Tokyo')::date);
  t0 timestamptz := (d::timestamp at time zone 'Asia/Tokyo'); t1 timestamptz := ((d + 1)::timestamp at time zone 'Asia/Tokyo');
  sh jsonb; tr jsonb;
begin
  select coalesce(jsonb_agg(to_jsonb(x) - 'ord' order by x.ord), '[]'::jsonb) into sh from (
    select o.ord, s.shop_id as id, s.name,
      coalesce((select st.display_name from public.notify_routes nr join public.staff st on st.staff_id = nr.responsible_staff_id where nr.shop_id = s.shop_id), '') as resp,
      a.att, a.goals, a.outs, a.counts, a.goal_out, a.goal_mobile, a.out_call, a.out_stop, a.fix_call, a.fix_talk, a.cards,
      v.visits, v.won, v.opn, v.closed, v.shortn, v.act_out, v.act_fix, v.base, v.prop_none,
      sp.mobile, sp.props, sp.wins, pc.proc, pc.over30, pc.fixes, sv.sv_total, sv.sv_ans, rv.rv_total, rv.rv_noshow, ac.id_total, ac.id_set,
      (select count(*) from public.devices dv where dv.shop_id = s.shop_id and dv.revoked_at is null) as dev
    from unnest(p_shops) with ordinality o(shop_id, ord) join public.shops s on s.shop_id = o.shop_id
    cross join lateral (select count(*) as att, count(a.goals_at) as goals, count(a.clocked_out_at) as outs, count(a.counts_at) as counts,
        coalesce(sum(a.goal_out), 0) as goal_out, coalesce(sum(a.goal_mobile), 0) as goal_mobile,
        coalesce(sum(a.out_call), 0) as out_call, coalesce(sum(a.out_stop), 0) as out_stop,
        coalesce(sum(a.fix_call), 0) as fix_call, coalesce(sum(a.fix_talk), 0) as fix_talk, coalesce(sum(a.cards), 0) as cards
      from public.attendance a where a.shop_id = s.shop_id and a.work_date = d) a
    cross join lateral (select count(*) as visits, count(*) filter (where v.result = 'won') as won,
        count(*) filter (where v.ended_at is null) as opn, count(*) filter (where v.ended_at is not null) as closed,
        count(*) filter (where v.ended_at is not null and not v.auto_closed and v.ended_at - v.started_at < interval '2 minutes') as shortn,
        count(*) filter (where v.visit_type = 'out') as act_out, count(*) filter (where v.visit_type = 'fix') as act_fix,
        count(*) filter (where v.ended_at is not null and v.visit_type <> 'in_guide') as base,
        count(*) filter (where v.ended_at is not null and v.visit_type <> 'in_guide' and not exists (
            select 1 from public.visit_segments g join public.segment_products q on q.segment_id = g.id
             where g.visit_id = v.id and (q.proposed_at is not null or q.won_at is not null))) as prop_none
      from public.visits v where v.shop_id = s.shop_id and v.started_at >= t0 and v.started_at < t1) v
    cross join lateral (select coalesce(sum(q.qty) filter (where q.product_key = 'carrier' and q.won_at is not null), 0) as mobile,
        count(distinct (g.visit_id, q.product_key)) filter (where q.proposed_at is not null or q.won_at is not null) as props,
        count(distinct (g.visit_id, q.product_key)) filter (where q.won_at is not null) as wins
      from public.visits v join public.visit_segments g on g.visit_id = v.id join public.segment_products q on q.segment_id = g.id
     where v.shop_id = s.shop_id and v.started_at >= t0 and v.started_at < t1) sp
    cross join lateral (select count(*) filter (where p.started_at is not null) as proc,
        count(*) filter (where p.started_at is not null and coalesce(p.ended_at, now()) - p.started_at > interval '30 minutes') as over30,
        count(*) filter (where p.fixed_at is not null) as fixes
      from public.visits v join public.visit_procedures p on p.visit_id = v.id
     where v.shop_id = s.shop_id and v.started_at >= t0 and v.started_at < t1) pc
    cross join lateral (select count(*) as sv_total, count(*) filter (where u.answered) as sv_ans
      from public.visits v join public.surveys u on u.visit_id = v.id
     where v.shop_id = s.shop_id and v.started_at >= t0 and v.started_at < t1) sv
    cross join lateral (select count(*) filter (where r.status <> 'cancel') as rv_total, count(*) filter (where r.status = 'noshow') as rv_noshow
      from public.reservations r where r.shop_id = s.shop_id and r.reserved_at >= t0 and r.reserved_at < t1) rv
    cross join lateral (select count(*) as id_total, count(ac.pass_hash) as id_set
      from public.accounts ac where ac.shop_id = s.shop_id and ac.staff_id is not null and ac.active) ac
  ) x;

  select jsonb_build_object(
    'days', (select jsonb_agg(to_char(g.dd, 'FMMM/FMDD') order by g.dd) from generate_series(d - 6, d, interval '1 day') g(dd)),
    'rows', (select jsonb_agg((select jsonb_agg((select count(*) from public.visits v where v.shop_id = o.shop_id
                  and v.started_at >= (g.dd::date::timestamp at time zone 'Asia/Tokyo')
                  and v.started_at < ((g.dd::date + 1)::timestamp at time zone 'Asia/Tokyo')) order by g.dd)
                from generate_series(d - 6, d, interval '1 day') g(dd)) order by o.ord)
             from unnest(p_shops) with ordinality o(shop_id, ord))) into tr;

  return jsonb_build_object('day', d,
    'label', to_char(d, 'FMMM/FMDD') || '（' || (array['日','月','火','水','木','金','土'])[extract(dow from d)::int + 1] || '）',
    'gen', to_char(now() at time zone 'Asia/Tokyo', 'FMMM/FMDD HH24:MI'), 'shops', sh, 'trend', tr);
end $fn$;

create or replace function public.app__ops_eval(m jsonb) returns jsonb language plpgsql immutable set search_path to '' as $fn$
declare s jsonb; shops jsonb := '[]'; ing jsonb := '[]'; iwn jsonb := '[]'; chk jsonb; st text; nm text; rs text;
  att int; goals int; counts int; visits int; opn int; closed int; shortn int; base int; pnone int; proc int; over30 int; fixes int;
  svt int; sva int; idt int; ids int; dev int; okn int; apn int; n int := 0; used int := 0;
  t_att int := 0; t_counts int := 0; t_visits int := 0; t_won int := 0; t_mobile int := 0; t_goal_mobile int := 0;
  ngn int; wnn int; head1 text; head2 text; tone text; iss jsonb;
begin
  for s in select * from jsonb_array_elements(m->'shops') loop
    n := n + 1; nm := s->>'name'; rs := case when coalesce(s->>'resp', '') = '' then '店舗責任者' else (s->>'resp') || 'さん' end;
    att := (s->>'att')::int; goals := (s->>'goals')::int; counts := (s->>'counts')::int; visits := (s->>'visits')::int;
    opn := (s->>'opn')::int; closed := (s->>'closed')::int; shortn := (s->>'shortn')::int; base := (s->>'base')::int; pnone := (s->>'prop_none')::int;
    proc := (s->>'proc')::int; over30 := (s->>'over30')::int; fixes := (s->>'fixes')::int; svt := (s->>'sv_total')::int; sva := (s->>'sv_ans')::int;
    idt := (s->>'id_total')::int; ids := (s->>'id_set')::int; dev := (s->>'dev')::int;
    t_att := t_att + att; t_counts := t_counts + counts; t_visits := t_visits + visits; t_won := t_won + (s->>'won')::int;
    t_mobile := t_mobile + (s->>'mobile')::int; t_goal_mobile := t_goal_mobile + (s->>'goal_mobile')::int;
    if att > 0 and visits > 0 then used := used + 1; end if;
    chk := '[]';

    -- 1) システムを使った
    st := case when att = 0 then 'ng' when visits = 0 then 'warn' else 'ok' end;
    chk := chk || jsonb_build_object('label', 'システムを使った（出勤・来店）', 'st', st, 'tx', att || '人・' || visits || '組');
    if st = 'ng' then ing := ing || jsonb_build_object('shop', nm, 'lv', 'ng',
        'tx', '出勤の記録が0人です。この日はシステムが使われていません。' || case when dev = 0 then 'ログイン済みの端末も0台です。' else '' end,
        'act', rs || '：翌営業日の開店時に、' || case when dev = 0 then '店舗のiPadでログインし、' else '' end || '出勤する全員が「出勤」を押す。');
    elsif st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '出勤' || att || '人に対して、来店の記録が0組です。', 'act', rs || '：翌営業日は、最初の来店から卓のiPadで受付を押す。');
    end if;

    -- 2) 出勤時の目標入力
    st := case when att = 0 then 'na' when goals = att then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '出勤時の目標入力', 'st', st, 'tx', case when att = 0 then '' else goals || '/' || att || '人' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '出勤時の目標が未入力の人が' || (att - goals) || '人います（出勤' || att || '人）。', 'act', '本人：出勤のカードの「目標を入力」から入れる。');
    end if;

    -- 3) 退勤と本日の数字
    st := case when att = 0 then 'na' when counts = att then 'ok' when counts * 2 >= att then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '退勤と本日の数字の入力', 'st', st, 'tx', case when att = 0 then '' else counts || '/' || att || '人' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', '退勤時の「本日の数字」が未入力の人が' || (att - counts) || '人います（出勤' || att || '人）。',
        'act', rs || '：翌営業日の朝、カードの「数字を入力」から本人に入れてもらう。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 4) 接客の終了
    st := case when visits = 0 then 'na' when opn = 0 then 'ok' else 'ng' end;
    chk := chk || jsonb_build_object('label', '接客の終了（押し忘れなし）', 'st', st, 'tx', case when visits = 0 then '' else '未終了' || opn || '件' end);
    if st = 'ng' then ing := ing || jsonb_build_object('shop', nm, 'lv', 'ng',
        'tx', '終了していない接客が' || opn || '件あります（来店' || visits || '組のうち）。', 'act', rs || '：閉店前に、卓の一覧で使用中の卓が0になっているか確認する。');
    end if;

    -- 5) 接客中に記録
    st := case when closed = 0 then 'na' when shortn = 0 then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '接客中に記録（2分未満の記録）', 'st', st, 'tx', case when closed = 0 then '' else shortn || '件' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '受付から2分未満で終わった記録が' || shortn || '件あります（まとめ入力・押し間違いの目安）。', 'act', rs || '：接客が始まった時点で卓を押す。あとからまとめて入れない。');
    end if;

    -- 6) 提案の記録
    st := case when base = 0 then 'na' when pnone = 0 then 'ok' when pnone * 5 <= base then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', '提案の記録（記録なしの組）', 'st', st, 'tx', case when base = 0 then '' else 'なし' || pnone || '/' || base || '組' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st,
        'tx', '提案の記録がない接客が' || pnone || '組あります（操作説明を除く、終了した' || base || '組のうち）。',
        'act', '担当者：提案した商材は、接客の画面でその場でチェックを入れる。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 7) 手続きの完了
    st := case when proc = 0 then 'na' when over30 = 0 and fixes = 0 then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '手続きの完了（30分超・修正）', 'st', st, 'tx', case when proc = 0 then '' else '超過' || over30 || '・修正' || fixes end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '手続き' || proc || '件のうち、30分を超えたものが' || over30 || '件、完了時刻の修正が' || fixes || '件あります。',
        'act', '担当者：顧客登録・データ移行が終わったら、すぐ「完了」を押す。');
    end if;

    -- 8) お客様アンケート
    st := case when svt = 0 then 'na' when sva * 2 >= svt then 'ok' when sva * 4 >= svt then 'warn' else 'ng' end;
    chk := chk || jsonb_build_object('label', 'お客様アンケートの回答', 'st', st, 'tx', case when svt = 0 then '' else sva || '/' || svt || '件' end);
    if st in ('ng', 'warn') then
      iss := jsonb_build_object('shop', nm, 'lv', st, 'tx', 'お客様アンケートの回答が' || sva || '/' || svt || '件です。',
        'act', '担当者：手続きが終わったら、iPadをお客様に渡して回答をお願いする。');
      if st = 'ng' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 9) 個人IDのパスワード
    st := case when idt = 0 then 'na' when ids = idt then 'ok' else 'warn' end;
    chk := chk || jsonb_build_object('label', '個人IDのパスワード設定', 'st', st, 'tx', case when idt = 0 then '' else ids || '/' || idt || '件' end);
    if st = 'warn' then iwn := iwn || jsonb_build_object('shop', nm, 'lv', 'warn',
        'tx', '個人IDのパスワード設定が' || ids || '/' || idt || '件です（累計）。', 'act', rs || '：未設定の人に、最初のログインでパスワードを決めてもらう。');
    end if;

    select count(*) filter (where e->>'st' = 'ok'), count(*) filter (where e->>'st' <> 'na') into okn, apn from jsonb_array_elements(chk) e;
    shops := shops || (s || jsonb_build_object('checks', chk, 'ok', okn, 'ap', apn));
  end loop;

  ngn := jsonb_array_length(ing); wnn := jsonb_array_length(iwn); iss := ing || iwn;
  tone := case when ngn > 0 then 'ng' when wnn > 0 then 'warn' else 'ok' end;
  head1 := case when ngn = 0 and wnn = 0 then n || '店とも、確認した項目はすべて実践できています。'
                else n || '店中' || used || '店で、出勤と来店の記録がありました。要対応' || ngn || '件・注意' || wnn || '件。' end;
  head2 := case when jsonb_array_length(iss) = 0 then '課題はありません。'
                else '最優先：' || (iss->0->>'shop') || '｜' || (iss->0->>'tx') end;
  return m || jsonb_build_object('shops', shops, 'issues', iss, 'tone', tone, 'head1', head1, 'head2', head2,
    'total', jsonb_build_object('att', t_att, 'counts', t_counts, 'visits', t_visits, 'won', t_won, 'mobile', t_mobile, 'goal_mobile', t_goal_mobile, 'ng', ngn, 'warn', wnn),
    'subject', '【店舗管理システム】運営レポート ' || (m->>'label') || '｜来店' || t_visits || '組・成約' || t_won || '組｜要対応' || ngn || '件・注意' || wnn || '件');
end $fn$;

create or replace function public.app__ops_report_html(j jsonb) returns text language plpgsql immutable set search_path to '' as $fn$
declare h text; s jsonb; c jsonb; e jsonb; t jsonb := j->'total'; n int := jsonb_array_length(j->'shops'); i int; k int; v int; w int;
  tone text := j->>'tone'; bg text; bd text; fg text; mk text; val text;
  ff constant text := 'font-family:-apple-system,BlinkMacSystemFont,''Hiragino Sans'',''Noto Sans JP'',''Segoe UI'',sans-serif;';
  th constant text := 'padding:8px 4px;font-size:12px;font-weight:700;color:#52514e;background:#f4f4f1;border-bottom:1px solid #e1e0d9;';
  td constant text := 'padding:9px 4px;font-size:13px;border-bottom:1px solid #eeede8;';
  h2 constant text := 'margin:0 0 10px;font-size:15px;font-weight:800;color:#0b0b0b;';
  tag constant text := 'display:inline-block;font-size:10px;font-weight:800;letter-spacing:.08em;color:#ffffff;border-radius:4px;padding:2px 6px;margin-right:8px;vertical-align:2px;';
  rate text;
begin
  bg := case tone when 'ng' then '#fdf0ee' when 'warn' then '#fff7e3' else '#eaf6ea' end;
  bd := case tone when 'ng' then '#d03b3b' when 'warn' then '#eda100' else '#0ca30c' end;
  rate := case when (t->>'visits')::int > 0 then round(100.0 * (t->>'won')::int / (t->>'visits')::int)::text || '%' else '—' end;

  h := '<div style="margin:0;padding:0;background:#f4f4f1;' || ff || '">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="background:#f4f4f1"><tr><td align="center" style="padding:14px 8px">'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="max-width:640px;background:#ffffff;border:1px solid #e1e0d9;border-radius:12px;color:#0b0b0b;' || ff || '">';

  -- 見出し
  h := h || '<tr><td style="padding:18px 16px 6px"><div style="font-size:11px;letter-spacing:.14em;color:#898781;font-weight:700">3k 店舗管理システム</div>'
    || '<div style="font-size:21px;font-weight:800;line-height:1.35">運営レポート ' || public.app__h(j->>'label') || '</div>'
    || '<div style="font-size:12px;color:#52514e">' || (select string_agg(public.app__h(x->>'name'), '・') from jsonb_array_elements(j->'shops') x)
    || '｜' || public.app__h(j->>'gen') || ' 時点' || case when j ? 'sample' then '｜<b style="color:#d03b3b">見本の数字です</b>' else '' end || '</div></td></tr>';

  -- 結論
  h := h || '<tr><td style="padding:10px 16px"><div style="background:' || bg || ';border-left:5px solid ' || bd || ';border-radius:8px;padding:12px 12px">'
    || '<div style="font-size:15px;font-weight:800;line-height:1.5">' || public.app__h(j->>'head1') || '</div>'
    || '<div style="font-size:13px;color:#52514e;line-height:1.6;margin-top:4px">' || public.app__h(j->>'head2') || '</div></div></td></tr>';

  -- 数字4つ
  h := h || '<tr><td style="padding:4px 12px"><table role="presentation" width="100%" cellpadding="0" cellspacing="0"><tr>';
  for i in 1..4 loop
    val := case i when 1 then t->>'visits' when 2 then t->>'mobile' when 3 then t->>'att' else ((t->>'ng')::int + (t->>'warn')::int)::text end;
    h := h || '<td width="25%" valign="top" style="padding:4px"><div style="border:1px solid #e1e0d9;border-radius:10px;padding:10px 6px;text-align:center">'
      || '<div style="font-size:11px;color:#52514e;font-weight:700">' || (array['来店','モバイル獲得','出勤','課題'])[i] || '</div>'
      || '<div style="font-size:26px;font-weight:800;line-height:1.2;color:' || case when i = 4 and (t->>'ng')::int > 0 then '#d03b3b' else '#0b0b0b' end || '">' || val
      || '<span style="font-size:12px;font-weight:700"> ' || (array['組','件','人','件'])[i] || '</span></div>'
      || '<div style="font-size:11px;color:#52514e;line-height:1.4">' || case i
           when 1 then '成約 ' || (t->>'won') || '組（' || rate || '）'
           when 2 then '目標 ' || (t->>'goal_mobile') || '件'
           when 3 then '数字の入力 ' || (t->>'counts') || '人'
           else '要対応' || (t->>'ng') || '・注意' || (t->>'warn') end || '</div></div></td>';
  end loop;
  h := h || '</tr></table></td></tr>';

  -- 実践チェック
  h := h || '<tr><td style="padding:16px 16px 4px"><div style="' || h2 || '"><span style="' || tag || 'background:#2a78d6">CHECK</span>実践できているか（9項目）</div>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse"><tr><td style="' || th || 'text-align:left" width="34%">項目</td>';
  for i in 0..n - 1 loop h := h || '<td style="' || th || 'text-align:center">' || public.app__h(j->'shops'->i->>'name') || '</td>'; end loop;
  h := h || '</tr><tr><td style="' || td || 'font-weight:700">実践できた項目</td>';
  for i in 0..n - 1 loop
    s := j->'shops'->i; v := (s->>'ok')::int; w := case when (s->>'ap')::int > 0 then round(100.0 * v / (s->>'ap')::int)::int else 0 end;
    h := h || '<td style="' || td || 'text-align:center"><div style="font-size:16px;font-weight:800">' || v || '<span style="font-size:11px;font-weight:700">/' || (s->>'ap') || '</span></div>'
      || '<div style="background:#e1e0d9;border-radius:4px;height:6px;margin:3px 6px 0"><div style="width:' || w || '%;height:6px;border-radius:4px;background:'
      || case when w >= 80 then '#0ca30c' when w >= 50 then '#eda100' else '#d03b3b' end || '"></div></div></td>';
  end loop;
  h := h || '</tr>';
  for k in 0..jsonb_array_length(j->'shops'->0->'checks') - 1 loop
    h := h || '<tr><td style="' || td || 'line-height:1.4">' || public.app__h(j->'shops'->0->'checks'->k->>'label') || '</td>';
    for i in 0..n - 1 loop
      c := j->'shops'->i->'checks'->k;
      bg := case c->>'st' when 'ok' then '#e5f4e4' when 'warn' then '#fdf1d6' when 'ng' then '#fbe6e6' else '#f4f4f1' end;
      fg := case c->>'st' when 'ok' then '#006300' when 'warn' then '#8a5a00' when 'ng' then '#b42323' else '#898781' end;
      mk := case c->>'st' when 'ok' then '○' when 'warn' then '△' when 'ng' then '×' else '—' end;
      h := h || '<td align="center" style="padding:5px 3px;border-bottom:1px solid #eeede8"><div style="background:' || bg || ';color:' || fg || ';border-radius:8px;padding:5px 2px">'
        || '<div style="font-size:17px;font-weight:800;line-height:1.15">' || mk || '</div><div style="font-size:11px;line-height:1.3">' || public.app__h(c->>'tx') || '</div></div></td>';
    end loop;
    h := h || '</tr>';
  end loop;
  h := h || '</table><div style="font-size:11px;color:#898781;line-height:1.6;margin-top:6px">○ できている　△ 一部できていない　× できていない　— 対象の記録なし</div></td></tr>';

  -- 課題と次の一手
  h := h || '<tr><td style="padding:16px 16px 4px"><div style="' || h2 || '"><span style="' || tag || 'background:#d03b3b">ISSUE</span>課題と次の一手</div>';
  if jsonb_array_length(j->'issues') = 0 then
    h := h || '<div style="font-size:13px;color:#52514e">課題はありません。</div>';
  else
    for e in select * from jsonb_array_elements(j->'issues') loop
      h := h || '<div style="border:1px solid #e1e0d9;border-left:4px solid ' || case e->>'lv' when 'ng' then '#d03b3b' else '#eda100' end
        || ';border-radius:8px;padding:9px 10px;margin-bottom:8px"><div style="font-size:13px;font-weight:800;line-height:1.5"><span style="display:inline-block;font-size:11px;color:#ffffff;background:'
        || case e->>'lv' when 'ng' then '#d03b3b' else '#b77900' end || ';border-radius:4px;padding:1px 6px;margin-right:6px">' || case e->>'lv' when 'ng' then '要対応' else '注意' end
        || '</span>' || public.app__h(e->>'shop') || '</div><div style="font-size:13px;line-height:1.6;margin-top:2px">' || public.app__h(e->>'tx')
        || '</div><div style="font-size:12px;color:#52514e;line-height:1.6;margin-top:2px">→ ' || public.app__h(e->>'act') || '</div></div>';
    end loop;
  end if;
  h := h || '</td></tr>';

  -- 数字（3店）
  h := h || '<tr><td style="padding:12px 16px 4px"><div style="' || h2 || '"><span style="' || tag || 'background:#1baf7a">DATA</span>その日の数字</div>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse"><tr><td style="' || th || 'text-align:left" width="40%">項目</td>';
  for i in 0..n - 1 loop h := h || '<td style="' || th || 'text-align:right">' || public.app__h(j->'shops'->i->>'name') || '</td>'; end loop;
  h := h || '</tr>';
  for k in 1..11 loop
    h := h || '<tr><td style="' || td || 'line-height:1.4">' || (array['出勤（人）','来店（組）','成約（組・成約率）','モバイル獲得（件）','提案→獲得（商材の数）',
      'アウト着座 目標→実績','モバイル契約 目標→実績','アウトバウンド 声かけ→立ち止まり','什器付き 声かけ→立ち話','名刺（枚）','アンケート 回答/表示'])[k] || '</td>';
    for i in 0..n - 1 loop
      s := j->'shops'->i;
      val := case k
        when 1 then s->>'att' when 2 then s->>'visits'
        when 3 then (s->>'won') || '（' || case when (s->>'visits')::int > 0 then round(100.0 * (s->>'won')::int / (s->>'visits')::int)::text || '%' else '—' end || '）'
        when 4 then s->>'mobile' when 5 then (s->>'props') || '→' || (s->>'wins')
        when 6 then (s->>'goal_out') || '→' || (s->>'act_out') when 7 then (s->>'goal_mobile') || '→' || (s->>'mobile')
        when 8 then (s->>'out_call') || '→' || (s->>'out_stop') when 9 then (s->>'fix_call') || '→' || (s->>'fix_talk')
        when 10 then s->>'cards' else (s->>'sv_ans') || '/' || (s->>'sv_total') end;
      h := h || '<td style="' || td || 'text-align:right;white-space:nowrap">' || val || '</td>';
    end loop;
    h := h || '</tr>';
  end loop;
  h := h || '</table></td></tr>';

  -- 直近7日の来店
  h := h || '<tr><td style="padding:16px 16px 4px"><div style="' || h2 || '"><span style="' || tag || 'background:#eb6834">TREND</span>直近7日の来店（組）</div>'
    || '<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse"><tr><td style="' || th || 'text-align:left">店舗</td>';
  for i in 0..jsonb_array_length(j->'trend'->'days') - 1 loop h := h || '<td style="' || th || 'text-align:right;font-size:11px">' || public.app__h(j->'trend'->'days'->>i) || '</td>'; end loop;
  h := h || '</tr>';
  for i in 0..n - 1 loop
    h := h || '<tr><td style="' || td || '">' || public.app__h(j->'shops'->i->>'name') || '</td>';
    for k in 0..jsonb_array_length(j->'trend'->'days') - 1 loop
      val := j->'trend'->'rows'->i->>k;
      h := h || '<td style="' || td || 'text-align:right;' || case when val = '0' then 'color:#d03b3b;font-weight:700' else '' end || '">' || val || '</td>';
    end loop;
    h := h || '</tr>';
  end loop;
  h := h || '</table></td></tr>';

  -- 集計の条件
  h := h || '<tr><td style="padding:14px 16px 18px"><div style="font-size:11px;color:#898781;line-height:1.7;border-top:1px solid #e1e0d9;padding-top:10px">'
    || '対象：' || public.app__h(j->>'label') || 'の開店から' || public.app__h(j->>'gen') || 'までに、卓のiPadで記録された内容。お客様の個人情報は含みません。<br>'
    || '来店・成約は「組」、モバイル獲得は「件」（1組2件口は2件）。成約率＝成約した組÷来店した組。<br>'
    || '「接客中に記録」は、受付から2分未満で終わった記録の件数で見ています（目安）。「提案の記録」は、操作説明（サポート会員）を除く終了した接客が対象です。<br>'
    || '判定の基準（退勤の入力・アンケート50%など）は仮の値です。運用を見て見直します。</div></td></tr>';

  return h || '</table></td></tr></table></div>';
end $fn$;

create or replace function public.app__ops_report_mail(p_day date default null, p_shops integer[] default array[4,6,9])
returns json language plpgsql stable security definer set search_path to '' as $fn$
declare j jsonb := public.app__ops_eval(public.app__ops_metrics(p_day, p_shops)); tx text; e jsonb; s jsonb;
begin
  tx := '店舗管理システム 運営レポート ' || (j->>'label') || '（' || (j->>'gen') || ' 時点）' || E'\n\n' || (j->>'head1') || E'\n' || (j->>'head2') || E'\n';
  for s in select * from jsonb_array_elements(j->'shops') loop
    tx := tx || E'\n■ ' || (s->>'name') || '：実践 ' || (s->>'ok') || '/' || (s->>'ap') || '項目｜出勤' || (s->>'att') || '人・来店' || (s->>'visits') || '組・成約' || (s->>'won') || '組・モバイル' || (s->>'mobile') || '件';
  end loop;
  tx := tx || E'\n\n【課題と次の一手】';
  if jsonb_array_length(j->'issues') = 0 then tx := tx || E'\nありません。'; end if;
  for e in select * from jsonb_array_elements(j->'issues') loop
    tx := tx || E'\n・' || case e->>'lv' when 'ng' then '［要対応］' else '［注意］' end || (e->>'shop') || '：' || (e->>'tx') || E'\n　→ ' || (e->>'act');
  end loop;
  return json_build_object('day', j->>'day', 'subject', j->>'subject', 'html', public.app__ops_report_html(j), 'text', tx,
    'total', j->'total', 'head1', j->>'head1', 'head2', j->>'head2');
end $fn$;

revoke execute on function public.app__h(text) from public, anon, authenticated;
revoke execute on function public.app__ops_metrics(date, integer[]) from public, anon, authenticated;
revoke execute on function public.app__ops_eval(jsonb) from public, anon, authenticated;
revoke execute on function public.app__ops_report_html(jsonb) from public, anon, authenticated;
revoke execute on function public.app__ops_report_mail(date, integer[]) from public, anon, authenticated;
