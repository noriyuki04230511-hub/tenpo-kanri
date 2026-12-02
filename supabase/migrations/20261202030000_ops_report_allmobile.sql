-- 22. 運営レポートに「記録もれ」を足す（2026-12-02 17:15 代表の指示「読んで下さい」）
--  ・ALL Mobile のシフトの人数・販売登録の件数・回線の台数（読み取りだけ。毎日の定期タスクが読んで、数字だけをこの関数に渡す）
--  ・確認項目を 9 → 11 に：⑩出勤の押下（シフトの人数との差）⑪記録もれ（販売登録との差・当日）
--  ・シフトが0人で記録も無い店は「休み」として扱い、課題に数えない
--  ・前日の確定値（販売登録→成約の記録）も並べ、差があれば課題に出す（運営開始の 12/3 以降の日だけ）
--  ・このデータベースから ALL Mobile へはつながない。表・入口の関数は変えない
create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 50); end if;
  execute replace(d, a, b);
end $$;

-- 1) 判定
select pg_temp.patch('public.app__ops_eval(jsonb)',
  E'  ngn int; wnn int; head1 text; head2 text; tone text; iss jsonb;',
  E'  ngn int; wnn int; head1 text; head2 text; tone text; iss jsonb;
  hx boolean; shift int; sales int; units int; won int; mobile int; psales int; pwon int; nopen int := 0; offd boolean;');

select pg_temp.patch('public.app__ops_eval(jsonb)',
  E'    idt := (s->>''id_total'')::int; ids := (s->>''id_set'')::int; dev := (s->>''dev'')::int;',
  E'    idt := (s->>''id_total'')::int; ids := (s->>''id_set'')::int; dev := (s->>''dev'')::int;
    hx := s ? ''shift''; shift := coalesce((s->>''shift'')::int, 0); sales := coalesce((s->>''sales'')::int, 0); units := coalesce((s->>''units'')::int, 0);
    won := (s->>''won'')::int; mobile := (s->>''mobile'')::int;
    offd := hx and shift = 0 and att = 0 and visits = 0;
    if not offd then nopen := nopen + 1; end if;');

select pg_temp.patch('public.app__ops_eval(jsonb)',
  E'    st := case when att = 0 then ''ng'' when visits = 0 then ''warn'' else ''ok'' end;
    chk := chk || jsonb_build_object(''label'', ''システムを使った（出勤・来店）'', ''st'', st, ''tx'', att || ''人・'' || visits || ''組'');',
  E'    st := case when offd then ''na'' when att = 0 then ''ng'' when visits = 0 then ''warn'' else ''ok'' end;
    chk := chk || jsonb_build_object(''label'', ''システムを使った（出勤・来店）'', ''st'', st, ''tx'', case when offd then ''休み'' else att || ''人・'' || visits || ''組'' end);');

select pg_temp.patch('public.app__ops_eval(jsonb)',
  E'    select count(*) filter (where e->>''st'' = ''ok''), count(*) filter (where e->>''st'' <> ''na'') into okn, apn from jsonb_array_elements(chk) e;',
  E'    -- 10) 出勤の押下（シフトの人数との差）
    st := case when not hx or shift = 0 then ''na'' when att >= shift then ''ok'' when att * 2 >= shift then ''warn'' else ''ng'' end;
    chk := chk || jsonb_build_object(''label'', ''出勤の押下（シフトの人数との差）'', ''st'', st, ''tx'', case when not hx then ''未取得'' when shift = 0 then '''' else att || ''/'' || shift || ''人'' end);
    if st in (''ng'', ''warn'') and att > 0 then
      iss := jsonb_build_object(''shop'', nm, ''lv'', st,
        ''tx'', ''シフトでは'' || shift || ''人の勤務ですが、「出勤」を押したのは'' || att || ''人です。'',
        ''act'', rs || ''：翌営業日の開店時に、出勤した全員が「出勤」を押したか確認する。'');
      if st = ''ng'' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 11) 記録もれ（販売登録との差・当日）
    st := case when not hx or sales = 0 then ''na'' when won >= sales then ''ok'' when won * 2 >= sales then ''warn'' else ''ng'' end;
    chk := chk || jsonb_build_object(''label'', ''記録もれ（販売登録との差・当日）'', ''st'', st, ''tx'', case when not hx then ''未取得'' when sales = 0 then '''' else won || ''/'' || sales || ''件'' end);
    if st in (''ng'', ''warn'') then
      iss := jsonb_build_object(''shop'', nm, ''lv'', st,
        ''tx'', ''ALL Mobileの販売登録'' || sales || ''件（回線'' || units || ''台）に対して、成約の記録は'' || won || ''組（モバイル'' || mobile || ''件）です。'',
        ''act'', rs || ''：成約した接客は、卓のiPadで「成約へ」まで進めてから卓を空ける。'');
      if st = ''ng'' then ing := ing || iss; else iwn := iwn || iss; end if;
    end if;

    -- 前日の確定値（販売登録は翌日に増えることがあるため）
    if s ? ''p_sales'' then
      psales := (s->>''p_sales'')::int; pwon := (s->>''p_won'')::int;
      if psales > pwon then
        iss := jsonb_build_object(''shop'', nm, ''lv'', case when pwon * 2 >= psales then ''warn'' else ''ng'' end,
          ''tx'', ''前日（'' || coalesce(m->>''plabel'', '''') || ''）の確定値：販売登録'' || psales || ''件に対して、成約の記録は'' || pwon || ''組でした。'',
          ''act'', rs || ''：前日に記録していない成約がないか、担当者に確認する。'');
        if pwon * 2 >= psales then iwn := iwn || iss; else ing := ing || iss; end if;
      end if;
    end if;

    select count(*) filter (where e->>''st'' = ''ok''), count(*) filter (where e->>''st'' <> ''na'') into okn, apn from jsonb_array_elements(chk) e;');

select pg_temp.patch('public.app__ops_eval(jsonb)',
  E'                else n || ''店中'' || used || ''店で、出勤と来店の記録がありました。要対応'' || ngn || ''件・注意'' || wnn || ''件。'' end;',
  E'                else case when nopen < n then ''営業'' else '''' end || nopen || ''店中'' || used || ''店で、出勤と来店の記録がありました。要対応'' || ngn || ''件・注意'' || wnn || ''件。''
                     || case when nopen < n then ''（休み'' || (n - nopen) || ''店）'' else '''' end end;');

-- 2) 表示
select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'CHECK</span>実践できているか（9項目）</div>''',
  E'CHECK</span>実践できているか（'' || jsonb_array_length(j->''shops''->0->''checks'') || ''項目）</div>''');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'  for k in 1..11 loop',
  E'  for k in 1..case when j->''shops''->0 ? ''shift'' then 15 else 11 end loop');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'''名刺（枚）'',''アンケート 回答/表示''])[k]',
  E'''名刺（枚）'',''アンケート 回答/表示'',''シフトの人数（ALL Mobile）'',''販売登録→成約の記録（当日・件→組）'',''回線→モバイル獲得の記録（当日・台→件）'',''前日の確定：販売登録→成約の記録''])[k]');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'        when 10 then s->>''cards'' else (s->>''sv_ans'') || ''/'' || (s->>''sv_total'') end;',
  E'        when 10 then s->>''cards'' when 11 then (s->>''sv_ans'') || ''/'' || (s->>''sv_total'')
        when 12 then coalesce(s->>''shift'', ''—'') when 13 then coalesce((s->>''sales'') || ''→'' || (s->>''won''), ''—'')
        when 14 then coalesce((s->>''units'') || ''→'' || (s->>''mobile''), ''—'') else coalesce((s->>''p_sales'') || ''→'' || (s->>''p_won''), ''—'') end;');

select pg_temp.patch('public.app__ops_report_html(jsonb)',
  E'    || ''判定の基準（退勤の入力・アンケート50%など）は仮の値です。運用を見て見直します。</div></td></tr>'';',
  E'    || case when j->''shops''->0 ? ''shift'' then ''シフトの人数・販売登録・回線は、ALL Mobile を読み取った値です（'' || public.app__h(j->>''gen'') || '' 時点。販売登録は翌日に増えることがあるため、前日の確定値も並べています）。<br>'' else '''' end
    || ''判定の基準（退勤の入力・アンケート50%など）は仮の値です。運用を見て見直します。</div></td></tr>'';');

-- 3) 件名・本文をまとめる部分を共通にする
create or replace function public.app__ops_pack(j jsonb) returns json language plpgsql immutable set search_path to '' as $fn$
declare tx text; e jsonb; s jsonb;
begin
  tx := '店舗管理システム 運営レポート ' || (j->>'label') || '（' || (j->>'gen') || ' 時点）' || E'\n\n' || (j->>'head1') || E'\n' || (j->>'head2') || E'\n';
  for s in select * from jsonb_array_elements(j->'shops') loop
    tx := tx || E'\n■ ' || (s->>'name') || '：実践 ' || (s->>'ok') || '/' || (s->>'ap') || '項目｜出勤' || (s->>'att') || '人・来店' || (s->>'visits') || '組・成約' || (s->>'won') || '組・モバイル' || (s->>'mobile') || '件'
      || case when s ? 'shift' then '｜シフト' || (s->>'shift') || '人・販売登録' || (s->>'sales') || '件' else '' end;
  end loop;
  tx := tx || E'\n\n【課題と次の一手】';
  if jsonb_array_length(j->'issues') = 0 then tx := tx || E'\nありません。'; end if;
  for e in select * from jsonb_array_elements(j->'issues') loop
    tx := tx || E'\n・' || case e->>'lv' when 'ng' then '［要対応］' else '［注意］' end || (e->>'shop') || '：' || (e->>'tx') || E'\n　→ ' || (e->>'act');
  end loop;
  return json_build_object('day', j->>'day', 'subject', j->>'subject', 'html', public.app__ops_report_html(j), 'text', tx,
    'total', j->'total', 'head1', j->>'head1', 'head2', j->>'head2');
end $fn$;

create or replace function public.app__ops_report_mail(p_day date default null, p_shops integer[] default array[4,6,9])
returns json language plpgsql stable security definer set search_path to '' as $fn$
begin
  return public.app__ops_pack(public.app__ops_eval(public.app__ops_metrics(p_day, p_shops)));
end $fn$;

-- 4) ALL Mobile の数字を受け取る入口（数字は 店舗ID → {shift, sales, units, p_sales} の形で渡す）
create or replace function public.app__ops_report_mail_ext(p_ext jsonb, p_day date default null, p_shops integer[] default array[4,6,9])
returns json language plpgsql stable security definer set search_path to '' as $fn$
declare m jsonb := public.app__ops_metrics(p_day, p_shops); d date := (m->>'day')::date; pd date := d - 1;
  p0 timestamptz := (pd::timestamp at time zone 'Asia/Tokyo'); p1 timestamptz := (d::timestamp at time zone 'Asia/Tokyo');
  sh jsonb := '[]'; s jsonb; x jsonb; pw integer;
begin
  if p_ext is null or jsonb_typeof(p_ext) <> 'object' then return public.app__ops_pack(public.app__ops_eval(m)); end if;
  for s in select * from jsonb_array_elements(m->'shops') loop
    x := p_ext->(s->>'id');
    if x is not null and jsonb_typeof(x) = 'object' and (x->>'shift') ~ '^[0-9]{1,4}$' and (x->>'sales') ~ '^[0-9]{1,5}$' and (x->>'units') ~ '^[0-9]{1,5}$' then
      s := s || jsonb_build_object('shift', (x->>'shift')::int, 'sales', (x->>'sales')::int, 'units', (x->>'units')::int);
      if pd >= date '2026-12-03' and (x->>'p_sales') ~ '^[0-9]{1,5}$' then
        select count(*) filter (where v.result = 'won') into pw from public.visits v
         where v.shop_id = (s->>'id')::int and v.started_at >= p0 and v.started_at < p1;
        s := s || jsonb_build_object('p_sales', (x->>'p_sales')::int, 'p_won', pw);
      end if;
    end if;
    sh := sh || jsonb_build_array(s);
  end loop;
  m := m || jsonb_build_object('shops', sh, 'plabel', to_char(pd, 'FMMM/FMDD'));
  return public.app__ops_pack(public.app__ops_eval(m));
end $fn$;

revoke execute on function public.app__ops_pack(jsonb) from public, anon, authenticated;
revoke execute on function public.app__ops_report_mail(date, integer[]) from public, anon, authenticated;
revoke execute on function public.app__ops_report_mail_ext(jsonb, date, integer[]) from public, anon, authenticated;
