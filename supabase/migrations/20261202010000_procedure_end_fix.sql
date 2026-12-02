-- 20. 手続き（顧客登録・データ移行）の完了の押し忘れ：完了時刻の修正と、その履歴（2026-12-02 代表の指示）
--  ・完了時刻は、これまで一度決まると変えられなかった。修正の指定（fx）があるときだけ変えられるようにする
--  ・直す前の時刻（押した時刻）・直した時刻・直した人・回数を表に残し、操作の記録（procedure.end_fix）にも毎回残す
--  ・管理画面に、修正の件数と履歴を返す
alter table public.visit_procedures
  add column if not exists pressed_at timestamptz,
  add column if not exists fixed_at timestamptz,
  add column if not exists fixed_staff_id integer references public.staff(staff_id),
  add column if not exists fixed_helper_id uuid references public.helpers(id),
  add column if not exists fix_count integer not null default 0;
comment on column public.visit_procedures.pressed_at is '完了のボタンを押した時刻（修正の前の時刻）';
comment on column public.visit_procedures.fixed_at is '完了時刻を最後に直した時刻';

create function pg_temp.patch(fn regprocedure, a text, b text) returns void language plpgsql as $$
declare d text := pg_get_functiondef(fn);
begin
  if position(a in d) = 0 then raise exception 'patch target not found in %: %', fn, left(a, 50); end if;
  execute replace(d, a, b);
end $$;

-- 1) 保存
select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'  ex public.visits; tb public.tables; seg jsonb; gid uuid; k text;',
  E'  ex public.visits; tb public.tables; seg jsonb; gid uuid; k text;
  pr public.visit_procedures; fx jsonb; ne timestamptz; fat timestamptz; fsid integer; fhid uuid;');

select pg_temp.patch('public.app_save_visit(uuid,text,jsonb)',
  E'          skipped = excluded.skipped;
    end if;
  end loop;',
  E'          skipped = excluded.skipped;
      fx := p_visit->k->''fx'';
      if jsonb_typeof(fx) = ''object'' then
        select * into pr from public.visit_procedures where visit_id = vid and kind = k;
        ne := public.app__ts(p_visit->k->>''e''); fat := public.app__ts(fx->>''at'');
        if pr.started_at is not null and ne is not null and fat is not null
           and (pr.fixed_at is null or fat > pr.fixed_at + interval ''50 milliseconds'') then
          if ne < pr.started_at - interval ''1 second'' then raise exception ''bad_proc_time'' using errcode = ''22023''; end if;
          fsid := (select ss.staff_id from public.staff_shops ss where ss.shop_id = s and (fx->>''by'') ~ ''^s[0-9]{1,9}$'' and ss.staff_id::text = substr(fx->>''by'', 2));
          fhid := (select hp.id from public.helpers hp where hp.shop_id = s and (fx->>''by'') ~ ''^h[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$'' and hp.id::text = lower(substr(fx->>''by'', 2)));
          if fsid is null and fhid is null then raise exception ''bad_request'' using errcode = ''22023''; end if;
          update public.visit_procedures set ended_at = greatest(ne, started_at),
                 pressed_at = coalesce(pressed_at, public.app__ts(fx->>''from''), pr.ended_at),
                 fixed_at = fat, fixed_staff_id = fsid, fixed_helper_id = fhid, fix_count = fix_count + 1
           where visit_id = vid and kind = k;
          insert into public.events(shop_id,device_id,actor_staff_id,action,target_table,target_id,before,after,reason)
            values (s, p_device, fsid, ''procedure.end_fix'', ''visit_procedures'', vid::text||'':''||k,
              jsonb_build_object(''ended_at'', case when pr.fixed_at is null then coalesce(public.app__ts(fx->>''from''), pr.ended_at) else pr.ended_at end),
              jsonb_build_object(''ended_at'', greatest(ne, pr.started_at), ''started_at'', pr.started_at, ''fixed_at'', fat, ''by'', fx->>''by'', ''count'', pr.fix_count + 1),
              ''完了の押し忘れ：完了時刻の修正'');
        end if;
      end if;
    end if;
  end loop;');

-- 2) 卓の画面へ返す（顧客登録・データ移行の2か所を同時に置き換える）
select pg_temp.patch('public.app__visit(public.visits)',
  E'''by'',coalesce(''s''||p.staff_id, ''h''||p.helper_id)',
  E'''by'',coalesce(''s''||p.staff_id, ''h''||p.helper_id),''fx'',case when p.fixed_at is not null then json_build_object(''from'',public.app__ms(p.pressed_at),''at'',public.app__ms(p.fixed_at),''by'',coalesce(''s''||p.fixed_staff_id, ''h''||p.fixed_helper_id)) end');

-- 3) 管理画面
select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'''moveOver'', count(*) filter (where p.kind = ''move'' and p.ended_at - p.started_at > interval ''30 minutes''))',
  E'''moveOver'', count(*) filter (where p.kind = ''move'' and p.ended_at - p.started_at > interval ''30 minutes''),
        ''fixN'', count(*) filter (where p.fixed_at is not null))');

select pg_temp.patch('public.app_report(uuid,text,date,date,integer)',
  E'    ''resv'', (select json_build_object(''total'',count(*),',
  E'    ''fixes'', coalesce((select json_agg(x) from (
        select public.app__ms(p.fixed_at) as at, sn.name as shop, tb.name as tbl, p.kind, public.app__ms(p.started_at) as s,
               public.app__ms(p.pressed_at) as pressed, public.app__ms(p.ended_at) as e, p.fix_count as n,
               coalesce(fs.display_name, fh.name) as by, coalesce(ps.display_name, ph.name) as staff
          from v join public.visit_procedures p on p.visit_id = v.id
          join public.shops sn on sn.shop_id = v.shop_id join public.tables tb on tb.id = v.table_id
          left join public.staff fs on fs.staff_id = p.fixed_staff_id left join public.helpers fh on fh.id = p.fixed_helper_id
          left join public.staff ps on ps.staff_id = p.staff_id left join public.helpers ph on ph.id = p.helper_id
         where p.fixed_at is not null order by p.fixed_at desc limit 50) x), ''[]''::json),
    ''resv'', (select json_build_object(''total'',count(*),');
