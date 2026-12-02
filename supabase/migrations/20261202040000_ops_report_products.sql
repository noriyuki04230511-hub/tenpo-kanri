-- 23. 運営レポートに「商材ごとの提案→獲得」を足す（2026-12-02 17:53 代表の指示）
--  ・店舗ごとに、扱っている商材すべての 提案した組・獲得した組・獲得した件数 を集める
--  ・レポートに「商材ごとの提案→獲得」の表（商材 × 3店 ＋ 計、最後に合計）を足す
--  ・これまでの「提案→獲得（商材の数）」の1行は、表と重なるため出さない
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 50); end if;
  execute replace(d, a, b);
end $$;

-- 1) 数字を集める
select pg_temp.patch('public.app__ops_metrics(date,integer[])',
  E'      (select count(*) from public.devices dv where dv.shop_id = s.shop_id and dv.revoked_at is null) as dev',
  E'      (select count(*) from public.devices dv where dv.shop_id = s.shop_id and dv.revoked_at is null) as dev,
      (select jsonb_agg(jsonb_build_object(''name'', coalesce(mp.short, mp.label),
          ''p'', (select count(distinct g.visit_id) from public.visits v2 join public.visit_segments g on g.visit_id = v2.id join public.segment_products q on q.segment_id = g.id
                  where v2.shop_id = s.shop_id and v2.started_at >= t0 and v2.started_at < t1 and q.product_key = mp.key and (q.proposed_at is not null or q.won_at is not null)),
          ''w'', (select count(distinct g.visit_id) from public.visits v2 join public.visit_segments g on g.visit_id = v2.id join public.segment_products q on q.segment_id = g.id
                  where v2.shop_id = s.shop_id and v2.started_at >= t0 and v2.started_at < t1 and q.product_key = mp.key and q.won_at is not null),
          ''q'', (select coalesce(sum(q.qty), 0) from public.visits v2 join public.visit_segments g on g.visit_id = v2.id join public.segment_products q on q.segment_id = g.id
                  where v2.shop_id = s.shop_id and v2.started_at >= t0 and v2.started_at < t1 and q.product_key = mp.key and q.won_at is not null)) order by mp.sort)
         from public.m_products mp where mp.active) as prod');

-- 2) 表示
select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'  rate text;',
  E'  rate text; pn int; tp int; tq int; gp int; gq int;');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'  -- 数字（3店）',
  E'  -- 商材ごとの提案→獲得
  if j->''shops''->0 ? ''prod'' then
    h := h || ''<tr><td style="padding:12px 16px 4px"><div style="'' || h2 || ''"><span style="'' || tag || ''background:#7b61c9">ITEM</span>商材ごとの提案→獲得</div>''
      || ''<table role="presentation" width="100%" cellpadding="0" cellspacing="0" style="border-collapse:collapse"><tr><td style="'' || th || ''text-align:left" width="30%">商材</td>'';
    for i in 0..n - 1 loop h := h || ''<td style="'' || th || ''text-align:right">'' || public.app__h(j->''shops''->i->>''name'') || ''</td>''; end loop;
    h := h || ''<td style="'' || th || ''text-align:right">計</td></tr>'';
    pn := jsonb_array_length(j->''shops''->0->''prod'');
    for k in 0..pn loop
      gp := 0; gq := 0;
      h := h || ''<tr><td style="'' || td || case when k = pn then ''font-weight:800;'' else '''' end || ''">''
        || case when k = pn then ''合計'' else public.app__h(j->''shops''->0->''prod''->k->>''name'') end || ''</td>'';
      for i in 0..n - 1 loop
        if k = pn then
          select coalesce(sum((x->>''p'')::int), 0), coalesce(sum((x->>''q'')::int), 0) into tp, tq from jsonb_array_elements(j->''shops''->i->''prod'') x;
        else
          tp := (j->''shops''->i->''prod''->k->>''p'')::int; tq := (j->''shops''->i->''prod''->k->>''q'')::int;
        end if;
        gp := gp + tp; gq := gq + tq;
        h := h || ''<td style="'' || td || ''text-align:right;white-space:nowrap;'' || case when tp = 0 and tq = 0 then ''color:#b5b3ac;'' when k = pn then ''font-weight:800;'' else '''' end || ''">'' || tp || ''→'' || tq || ''</td>'';
      end loop;
      h := h || ''<td style="'' || td || ''text-align:right;white-space:nowrap;font-weight:800;background:#faf9f6;'' || case when gp = 0 and gq = 0 then ''color:#b5b3ac;'' else '''' end || ''">'' || gp || ''→'' || gq || ''</td></tr>'';
    end loop;
    h := h || ''</table><div style="font-size:11px;color:#898781;line-height:1.6;margin-top:6px">左＝提案した組の数、右＝獲得した件数（1組2件口は2件）。灰色は、提案も獲得も記録がない商材です。</div></td></tr>'';
  end if;

  -- 数字（3店）');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'  for k in 1..case when j->''shops''->0 ? ''shift'' then 15 else 11 end loop',
  E'  for k in 1..case when j->''shops''->0 ? ''shift'' then 15 else 11 end loop
    continue when k = 5 and j->''shops''->0 ? ''prod'';');

-- 3) 文字だけの本文にも足す
select pg_temp.patch('public.app__ops_pack(jsonb)',
  E'      || case when s ? ''shift'' then ''｜シフト'' || (s->>''shift'') || ''人・販売登録'' || (s->>''sales'') || ''件'' else '''' end;',
  E'      || case when s ? ''shift'' then ''｜シフト'' || (s->>''shift'') || ''人・販売登録'' || (s->>''sales'') || ''件'' else '''' end
      || case when s ? ''prod'' then E''\\n　商材（提案した組→獲得した件数）：'' || coalesce((select string_agg((x->>''name'') || '' '' || (x->>''p'') || ''→'' || (x->>''q''), ''／'')
            from jsonb_array_elements(s->''prod'') x where (x->>''p'')::int > 0 or (x->>''q'')::int > 0), ''記録なし'') else '''' end;');
