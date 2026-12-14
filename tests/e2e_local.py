import asyncio, json, re, subprocess, os
from playwright.async_api import async_playwright
P='file:///home/claude/tenpo-kanri/public/index.html'
T={'p_device':'uuid','p_secret':'text','p_visit':'jsonb','p_resv':'jsonb','p_actor':'text','p_id':'uuid','p_kind':'text','p_company':'text','p_name':'text','p_op':'text','p_answered':'boolean','p_service':'integer','p_clarity':'integer','p_return':'text','p_label':'text','p_password':'text','p_new':'text','p_old':'text','p_from':'date','p_to':'date','p_shop':'integer','p_counts':'jsonb','p_goals':'jsonb'}
ENV=dict(os.environ,PGPASSWORD='x')
OFF={'v':False}; CALLS={'n':0,'err':[]}
def psql(sql,j=None,role=True):
    a=['psql','-h','127.0.0.1','-p','5544','-U','authenticator' if role else 'postgres','-d','tk2','-Atq','-v','ON_ERROR_STOP=1']
    if j is not None: a+=['-v','j='+j]
    return subprocess.run(a,input=sql,capture_output=True,text=True,env=ENV)
def admin(sql): 
    r=psql(sql,role=False); return (r.stdout+r.stderr).strip()
async def handler(route):
    if OFF['v']: return await route.abort()
    req=route.request; fn=req.url.rsplit('/',1)[1]
    assert re.fullmatch(r'app_[a-z_]+',fn), fn
    assert req.headers.get('apikey'), 'no apikey'
    body=json.loads(req.post_data or '{}')
    ty=lambda k:'uuid' if (fn=='app_survey' and k=='p_visit') else 'text' if (k=='p_id' and fn in ('app_login','app_set_password','app_change_password','app_undo','app_fix_auth')) else T[k]
    args=', '.join(f"{k} => "+(f"(:'j'::jsonb->'{k}')" if ty(k)=='jsonb' else f"(:'j'::jsonb->>'{k}')::{ty(k)}") for k in body)
    r=psql(f"set role anon;\nselect public.{fn}({args});\n",json.dumps(body))
    CALLS['n']+=1
    if r.returncode!=0:
        CALLS['err'].append((fn,r.stderr.strip()[:200]))
        return await route.fulfill(status=403 if ('device_not_registered' in r.stderr or 'forbidden' in r.stderr) else 400,content_type='application/json',body=json.dumps({'message':r.stderr}))
    await route.fulfill(status=200,content_type='application/json',body=r.stdout.strip())
async def newpage(b,w,h):
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(P); await pg.click('#start-demo'); await pg.wait_for_selector('#add-table',timeout=15000)
    return pg,errs
async def saved(pg): await pg.wait_for_function("document.getElementById('net').textContent==='保存済み'",timeout=20000)
tiles=lambda pg: pg.locator('button.tile:not(.addt)')
async def gone(pg): await pg.wait_for_function("!document.querySelector('#modal .dlg')",timeout=20000)
ATT="select count(*) from attendance where shop_id=9000 and work_date=(now() at time zone 'Asia/Tokyo')::date"
async def hear(pg,age):
    b=pg.locator(f'[data-k="age"][data-v="{age}"]')
    if await b.get_attribute('aria-pressed')!='true': await b.click()
    for k in ['purpose','carrier','lines','net']: await pg.locator(f'[data-k="{k}"]').first.click()
    for k in ['src','own']:
        if await pg.locator(f'[data-k="{k}"]').count(): await pg.locator(f'[data-k="{k}"]').first.click()
async def run(b,tag,w,h):
    pg,errs=await newpage(b,w,h)
    async def shot(n):
        r=await pg.evaluate("({sw:document.documentElement.scrollWidth,cw:document.documentElement.clientWidth})")
        if r['sw']>r['cw']+1: print(tag,n,'OVERFLOW',r)
        await pg.screenshot(path=f'/home/claude/a_{tag}_{n}.png')
    GL="""select coalesce(string_agg(coalesce('s'||staff_id,'h')||':'||coalesce(goal_out::text,'-')||'/'||coalesce(goal_mobile::text,'-'),' ' order by clocked_in_at),'none') from attendance where shop_id=9000 and work_date=(now() at time zone 'Asia/Tokyo')::date"""
    print(tag,'tables',await tiles(pg).count(),'not clocked',await pg.locator('[id^="in-"]').count(),'| goal-missing marks',await pg.locator('[id^="gls-"]').count())
    a0=admin(ATT); await pg.locator('[id^="in-"]').first.click(); print(tag,'clock-in -> screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.box h2'),'| inputs',await pg.locator('.cnt-g input').count(),'| attendance before save',a0,'->',admin(ATT))
    await pg.click('#gs-save'); print(tag,'goals empty ->',await pg.text_content('#gs-err')); await pg.fill('#gs-go','1x0'); print(tag,'non-digit stripped ->',await pg.input_value('#gs-go')); await pg.fill('#gs-gm','5'); await shot('daystart'); await ov(pg,tag,'daystart')
    await pg.click('#gs-cancel'); print(tag,'cancel -> screen',await pg.text_content('#tb-t'),'| attendance',admin(ATT))
    await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','10'); await pg.fill('#gs-gm','5'); await pg.click('#gs-save'); await saved(pg); print(tag,'clocked in with goals: attendance',admin(ATT),'| goals',admin(GL))
    lid=await pg.locator('[id^="gl-"]').first.get_attribute('data-id'); await pg.locator('[id^="gl-"]').first.click(); print(tag,'late goals -> title',await pg.text_content('#tb-t'),'| save label',(await pg.text_content('#gs-save')).strip()); await pg.fill('#gs-go','3'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg); print(tag,'late goals saved: mark',await pg.locator(f'#gls-{lid}').count(),'| goals',admin(GL))
    await shot('home'); await saved(pg)
    # 押し間違いの取り消し：出勤
    a0=admin(ATT); await pg.locator('.person .un').last.click(); await shot('modal')
    print(tag,'popup:',await pg.text_content('#dlg-t'),'|',await pg.text_content('#dlg-gone'),'| focus on',await pg.evaluate("document.activeElement.id"))
    await pg.click('#dlg-no'); print(tag,'cancel keeps data: modal',await pg.locator('#modal .dlg').count(),'attendance',a0,'->',admin(ATT))
    await pg.locator('.person .un').last.click(); await pg.click('#dlg-yes'); await gone(pg)
    print(tag,'clock-in undone: attendance',a0,'->',admin(ATT),'| not clocked',await pg.locator('[id^="in-"]').count(),'| history',admin("select count(*) from events where action='attendance.undo' and before is not null"))
    await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','10'); await pg.fill('#gs-gm','5'); await pg.click('#gs-save'); await saved(pg)
    # 退勤と、その取り消し
    OUT="select count(*) from attendance where shop_id=9000 and clocked_out_at is not null and work_date=(now() at time zone 'Asia/Tokyo')::date"
    CNT="select coalesce(out_call::text,'null')||'/'||coalesce(out_stop::text,'null')||'/'||coalesce(fix_call::text,'null')||'/'||coalesce(fix_talk::text,'null')||'/'||coalesce(cards::text,'null')||' counts_at '||(counts_at is not null) from attendance where shop_id=9000 and work_date=(now() at time zone 'Asia/Tokyo')::date order by clocked_out_at desc nulls last limit 1"
    await pg.locator('[data-a="clockout"]').last.click(); print(tag,'day-end form:',await pg.text_content('#tb-t'),'|',await pg.text_content('.box h2'),'| inputs',await pg.locator('.cnt-g input').count(),'| db out before save',admin(OUT))
    await pg.click('#de-save'); print(tag,'empty ->',await pg.text_content('#de-err'))
    await pg.fill('#de-oc','10'); await pg.fill('#de-os','12'); await pg.fill('#de-fc','20'); await pg.fill('#de-ft','5'); await pg.fill('#de-cd','3'); await pg.click('#de-save'); print(tag,'stop>call ->',(await pg.text_content('#de-err'))[:30],'| db out',admin(OUT))
    await pg.fill('#de-os','4a'); print(tag,'non-digit stripped ->',await pg.input_value('#de-os')); await pg.fill('#de-os','4'); await pg.wait_for_selector('#pg-dl,#pg-ng',timeout=15000); print(tag,'progress box:',(await pg.text_content('#de-pg'))[:86]); await pg.locator('section.box').first.screenshot(path=f'/home/claude/a_{tag}_dayendbox.png'); await shot('dayend'); await ov(pg,tag,'dayend')
    await pg.click('#de-cancel'); print(tag,'cancel -> screen',await pg.text_content('#tb-t'),'| db out',admin(OUT))
    await pg.locator('[data-a="clockout"]').last.click(); await pg.fill('#de-oc','40'); await pg.fill('#de-os','8'); await pg.fill('#de-fc','25'); await pg.fill('#de-ft','6'); await pg.fill('#de-cd','5'); await pg.click('#de-save'); await saved(pg); await shot('out')
    print(tag,'saved: db counts',admin(CNT),'| card',(await pg.locator('.person.off').last.text_content()).strip()[:60],'| outbox',admin("select kind||'/'||status||'/'||replace(left(body,26),E'\\n',' ') from slack_outbox order by id desc limit 1"))
    await tiles(pg).nth(0).click(); rc=await pg.locator('[data-a="recv"]').count(); await pg.click('#go-home')
    print(tag,'clock-out: db',admin(OUT),'| status',await pg.locator('.person.off .st').last.text_content(),'| selectable at reception',rc,'of 4')
    await pg.locator('[data-k="clock_out"]').first.click(); print(tag,'clock-out undo popup:',await pg.text_content('#dlg-t'),'|',await pg.text_content('#dlg-gone'),'|',(await pg.text_content('#dlg-sub'))[:22]); await pg.click('#dlg-yes'); await gone(pg)
    print(tag,'undo clears counts:',admin("select count(*) from attendance where shop_id=9000 and counts_at is not null"),'| outbox',admin("select kind from slack_outbox order by id desc limit 1"))
    # 古い画面で退勤だけした人は、あとから数字を入れられる
    oid=await pg.evaluate("(async()=>{const s=S.staff.filter(x=>x.inAt&&!x.outAt).pop(); await call('app_clock_out',{p_device:DEV.device,p_secret:DEV.secret,p_actor:s.id}); await poll(); render(); return s.id})()")
    print(tag,'out w/o counts: status',await pg.text_content(f'#cs-{oid}'),'| enter button',await pg.locator(f'#cnt-{oid}').count()); await pg.click(f'#cnt-{oid}'); print(tag,'late form: title',await pg.text_content('#tb-t'),'| save label',(await pg.text_content('#de-save')).strip())
    for k,v in (('oc','0'),('os','0'),('fc','7'),('ft','2'),('cd','1')): await pg.fill(f'#de-{k}',v)
    await pg.click('#de-save'); await saved(pg); print(tag,'late saved: status',await pg.text_content(f'#cs-{oid}'),'| enter button',await pg.locator(f'#cnt-{oid}').count(),'| db',admin(CNT))
    await pg.click(f'#uo-{oid}'); await pg.click('#dlg-yes'); await gone(pg)
    print(tag,'clock-out undone: db',admin(OUT),'| on duty buttons',await pg.locator('[data-a="clockout"]').count(),'| history',admin("select count(*) from events where action in ('attendance.clock_out','attendance.clock_out_undo')"))
    # 応援スタッフ
    await pg.click('#add-help'); print(tag,'company options',await pg.locator('#help-co option').all_text_contents(),'| other input before',await pg.locator('#help-co-other').count())
    await pg.select_option('#help-co','その他（会社名を入力）'); await pg.fill('[data-f="name"]','試験'); await pg.click('#help-save'); print(tag,'other w/o name:',await pg.text_content('#help-err'),'| helpers',admin("select count(*) from helpers"))
    await pg.fill('#help-co-other','試験商事'); await pg.click('#help-save'); print(tag,'after helper add -> screen',await pg.text_content('#tb-t'),'|',(await pg.text_content('#gs-save')).strip()); await pg.fill('#gs-go','6'); await pg.fill('#gs-gm','0'); await pg.click('#gs-save'); await saved(pg); print(tag,'helper goals',admin("select goal_out||'/'||goal_mobile from attendance where helper_id is not null order by clocked_in_at desc limit 1")); print(tag,'other saved:',admin("select company_other||'/'||coalesce(company_id::text,'-') from helpers order by created_at desc limit 1"),'| card',(await pg.locator('.person:not(.add)').last.text_content()).strip()[:40])
    await pg.locator('[data-k="helper"]').last.click(); await pg.click('#dlg-yes'); await gone(pg)
    await pg.click('#add-help'); await pg.fill('[data-f="name"]','試験'); await pg.click('#help-save'); await pg.click('#gs-cancel'); await saved(pg); h0=admin("select count(*) from helpers"); p0=await pg.locator('.person:not(.add)').count()
    await pg.locator('[data-k="helper"]').last.click(); t=await pg.text_content('#dlg-t'); await pg.click('#dlg-yes'); await gone(pg)
    print(tag,'helper undone:',t,'| helpers',h0,'->',admin("select count(*) from helpers"),'| cards',p0,'->',await pg.locator('.person:not(.add)').count())
    # full flow
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out')
    await pg.click('[data-k="age"][data-v="70〜74歳"]'); await pg.click('#extra-0'); print(tag,'age only: disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left')); await hear(pg,'70〜74歳'); print(tag,'all 5: disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left')); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click()
    await pg.click('#p-net'); await pg.click('#w-carrier'); await pg.click('#act-est'); await saved(pg)
    await pg.click('#go-back'); print(tag,'back ->',await pg.text_content('#tb-t')); await saved(pg)
    print(tag,'segments after back',admin("select count(*) from visit_segments g join visits v on v.id=g.visit_id where v.ended_at is null"))
    await pg.locator('[data-a="pick"]').first.click(); await pg.click('#p-net'); print(tag,'qty hidden before win',await pg.locator('#q-carrier').count()==0); await pg.click('#w-carrier'); print(tag,'qty default',(await pg.text_content('#qv-carrier')),'minus disabled',await pg.is_disabled('#qm-carrier'))
    await pg.click('#qp-carrier'); await pg.click('#qp-carrier'); await pg.click('#qm-carrier'); await saved(pg); await shot('qty')
    print(tag,'qty ui',await pg.text_content('#qv-carrier'),'| sum',(await pg.text_content('.action .sum')).strip(),'| db',admin("select sp.product_key||'='||sp.qty from segment_products sp join visit_segments g on g.id=sp.segment_id join visits v on v.id=g.visit_id where v.ended_at is null and sp.won_at is not null"))
    print(tag,'end disabled with win',await pg.is_disabled('#serve-end'),'| why shown',await pg.locator('#end-why').count())
    srv=await pg.evaluate("(async()=>{const p=JSON.parse(JSON.stringify(V())); p.closed=true; p.result='lost'; try{await call('app_save_visit',{p_device:DEV.device,p_secret:DEV.secret,p_visit:p}); return 'accepted'}catch(e){return e.status+' '+String(e.body).slice(0,90)}})()")
    print(tag,'server on lost close with win:',srv,'| still open',admin("select count(*) from visits where ended_at is null"))
    await pg.click('#w-carrier'); print(tag,'after unpress: end disabled',await pg.is_disabled('#serve-end'),'| why shown',await pg.locator('#end-why').count(),'| won disabled',await pg.is_disabled('#serve-won'),'|',await pg.text_content('#won-why')); await saved(pg); await shot('nowin')
    srv=await pg.evaluate("(async()=>{const p=JSON.parse(JSON.stringify(V())); p.phase='after'; p.result='won'; try{await call('app_save_visit',{p_device:DEV.device,p_secret:DEV.secret,p_visit:p}); return 'accepted'}catch(e){return e.status+' '+String(e.body).slice(0,90)}})()")
    print(tag,'server on won with 0 product:',srv,'| result in db',admin("select coalesce(result,'null')||'/'||phase from visits where ended_at is null"))
    await pg.click('#w-carrier'); print(tag,'with win: won disabled',await pg.is_disabled('#serve-won'),'| won-why',await pg.locator('#won-why').count()); await pg.click('#qp-carrier'); await saved(pg)
    sv=await pg.evaluate("(async()=>{const id=seg(V()).sid; const r=await call('app_clock_out',{p_device:DEV.device,p_secret:DEV.secret,p_actor:id}); A.clockout({id}); render(); return (r.error||'accepted')+' | '+document.getElementById('dlg-t').textContent+' | '+document.getElementById('dlg-err').textContent})()")
    print(tag,'clock-out while serving:',sv); await pg.click('#dlg-no'); await gone(pg)
    await pg.click('#serve-won'); print(tag,'won -> screen',await pg.text_content('#tb-t')); await pg.click('#ho-yes'); await pg.click('#ho-fee-n'); await pg.click('#ho-rno-n'); await pg.click('#ho-note-n'); await pg.click('#ho-next'); await pg.locator('[data-a="pick"]').nth(1).click()
    PR="select coalesce(string_agg(p.kind||':'||(p.started_at is not null)||':'||coalesce('s'||p.staff_id,'h'||p.helper_id,'none'),' ' order by p.kind),'no rows') from visit_procedures p join visits v on v.id=p.visit_id where v.ended_at is null"
    print(tag,'after pick -> screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.sec h2'),'| setup-start button',await pg.locator('#setup-start').count(),'| staff choices',await pg.locator('[data-a="procwho"]').count(),'| skip link',await pg.locator('#pw-back').count()); await saved(pg); await shot('procwho'); await ov(pg,tag,'procwho')
    print(tag,'before choosing: db procedures',admin(PR)); tid=await pg.evaluate("S.tid"); await pg.click('#go-home'); await pg.click(f'[data-a="table"][data-id="{tid}"]'); print(tag,'reopen table -> screen',await pg.text_content('#tb-t'))
    who=await pg.locator('[data-a="procwho"]').nth(1).get_attribute('data-id'); await pg.locator('[data-a="procwho"]').nth(1).click(); await saved(pg); print(tag,'chosen',who,'-> screen',await pg.text_content('#tb-t'),'| shown',await pg.text_content('#setup-by'),'| db',admin(PR))
    await pg.click('#move-start'); print(tag,'move start -> screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.sec h2'),'| skip link',await pg.locator('#pw-back').count()); await pg.click('#pw-back'); print(tag,'not yet -> screen',await pg.text_content('#tb-t'),'| db',admin(PR))
    await pg.click('#move-start'); await pg.locator('[data-a="procwho"]').first.click(); await saved(pg); print(tag,'move chosen: shown',await pg.text_content('#move-by'),'| db',admin(PR))
    print(tag,'70+ fam alert shown',await pg.locator('#fam-box').count()); await pg.click('#fam-done'); await pg.click('#setup-sim-1'); await pg.click('#setup-dev-0'); await pg.click('#move-data-y'); await saved(pg)
    await pg.wait_for_timeout(5600); await shot('after')
    print(tag,'carrier hidden',await pg.query_selector('#p-carrier') is None, 'title',await pg.text_content('#tb-t'))
    # 完了の押し忘れ：完了時刻の修正（開始を50分前にずらして確かめる）
    FX="select coalesce(string_agg(p.kind||':'||coalesce(round(extract(epoch from (p.ended_at-p.started_at))/60)::text,'open')||'min:pressed='||(p.pressed_at is not null)||':fix='||p.fix_count||':by='||coalesce('s'||p.fixed_staff_id,'h'||p.fixed_helper_id,'-'),' ' order by p.kind),'no rows')||' | events '||(select count(*) from events where action='procedure.end_fix' and at > now() - interval '3 minutes') from visit_procedures p join visits v on v.id=p.visit_id where v.ended_at is null"
    admin("update visit_procedures p set started_at = p.started_at - interval '50 minutes' from visits v where v.id=p.visit_id and v.ended_at is null"); await pg.wait_for_timeout(6200)
    print(tag,'fix: timers after shift',await pg.evaluate("[...document.querySelectorAll('.timer .big')].map(e=>e.textContent).join('/')"),'| late links',await pg.locator('#setup-late').count(),await pg.locator('#move-late').count())
    await pg.click('#setup-late'); print(tag,'fix: screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.box h2'),'| late note',await pg.locator('#pf-late').count(),'| now button',await pg.locator('#pf-now').count())
    await pg.click('#pf-save'); print(tag,'fix: empty ->',await pg.text_content('#pf-err'))
    await pg.fill('#pf-time',await pg.evaluate("hm(V().setup.s+20*60000)")); await pg.click('#pf-save'); print(tag,'fix: no person ->',await pg.text_content('#pf-err'))
    await pg.fill('#pf-time',await pg.evaluate("hm(V().setup.s-10*60000)")); await pg.locator('[data-a="pfby"]').first.click(); await pg.click('#pf-save'); print(tag,'fix: before start ->',await pg.text_content('#pf-err'))
    await pg.fill('#pf-time',await pg.evaluate("hm(now()+10*60000)")); await pg.click('#pf-save'); print(tag,'fix: future ->',await pg.text_content('#pf-err')); await shot('procfix'); await ov(pg,tag,'procfix')
    await pg.fill('#pf-time',await pg.evaluate("hm(V().setup.s+20*60000)")); await pg.click('#pf-save'); await saved(pg)
    print(tag,'fix: saved -> screen',await pg.text_content('#tb-t'),'| shown',await pg.text_content('#setup-fx'),'| db',admin(FX))
    await pg.wait_for_timeout(400)
    await pg.click('#setup-fix'); print(tag,'fix again: prefilled',await pg.input_value('#pf-time'),'| now button',await pg.locator('#pf-now').count()); await pg.locator('[data-a="pfby"]').nth(1).click(); await pg.click('#pf-save'); print(tag,'fix again: same time ->',await pg.text_content('#pf-err'))
    await pg.fill('#pf-time',await pg.evaluate("hm(V().setup.s+25*60000)")); await pg.click('#pf-save'); await saved(pg); await pg.wait_for_timeout(5600)
    print(tag,'fix again: shown after sync',await pg.text_content('#setup-fx'),'| db',admin(FX)); await shot('after_fixed')
    await pg.click('#setup-fix'); await pg.click('#pf-cancel'); print(tag,'fix cancel -> screen',await pg.text_content('#tb-t'),'| back button keeps record',admin(FX))
    await pg.click('#move-end'); print(tag,'late complete (50 min) -> screen',await pg.text_content('#tb-t'),'| late note',await pg.locator('#pf-late').count(),'| now button',await pg.locator('#pf-now').count()); await ov(pg,tag,'proclate')
    await pg.click('#pf-now'); await saved(pg); print(tag,'now -> screen',await pg.text_content('#tb-t'),'| db',admin(FX))
    await pg.click('#a-5'); await pg.click('#b-4'); await pg.click('#c-0'); await pg.click('#sv-send'); await pg.click('#thanks-back'); await saved(pg)
    print(tag,'end ->',await pg.text_content('#tb-t'),'tables',await tiles(pg).count())
    # guide skip
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').nth(1).click(); await pg.click('#type-in_guide'); print(tag,'guide ->',await pg.text_content('#tb-t')); await pg.click('#serve-end'); await saved(pg)
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').nth(1).click(); await pg.click('#type-in_guide_h'); print(tag,'guide with hearing ->',await pg.text_content('#tb-t'),'| types',await pg.evaluate("9")); await pg.click('#mode-staff')
    print(tag,'inbound staff entry:',(await pg.text_content('#sh-note'))[:14],'| questions',await pg.locator('.box > .sec').count()-1,'| left',await pg.text_content('#sh-left'),'| src buttons',await pg.locator('[data-k="src"]').count(),'| own buttons',await pg.locator('[data-k="own"]').count())
    await pg.locator('[data-k="age"][data-v="60〜64歳"]').click()
    for k in ['purpose','carrier','lines','net']: await pg.locator(f'[data-k="{k}"]').first.click()
    print(tag,'5 of 7 chosen: done disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left')); await pg.locator('[data-k="src"]').nth(4).click(); await pg.locator('[data-k="own"]').nth(1).click(); await shot('staff7'); await ov(pg,tag,'staff7')
    await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click(); await saved(pg); print(tag,'inbound staff saved: db',admin("select v.hearing_by||' / '||h.source||' / '||h.owner_present from visit_hearings h join visits v on v.id=h.visit_id order by h.answered_at desc limit 1"),'| owner warning',await pg.locator('#own-warn').count()); await pg.click('#serve-end'); await saved(pg)
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); print(tag,'outbound staff entry:',(await pg.text_content('#sh-note'))[:14],'| src buttons',await pg.locator('[data-k="src"]').count()); await hear(pg,'50代'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click(); await pg.click('#serve-end'); await saved(pg)
    # ヒアリングの途中で終了（成約なし）
    LAST="select phase||'/'||coalesce(result,'null')||'/'||coalesce(hearing_by,'null')||'/h'||(select count(*) from visit_hearings h where h.visit_id=v.id)||'/g'||(select count(*) from visit_segments g where g.visit_id=v.id)||'/ended '||(ended_at is not null) from visits v order by started_at desc limit 1"
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').nth(1).click(); await pg.click('#type-in_guide_h'); await pg.click('#hear-end'); await shot('endhear')
    print(tag,'end at mode: dlg',await pg.text_content('#dlg-t'),'|',(await pg.text_content('#dlg-sub'))[:40],'| gone text',await pg.locator('#dlg-gone').count()); await pg.click('#dlg-no'); await gone(pg)
    await pg.click('#mode-cust'); print(tag,'cust screen link',(await pg.text_content('#hear-end')).strip()); await pg.click('#opt-0'); await pg.click('#q-next'); await pg.click('#hear-end'); await pg.click('#dlg-yes'); await gone(pg); await saved(pg)
    print(tag,'ended at cust q2 ->',await pg.text_content('#tb-t'),'| db',admin(LAST),'| open',admin("select count(*) from visits where ended_at is null"))
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await pg.click('[data-k="age"][data-v="70〜74歳"]'); await pg.click('#hear-end'); await pg.click('#dlg-yes'); await gone(pg); await saved(pg)
    print(tag,'ended at staffhear (1 of 5) -> db',admin(LAST))
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await hear(pg,'60〜64歳'); await pg.click('#sh-done'); await pg.click('#hear-end'); await pg.click('#dlg-yes'); await gone(pg); await saved(pg)
    print(tag,'ended at pick (hearing done) -> db',admin(LAST),'| tables',await tiles(pg).count())
    # 声掛けの区分（アウトバウンド・什器付き・イベント）は「今お使いの携帯会社」だけ必須（2026-12-06）
    HL="select v.visit_type||' age='||coalesce(h.age_band,'null')||' purpose='||coalesce(h.purpose,'null')||' carrier='||coalesce(h.carrier,'null')||' lines='||coalesce(h.family_lines,'null')||' net='||coalesce(h.home_net,'null') from visits v join visit_hearings h on h.visit_id=v.id order by v.started_at desc limit 1"
    for ty in ['out','fix','event']:
        await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-'+ty)
        first=await pg.evaluate("document.querySelector('#app .box .sec h2').textContent")
        print(tag,ty,'min hearing: note',(await pg.text_content('#sh-note'))[:22],'| first question',first[:14],'| marks',await pg.evaluate("[...document.querySelectorAll('#app .box .sec h2 .chip')].map(e=>e.textContent).join('/')"),'| disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left'))
        await pg.locator('[data-k="lines"]').nth(1).click(); print(tag,ty,'lines only: disabled',await pg.is_disabled('#sh-done'))
        await pg.locator('[data-k="carrier"]').nth(2).click(); print(tag,ty,'carrier chosen: disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left'))
        if ty=='out': await shot('hearmin'); await ov(pg,tag,'hearmin')
        await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click(); await saved(pg)
        print(tag,ty,'saved -> db',admin(HL),'| memo',await pg.evaluate("[...document.querySelectorAll('dl.memo dd')].map(e=>e.textContent).join('/')"),'| screen',await pg.text_content('#tb-t'))
        if ty=='out': await shot('hearmin_serve')
        await pg.click('#serve-end'); await saved(pg)
    # ほかの区分は、これまでどおり全問が必須
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-revisit')
    await pg.locator('[data-k="carrier"]').first.click(); print(tag,'revisit carrier only: disabled',await pg.is_disabled('#sh-done'),'|',await pg.text_content('#sh-left'),'| marks',await pg.evaluate("[...new Set([...document.querySelectorAll('#app .box .sec h2 .chip')].map(e=>e.textContent))].join('/')"))
    await pg.click('#hear-end'); await pg.click('#dlg-yes'); await gone(pg); await saved(pg)
    # データベース側の検査：画面を通さずに送っても、決まりどおりに受ける・断る
    RPC="""async ([ty,h])=>{const t=S.tables.find(x=>!x.v); const v={id:uuid(),tid:t.id,recv:S.staff.find(s=>s.inAt&&!s.outAt).id,type:ty,at:Date.now(),phase:'ready',by:'staff',h,segs:[],setup:{},move:{}};
      try{await call('app_save_visit',{p_device:DEV.device,p_secret:DEV.secret,p_visit:v}); await call('app_save_visit',{p_device:DEV.device,p_secret:DEV.secret,p_visit:{...v,closed:true}}); return 'ok';}
      catch(e){ if(String(e.body||e.message).includes('hearing_incomplete')) return 'hearing_incomplete'; return 'error '+String(e.body||e.message).slice(0,80);} }"""
    n0=admin("select count(*) from visits")
    for ty,h in [('out',{'carrier':'ドコモ'}),('event',{'carrier':'au','net':'ない'}),('fix',{'age':'30代','lines':'2台'}),('out',{'purpose':'その他'}),('in',{'carrier':'ドコモ'}),('revisit',{'age':'30代','purpose':'その他','carrier':'au','lines':'1台'}),('in',{'age':'30代','purpose':'その他','carrier':'au','lines':'1台','net':'ない'})]:
        print(tag,'server check',ty,''.join(sorted(k[0] for k in h)),'->',await pg.evaluate(RPC,[ty,h]))
    print(tag,'server check: visits',n0,'->',admin("select count(*) from visits"),'| open',admin("select count(*) from visits where ended_at is null"),'| null-age hearings',admin("select count(*) from visit_hearings where age_band is null"))
    await pg.reload(); await pg.wait_for_selector('#add-table',timeout=15000)
    # お客様記入：7問（きっかけ → 5問 → ご契約者様）
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-in_guide_h'); await pg.click('#mode-cust')
    print(tag,'cust Q1:',await pg.text_content('.paper h2'),'| options',await pg.locator('.opt').count(),'|',(await pg.text_content('.lead span')).strip()); await shot('q1'); await ov(pg,tag,'q1')
    await pg.click('#opt-1'); await pg.click('#q-next'); await pg.click('#opt-4'); await pg.click('#q-next'); await pg.click('#opt-0'); await pg.click('#q-next'); await pg.click('#opt-0'); await pg.click('#q-next'); await pg.click('#opt-1'); await pg.click('#q-next')
    print(tag,'cust Q6:',await pg.text_content('.paper h2'),'| options',await pg.locator('.opt').all_text_contents()); await shot('q6'); await ov(pg,tag,'q6'); await pg.click('#opt-2'); await pg.click('#q-next')
    print(tag,'cust Q7 note:',(await pg.text_content('#q-note'))[:30],'|',await pg.text_content('.paper h2'),'| options',await pg.locator('.opt').all_text_contents(),'| next',(await pg.text_content('#q-next')).strip()); await shot('q7'); await ov(pg,tag,'q7')
    await pg.click('#opt-1'); await pg.click('#q-next'); await pg.click('#cust-done'); await pg.locator('[data-a="pick"]').first.click(); await saved(pg)
    print(tag,'serve: owner warning',await pg.locator('#own-warn').count(),'| memo',(await pg.text_content('.memo'))[-58:],'| cable suggestion','ケーブルテレビ' in (await pg.text_content('.box .grid')))
    print(tag,'db hearing',admin("select source||' / '||owner_present||' / '||home_net from visit_hearings order by answered_at desc limit 1")); await shot('ownwarn'); await ov(pg,tag,'ownwarn')
    await pg.click('#serve-end'); await saved(pg)
    # back = void
    n0=admin("select count(*) from visits")
    await tiles(pg).nth(2).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-in_meo'); await saved(pg)
    n1=admin("select count(*) from visits"); await pg.click('#go-back'); print(tag,'void popup:',await pg.text_content('#dlg-t'),'|',await pg.text_content('#dlg-gone')); await pg.click('#dlg-no'); print(tag,'void cancelled: visits',admin("select count(*) from visits"),'title',await pg.text_content('#tb-t')); await pg.click('#go-back'); await pg.click('#dlg-yes'); await saved(pg)
    print(tag,'void: visits',n0,'->',n1,'->',admin("select count(*) from visits"),'title',await pg.text_content('#tb-t'))
    await pg.click('#go-home')
    # reservation register + cancel
    await pg.click('#role-resv'); await pg.click('#resv-new')
    d=await pg.evaluate("(()=>{const d=new Date(Date.now()+3*3600e3);const p=n=>String(n).padStart(2,'0');return [d.getFullYear()+'-'+p(d.getMonth()+1)+'-'+p(d.getDate()),p(d.getHours())+':'+p(d.getMinutes())]})()")
    await pg.fill('#rf-date',d[0]); await pg.fill('#rf-time',d[1]); await pg.click('#rf-save'); await saved(pg); await shot('resv')
    print(tag,'resv rows',await pg.locator('.rv').count(),'nos',await pg.evaluate("[...document.querySelectorAll('.rv .w span')].map(e=>(e.textContent.match(/R-\\d+|採番中/)||[''])[0]).join(',')"))
    r0=admin("select count(*) from reservations where shop_id=9000"); await pg.locator('[data-k="reservation"]').last.click(); tt=await pg.text_content('#dlg-t'); sub=await pg.text_content('#dlg-sub'); await pg.click('#dlg-yes'); await gone(pg)
    print(tag,'resv deleted:',tt,'| rows',await pg.locator('.rv').count(),'| db',r0,'->',admin("select count(*) from reservations where shop_id=9000"),'| cancel note','キャンセル' in sub,'| counted as cancel',admin("select count(*) from reservations where shop_id=9000 and status='cancel'"))
    await pg.click('#resv-new'); await pg.fill('#rf-date',d[0]); await pg.fill('#rf-time',d[1]); await pg.click('#rf-save'); await saved(pg)
    n1=await pg.locator('.rv').count(); print(tag,'first at this time: no dialog',await pg.locator('#modal .dlg').count(),'rows',n1)
    await pg.click('#resv-new'); await pg.fill('#rf-date',d[0]); await pg.fill('#rf-time',d[1]); await pg.click('#rf-save'); await shot('dupresv')
    print(tag,'dup dialog:',await pg.text_content('#dlg-t'),'|',await pg.text_content('#dlg-sub'),'|',(await pg.text_content('#dlg-no')).strip(),'/',(await pg.text_content('#dlg-yes')).strip()); await pg.click('#dlg-no'); await gone(pg)
    print(tag,'dup cancel -> screen',await pg.text_content('#tb-t'),'| db',admin("select count(*) from reservations where shop_id=9000 and status='booked'"))
    await pg.click('#rf-save'); await pg.click('#dlg-yes'); await gone(pg); await saved(pg); print(tag,'dup accepted: rows',n1,'->',await pg.locator('.rv').count(),'| db same time',admin("select max(c) from (select count(*) c from reservations where shop_id=9000 and status='booked' group by reserved_at) x"))
    await pg.locator('[data-k="reservation"]').last.click(); await pg.click('#dlg-yes'); await gone(pg)
    await pg.locator('[data-a="rcancel"]').last.click(); await saved(pg)
    # reservation due -> auto table -> no-show
    admin("update reservations set reserved_at=now()+interval '10 minutes' where id=(select id from reservations where status='booked' order by reserved_at limit 1)")
    await pg.click('#role-staff'); await pg.wait_for_function("document.querySelectorAll('button.tile.rsv').length===1",timeout=15000); await shot('rsv')
    print(tag,'auto table: tiles',await tiles(pg).count(),'alert badge',await pg.text_content('.b-alert') if await pg.locator('.b-alert').count() else '-')
    await pg.locator('button.tile.rsv').click(); await pg.click('#resv-noshow'); await saved(pg); print(tag,'after noshow tiles',await tiles(pg).count())
    await pg.click('#add-table'); await saved(pg); a=await tiles(pg).count(); t0=admin("select count(*) from tables where shop_id=9000"); await pg.click('#rm-table'); tt=await pg.text_content('#dlg-t'); await pg.click('#dlg-yes'); await gone(pg); print(tag,'add/remove',a,'->',await tiles(pg).count(),'|',tt,'| table rows',t0,'->',admin("select count(*) from tables where shop_id=9000"))
    await pg.locator('.person .un').first.click(); await pg.click('#dlg-yes'); await pg.wait_for_selector('#dlg-err'); print(tag,'in use ->',await pg.text_content('#dlg-err'),'| attendance',admin(ATT)); await pg.click('#dlg-no'); await gone(pg)
    await pg.click('#role-mgr'); await shot('mgr'); print(tag,'mgr kpi',await pg.evaluate("[...document.querySelectorAll('.kpi .v')].map(e=>e.textContent).join('/')"))
    # offline
    await pg.click('#role-staff'); OFF['v']=True
    await tiles(pg).nth(0).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-fix'); await hear(pg,'30代'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click(); await pg.click('#p-coat')
    await pg.wait_for_timeout(1500); print(tag,'offline msg:',await pg.text_content('#net'),'| screen',await pg.text_content('#tb-t')); await shot('offline')
    OFF['v']=False; await saved(pg)
    print(tag,'after reconnect:',admin("select v.visit_type||' '||v.phase||' h='||(select age_band from visit_hearings h where h.visit_id=v.id)||' prod='||(select count(*) from segment_products sp join visit_segments g on g.id=sp.segment_id where g.visit_id=v.id) from visits v where v.ended_at is null"))
    await pg.click('#serve-end'); await saved(pg)
    print(tag,'errors',errs); return pg
K='file:///home/claude/tenpo-kanri/public/kanri.html'
async def ov(pg,tag,n):
    r=await pg.evaluate("({sw:document.documentElement.scrollWidth,cw:document.documentElement.clientWidth})")
    if r['sw']>r['cw']+1: print(tag,n,'OVERFLOW',r)
    await pg.screenshot(path=f'/home/claude/a_{tag}_{n}.png')
async def run_login(b,tag,w,h,first):
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(P); await pg.wait_for_selector('#lg-id'); await ov(pg,tag,'start')
    PW='local-test-pass-1'
    await pg.fill('#lg-id','shiken'); await pg.fill('#lg-pw','wrong-one'); await pg.click('#lg-go')
    if first:
        await pg.wait_for_selector('#lg-new'); await pg.fill('#lg-new','short'); await pg.fill('#lg-new2','short'); await pg.click('#lg-go'); print(tag,'short ->',await pg.text_content('#lg-err'))
        await pg.fill('#lg-new',PW); await pg.fill('#lg-new2',PW+'x'); await pg.click('#lg-go'); print(tag,'mismatch ->',await pg.text_content('#lg-err'))
        await pg.fill('#lg-new',PW); await pg.fill('#lg-new2',PW); await pg.click('#lg-go')
    else:
        await pg.wait_for_selector('#lg-err'); print(tag,'wrong pw ->',await pg.text_content('#lg-err'))
        await pg.fill('#lg-pw',PW); await pg.click('#lg-go')
    await pg.wait_for_selector('#add-table',timeout=15000)
    print(tag,'logged in: shop',await pg.text_content('.b-box b'),'| bar',await pg.text_content('#who'),'| staff',await pg.locator('.person:not(.add)').count(),'| mgr tab',await pg.text_content('#mgr-label'),'| kanri link',await pg.locator('#to-kanri').count(),'| reset btn',await pg.locator('#demo-reset').count())
    if await pg.locator('[id^="in-"]').count(): await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','2'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    if await tiles(pg).count()==0: await pg.click('#add-table'); await saved(pg)
    await tiles(pg).nth(0).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-in_guide'); await pg.click('#p-support'); await pg.click('#serve-end'); await saved(pg)
    await pg.click('#role-mgr'); print(tag,'table role: kpi tiles',await pg.locator('.kpi').count(),'title',await pg.text_content('#tb-t')); await ov(pg,tag,'notice')
    await pg.click('#logout'); await pg.wait_for_selector('#lg-id'); print(tag,'after logout: start screen',await pg.locator('#start-demo').count())
    # パスワードを変える（手元の使い捨てデータベースの試験用の値。最後に元へ戻す）
    PW2='local-test-pass-9'
    await pg.fill('#lg-id','shiken'); await pg.fill('#lg-pw',PW); await pg.click('#lg-go'); await pg.wait_for_selector('#add-table',timeout=15000)   # 1台ログインした状態にする
    dv0=admin("select count(*) from devices where login_id='shiken' and revoked_at is null")
    await pg.evaluate("store.del('tk_dev')"); await pg.reload(); await pg.wait_for_selector('#lg-id')
    await pg.fill('#lg-id','shiken'); await pg.click('#lg-chg'); await pg.wait_for_selector('#cg-old'); print(tag,'change form: id carried',await pg.input_value('#cg-id'))
    await pg.fill('#cg-old','wrong-one'); await pg.fill('#cg-new',PW2); await pg.fill('#cg-new2',PW2); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-err'); print(tag,'wrong old ->',await pg.text_content('#lg-err'))
    await pg.fill('#cg-old',PW); await pg.fill('#cg-new',PW2); await pg.fill('#cg-new2',PW2+'x'); await pg.click('#lg-go'); await pg.wait_for_function("document.getElementById('lg-err')&&document.getElementById('lg-err').textContent.includes('同じでは')"); print(tag,'mismatch ->',await pg.text_content('#lg-err'))
    await pg.fill('#cg-old',PW); await pg.fill('#cg-new',PW2); await pg.fill('#cg-new2',PW2); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-msg',timeout=15000)
    print(tag,'changed ->',await pg.text_content('#lg-msg'),'| devices of this id still in',dv0,'->',admin("select count(*) from devices where login_id='shiken' and revoked_at is null"),'| history',admin("select count(*) from events where action='password.changed'"))
    await pg.fill('#lg-id','shiken'); await pg.fill('#lg-pw',PW); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-err'); print(tag,'old password ->',await pg.text_content('#lg-err'))
    await pg.fill('#lg-pw',PW2); await pg.click('#lg-go'); await pg.wait_for_selector('#add-table',timeout=15000); print(tag,'new password -> logged in'); await pg.click('#logout'); await pg.wait_for_selector('#lg-id'); await ov(pg,tag,'chg')
    await pg.click('#lg-chg'); await pg.fill('#cg-id','shiken'); await pg.fill('#cg-old',PW2); await pg.fill('#cg-new',PW); await pg.fill('#cg-new2',PW); await pg.screenshot(path=f'/home/claude/a_{tag}_chg.png'); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-msg',timeout=15000)
    print(tag,'login errors',errs); await ctx.close()
async def run_personal(b,tag,w,h,first):
    # 個人ごとのID（手元の使い捨てデータベースの試験用。持ち主＝試験 二郎）
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(P); await pg.wait_for_selector('#lg-id')
    PW='local-test-pass-3'
    await pg.fill('#lg-id','kojin'); await pg.fill('#lg-pw',PW); await pg.click('#lg-go')
    if first:
        await pg.wait_for_selector('#lg-new'); await pg.fill('#lg-new',PW); await pg.fill('#lg-new2',PW); await pg.click('#lg-go')
    await pg.wait_for_selector('#add-table',timeout=15000)
    print(tag,'personal: bar',await pg.text_content('#who'),'| first card',await pg.evaluate("document.querySelector('.person .nm').textContent"),'| tag on first',await pg.locator('.person').first.locator('.metag').count(),'| tags',await pg.locator('.metag').count())
    await ov(pg,tag,'me_home')
    if await tiles(pg).count()==0: await pg.click('#add-table'); await saved(pg)
    if await pg.locator('#in-s2').count():
        await tiles(pg).nth(0).click(); await pg.wait_for_selector('[data-a="recv"], #recv-me-off'); print(tag,'personal: before clock-in note',await pg.locator('#recv-me-off').count()); await pg.click('#role-staff')
        await pg.click('#in-s2'); await pg.fill('#gs-go','1'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    await tiles(pg).nth(0).click(); await pg.wait_for_selector('[data-a="recv"]')
    print(tag,'personal: recv first',await pg.evaluate("document.querySelector('[data-a=recv]').id+' / '+document.querySelector('[data-a=recv] .d').textContent"),'| note',await pg.locator('#recv-me-off').count()); await ov(pg,tag,'me_recv')
    await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-in_guide'); await pg.click('#p-support'); await pg.click('#serve-end'); await saved(pg)
    print(tag,'personal: login event with staff',admin("select count(*) from events where action='login.ok' and target_id='kojin' and actor_staff_id=2"),'| visit recv',admin("select reception_staff_id from visits where shop_id=1 order by started_at desc limit 1"))
    await pg.click('#logout'); await pg.wait_for_selector('#lg-id'); print(tag,'personal errors',errs); await ctx.close()
async def run_kanri(b,tag,w,h,first):
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(K); await pg.wait_for_selector('#lg-id'); await ov(pg,tag,'klogin')
    await pg.click('#demo-go'); await pg.wait_for_selector('.kpi',timeout=20000); await ov(pg,tag,'kdemo')
    print(tag,'demo: kpi',await pg.evaluate("[...document.querySelectorAll('.kpi .v')].map(e=>e.textContent).join(' / ')"),'| shops',await pg.evaluate("document.querySelector('table tbody').rows.length"),'| recent rows',await pg.evaluate("[...document.querySelectorAll('table')].pop().tBodies[0].rows.length"))
    print(tag,'demo fixes: pills',await pg.evaluate("[...document.querySelectorAll('#fixes .pill')].map(e=>e.textContent).join(' | ')"),'| first row',await pg.evaluate("(document.querySelector('#fixes tbody tr')||{innerText:'none'}).innerText.replace(/\\s+/g,' ')"))
    if await pg.locator('#fixes').count(): await pg.locator('#fixes').screenshot(path=f'/home/claude/a_{tag}_kfixes.png')
    await pg.click('[data-a="days"][data-v="30"]'); await pg.wait_for_timeout(1500); print(tag,'30 days: kpi',await pg.evaluate("[...document.querySelectorAll('.kpi .v')].map(e=>e.textContent).join(' / ')"),'| bars',await pg.locator('svg rect').count()); await ov(pg,tag,'k30')
    lv=await pg.evaluate("[...document.querySelectorAll('#prod .tabs2:not(.sm) button')].map(b=>b.textContent).join('/')"); print(tag,'prod levels',lv,'| all rows',await pg.evaluate("document.querySelector('#prod table').tBodies[0].rows.length"),'| pills',await pg.evaluate("[...document.querySelectorAll('#prod .pill')].map(e=>e.textContent).join(' | ')"))
    db=admin("select count(distinct v.id) filter (where sp.proposed_at is not null)||'/'||count(distinct v.id) filter (where sp.won_at is not null)||'/'||coalesce(sum(sp.qty) filter (where sp.won_at is not null),0) from segment_products sp join visit_segments g on g.id=sp.segment_id join visits v on v.id=g.visit_id join shops s on s.shop_id=v.shop_id where s.is_demo and sp.product_key='carrier' and (v.started_at at time zone 'Asia/Tokyo')::date > (now() at time zone 'Asia/Tokyo')::date-30")
    print(tag,'carrier all row (p/rate/w/close/visit/q/per):',await pg.evaluate("[...document.querySelector('#prod table').tBodies[0].rows[0].cells].map(c=>c.textContent).join(' , ')"),'| db p/w/q',db)
    for k in ['areas','shops','staff']:
        await pg.click('#lv-'+k); print(tag,k,'rows',await pg.evaluate("document.querySelector('#mx').tBodies[0].rows.length"),'| row1',await pg.evaluate("[...document.querySelector('#mx').tBodies[0].rows[1].cells].slice(0,4).map(c=>c.textContent).join(' , ')"),'| marks',await pg.locator('#mx td.hi').count(),await pg.locator('#mx td.lo').count(),await pg.locator('#mx td.thin').count()); await ov(pg,tag,'kp_'+k)
    for m in ['visit','prop','qty','close']:
        await pg.click('#mt-'+m); print(tag,'metric',m,await pg.evaluate("[...document.querySelector('#mx').tBodies[0].rows[0].cells].slice(0,4).map(c=>c.textContent).join(' , ')"))
    await pg.locator('#mx td.nm button').first.click(); await pg.wait_for_selector('#dt'); print(tag,'drill',await pg.text_content('#dt h3'),'| rows',await pg.evaluate("document.querySelector('#dt table').tBodies[0].rows.length")); await pg.locator('#prod').screenshot(path=f'/home/claude/a_{tag}_kprod.png'); await ov(pg,tag,'kp_drill')
    await pg.click('#lv-shops'); await pg.locator('#prod').screenshot(path=f'/home/claude/a_{tag}_kprod_shops.png'); await pg.click('#lv-all')
    print(tag,'time section: rows',await pg.evaluate("document.querySelector('#time table').tBodies[0].rows.length"),'| pills',await pg.evaluate("[...document.querySelectorAll('#time .pill')].map(e=>e.textContent).join(' | ')"),'| row1',await pg.evaluate("[...document.querySelector('#time table').tBodies[0].rows[0].cells].map(c=>c.textContent).join(' , ')")); await pg.locator('#time').screenshot(path=f'/home/claude/a_{tag}_ktime.png'); await ov(pg,tag,'ktime')
    hdb=admin("select count(*)||' / '||count(*) filter (where h.carrier='ドコモ')||' / '||count(*) filter (where h.family_lines='2台')||' / '||count(*) filter (where h.home_net='光回線がある') from visit_hearings h join visits v on v.id=h.visit_id join shops s on s.shop_id=v.shop_id where s.is_demo and (v.started_at at time zone 'Asia/Tokyo')::date > (now() at time zone 'Asia/Tokyo')::date-30")
    print(tag,'hear section: pills',await pg.evaluate("[...document.querySelectorAll('#hear .pill')].map(e=>e.textContent).join(' | ')"),'| carrier rows',await pg.evaluate("[...document.querySelectorAll('#hq-carrier .hrow')].map(e=>e.querySelector('.hl').textContent+'='+[...e.querySelectorAll('.hv b, .hv small')].map(x=>x.textContent).join('/')).join(' ; ')"),'| db n/docomo/2台/光',hdb)
    print(tag,'hear lines',await pg.evaluate("[...document.querySelectorAll('#hq-lines .hrow')].map(e=>e.querySelector('.hl').textContent+'='+[...e.querySelectorAll('.hv b, .hv small')].map(x=>x.textContent).join('/')).join(' ; ')"),'| net',await pg.evaluate("[...document.querySelectorAll('#hq-net .hrow')].map(e=>e.querySelector('.hl').textContent+'='+[...e.querySelectorAll('.hv b, .hv small')].map(x=>x.textContent).join('/')).join(' ; ')"))
    print(tag,'hear shops: rows',await pg.evaluate("document.querySelector('#hq-shops table').tBodies[0].rows.length"),'| head',await pg.evaluate("[...document.querySelector('#hq-shops table').tHead.rows[0].cells].map(c=>c.textContent).join(',')"),'| row1',await pg.evaluate("[...document.querySelector('#hq-shops table').tBodies[0].rows[0].cells].map(c=>c.textContent).join(' , ')"))
    await pg.click('#hk-net'); print(tag,'hear shops by net: head',await pg.evaluate("[...document.querySelector('#hq-shops table').tHead.rows[0].cells].map(c=>c.textContent).join(',')")); await pg.click('#hk-lines'); await pg.click('#hk-carrier')
    await pg.locator('#hear').scroll_into_view_if_needed(); await pg.locator('#hear').screenshot(path=f'/home/claude/a_{tag}_khear.png'); await ov(pg,tag,'khear')
    print(tag,'src section:',await pg.evaluate("(document.querySelector('#src .box')||{}).innerText||'none'")); print(tag,'goal section: pills',await pg.evaluate("[...document.querySelectorAll('#goal .pill')].map(e=>e.textContent).join(' | ')"),'| tables',await pg.evaluate("document.querySelectorAll('#goal table').length")); await pg.locator('#goal').screenshot(path=f'/home/claude/a_{tag}_kgoal.png'); await ov(pg,tag,'kgoal')
    print(tag,'act section: pills',await pg.evaluate("[...document.querySelectorAll('#act .pill')].map(e=>e.textContent).join(' | ')"),'| tables',await pg.evaluate("document.querySelectorAll('#act table').length"),'| staff rows',await pg.evaluate("[...document.querySelectorAll('#act table')].slice(-2)[0].tBodies[0].rows.length"),'| miss',await pg.evaluate("(document.getElementById('act-miss')||{}).textContent||'none'"),'| slack',await pg.evaluate("(document.getElementById('act-slack')||{}).textContent||'none'")); await pg.locator('#act').screenshot(path=f'/home/claude/a_{tag}_kact.png'); await ov(pg,tag,'kact')
    await pg.select_option('#shop-sel',index=2); await pg.wait_for_timeout(1500); print(tag,'one shop: shop table shown',await pg.evaluate("[...document.querySelectorAll('h2')].some(h=>h.textContent==='店舗別')"),'| kpi',await pg.evaluate("document.querySelector('.kpi .v').textContent"))
    await pg.screenshot(path=f'/home/claude/a_{tag}_kfull.png',full_page=True)
    await pg.click('[data-a="logout"]'); await pg.wait_for_selector('#lg-id')
    await pg.fill('#lg-id','shiken'); await pg.fill('#lg-pw','local-test-pass-1'); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-err'); print(tag,'table id on kanri ->',(await pg.text_content('#lg-err'))[:24])
    await pg.fill('#lg-id','shiken-tencho'); await pg.fill('#lg-pw','x'); await pg.click('#lg-go')
    await pg.wait_for_selector('#lg-new, #lg-err')
    if await pg.locator('#lg-new').count():
        await pg.fill('#lg-new','local-test-pass-2'); await pg.fill('#lg-new2','local-test-pass-2'); await pg.click('#lg-go')
    else:
        await pg.fill('#lg-pw','local-test-pass-2'); await pg.click('#lg-go')
    await pg.wait_for_selector('.kpi',timeout=20000); await pg.click('[data-a="days"][data-v="1"]'); await pg.wait_for_timeout(1500)
    print(tag,'manager: kpi',await pg.evaluate("[...document.querySelectorAll('.kpi .v')].map(e=>e.textContent).join(' / ')"),'| shop table',await pg.evaluate("[...document.querySelectorAll('h2')].some(h=>h.textContent==='店舗別')"),'| recent',await pg.evaluate("[...document.querySelectorAll('table')].pop().tBodies[0].rows[0].cells[3].textContent"),'| band',await pg.evaluate("document.querySelector('.band span').textContent"))
    print(tag,'manager prod levels',await pg.evaluate("[...document.querySelectorAll('#prod .tabs2:not(.sm) button')].map(b=>b.textContent).join('/')")); await pg.click('#lv-staff'); print(tag,'manager staff rows',await pg.evaluate("document.querySelector('#mx').tBodies[0].rows.length"))
    print(tag,'manager ids: pills',await pg.evaluate("[...document.querySelectorAll('#ids .pill')].map(e=>e.textContent).join(' | ')"),'| rows',await pg.evaluate("[...document.querySelectorAll('#ids tbody tr')].map(r=>r.innerText.replace(/\\s+/g,' ')).join(' ; ')"))
    await pg.locator('#ids').scroll_into_view_if_needed(); await pg.locator('#ids').screenshot(path=f'/home/claude/a_{tag}_kids.png')
    # 責任者のIDを2店で持つ人（どちらのIDでも2店を見られる）と、全店用の個人ごとのID
    async def klogin(i,pw):
        await pg.click('[data-a="logout"]'); await pg.wait_for_selector('#lg-id'); await pg.fill('#lg-id',i); await pg.fill('#lg-pw',pw); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-new, .kpi',timeout=20000)
        if await pg.locator('#lg-new').count(): await pg.fill('#lg-new',pw); await pg.fill('#lg-new2',pw); await pg.click('#lg-go'); await pg.wait_for_selector('.kpi',timeout=20000)
        await pg.wait_for_timeout(800)
    idrows="[...document.querySelectorAll('#ids tbody tr')].map(r=>r.innerText.replace(/\\s+/g,' ')).join(' ; ')"
    await klogin('kojin-m2','local-test-pass-4')
    print(tag,'multi manager (id of shop 2): shop options',await pg.evaluate("[...document.querySelectorAll('#shop-sel option')].map(o=>o.textContent).join('/')"),'| levels',await pg.evaluate("[...document.querySelectorAll('#prod .tabs2:not(.sm) button')].map(b=>b.textContent).join('/')"),'| shop table',await pg.evaluate("[...document.querySelectorAll('h2')].some(h=>h.textContent==='店舗別')"),'| ids',await pg.evaluate(idrows))
    await ov(pg,tag,'kmulti'); await pg.select_option('#shop-sel',label='試験店2'); await pg.wait_for_timeout(1500)
    print(tag,'multi manager, shop 2 only: kpi',await pg.evaluate("document.querySelector('.kpi .v').textContent"),'| levels',await pg.evaluate("[...document.querySelectorAll('#prod .tabs2:not(.sm) button')].map(b=>b.textContent).join('/')"),'| ids',await pg.evaluate(idrows))
    await klogin('kojin-hq','local-test-pass-5')
    print(tag,'personal hq: shop options',await pg.evaluate("[...document.querySelectorAll('#shop-sel option')].map(o=>o.textContent).join('/')"),'| ids',await pg.evaluate(idrows))
    await ov(pg,tag,'kmgr'); print(tag,'kanri errors',errs); await ctx.close()
async def run_backbug(b,tag,w,h):
    # 2026-12-03 和歌山店：成約→顧客登録完了→「1つ前に戻る」で接客の前まで戻す→読み直し→「成約なしで終了」が卓に戻ってくる不具合
    pg,errs=await newpage(b,w,h)
    VS="select coalesce(phase||'/'||coalesce(result,'null')||'/won_at='||(won_at is not null)||'/procs='||(select count(*) from visit_procedures p where p.visit_id=v.id)||'/ended='||(ended_at is not null),'none') from visits v where v.shop_id=9000 and v.started_at > now() - interval '5 minutes' order by started_at desc limit 1"
    if await pg.locator('[id^="in-"]').count():
        await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','1'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    await tiles(pg).nth(0).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await hear(pg,'50代'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click()
    await pg.click('#p-net'); await pg.click('#w-carrier'); await pg.click('#serve-won'); await pg.click('#ho-no'); await pg.locator('[data-a="procwho"]').first.click(); await saved(pg)
    await pg.click('#setup-sim-1'); await pg.click('#setup-dev-1'); await pg.click('[data-a="tend"][data-v="setup"]'); await saved(pg); print(tag,'won + setup done: db',admin(VS))
    n=0
    while await pg.locator('#go-back').count() and n<8:
        await pg.click('#go-back'); n+=1
        if await pg.locator('#dlg-yes').count(): await pg.click('#dlg-no'); await gone(pg); break
        if await pg.locator('[data-a="pick"]').count() and await pg.evaluate("V()&&V().phase==='ready'"): break
    await saved(pg); print(tag,'back x',n,'-> screen',await pg.text_content('#tb-t'),'| phase',await pg.evaluate("V()&&V().phase"),'| db',admin(VS))
    await pg.reload(); await pg.wait_for_selector('#add-table',timeout=15000); await pg.wait_for_timeout(800)
    print(tag,'after reload: result on screen',await pg.evaluate("(S.tables.find(t=>t.v)||{v:{}}).v.result"),'| setup',await pg.evaluate("JSON.stringify((S.tables.find(t=>t.v)||{v:{}}).v.setup)"))
    await pg.locator('button.tile.busy, button.tile:not(.addt)').first.click()
    if await pg.locator('[data-a="pick"]').count(): await pg.locator('[data-a="pick"]').first.click()
    await pg.click('#serve-end'); await saved(pg); await pg.wait_for_timeout(1500)
    print(tag,'end without win -> screen',await pg.text_content('#tb-t'),'| dialog',await pg.locator('#modal .dlg').count(),'| db',admin(VS),'| open visits',admin("select count(*) from visits where shop_id=9000 and ended_at is null"))
    # 断られた保存は、黙って戻さずに理由を出す
    msg=await pg.evaluate("""(async()=>{await new Promise(r=>setTimeout(r,300)); const t=S.tables.find(x=>!x.v); const id=uuid();
      rpcQ('app_save_visit',{p_visit:{id,tid:t.id,recv:S.staff.find(s=>s.inAt&&!s.outAt).id,type:'out',at:now(),phase:'after',result:'won',segs:[],setup:{},move:{}}},'v:'+id);
      for(let i=0;i<40&&!document.getElementById('dlg-err');i++) await new Promise(r=>setTimeout(r,150));
      const e=document.getElementById('dlg-err'); return (document.getElementById('dlg-t')||{}).textContent+' | '+(e?e.textContent:'none')})()""")
    print(tag,'refused save ->',msg[:90]); await pg.click('#dlg-no'); await gone(pg)
    admin("delete from events where target_id in (select id::text from visits where shop_id=9000 and ended_at is null and phase='after' and result='won' and not exists (select 1 from visit_segments g where g.visit_id=visits.id))")
    print(tag,'page errors',errs[:3])
async def run_handover(b,w,h):
    # 2026-12-03 端末をまたぐ引き継ぎ：端末Aで成約→顧客登録中、端末Bで担当を代わって続ける
    pa,ea=await newpage(b,w,h); pb,eb=await newpage(b,w,h)
    async def clockin(pg,n):
        for i in range(n):
            if not await pg.locator('[id^="in-"]').count(): break
            await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','1'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    await clockin(pa,2)
    tid=await pa.evaluate("S.tables.find(t=>!t.v&&!t.auto).id")
    await pa.click(f'#table-{tid}'); await pa.locator('[data-a="recv"]').first.click(); await pa.click('#type-out'); await hear(pa,'40代'); await pa.click('#sh-done'); await pa.locator('[data-a="pick"]').first.click()
    await pa.click('#w-carrier'); await pa.click('#serve-won'); await pa.click('#ho-no'); await pa.locator('[data-a="procwho"]').first.click(); await saved(pa)
    VS=f"select v.rev||'/'||v.phase||'/setup_by=s'||coalesce(p.staff_id::text,'-')||'/handover_ev='||(select count(*) from events e where e.action='procedure.handover' and e.target_id=v.id::text||':setup')||'/conflict_ev='||(select count(*) from events e where e.action='visit.conflict' and e.target_id=v.id::text) from visits v left join visit_procedures p on p.visit_id=v.id and p.kind='setup' where v.table_id='{tid}' and v.ended_at is null"
    print('A: setup running on A -> screen',await pa.text_content('#tb-t'),'| by',await pa.text_content('#setup-by'),'| db',admin(VS))
    await pb.wait_for_timeout(5600); await pb.evaluate("poll()"); await pb.wait_for_timeout(500)
    print('B: tile mark',await pb.locator(f'#table-{tid} .od').count(),'| text',(await pb.locator(f'#table-{tid}').text_content()).strip()[-12:])
    await pb.click(f'#table-{tid}'); print('B: tap -> screen',await pb.text_content('#tb-t'),'| info',(await pb.text_content('#tk-info')).replace('\n',' ')[:60],'| buttons',await pb.locator('#tk-go').count(),await pb.locator('#tk-chg').count(),(await pb.text_content('#tk-chg')).strip())
    await pb.screenshot(path=f'/home/claude/h_{w}_takeover.png')
    r=await pb.evaluate("(()=>{const e=document.documentElement; return e.scrollWidth>e.clientWidth+1})()"); print('B: takeover overflow',r)
    await pb.click('#tk-chg'); print('B: change -> screen',await pb.text_content('#tb-t'),'|',(await pb.text_content('#pw-note'))[:40],'| choices',await pb.locator('[data-a="procwho"]').count())
    await pb.screenshot(path=f'/home/claude/h_{w}_swap.png')
    first=await pb.evaluate("V().setup.by"); other=await pb.evaluate("onDuty().map(s=>s.id).find(i=>i!==V().setup.by)")
    await pb.click(f'#pw-{other}'); await saved(pb); print('B: swapped -> screen',await pb.text_content('#tb-t'),'| by',await pb.text_content('#setup-by'),'| db',admin(VS),'| from',first,'to',other)
    await pa.wait_for_timeout(5600); await pa.evaluate("poll()"); await pa.wait_for_timeout(600)
    print('A: followed -> screen',await pa.text_content('#tb-t'),'| note',(await pa.text_content('#sync-note')) if await pa.locator('#sync-note').count() else 'none','| by',await pa.text_content('#setup-by'))
    # A が古い版のまま保存 → 断られて最新に戻る
    await pa.evaluate("(()=>{const v=V(); v.rev=0; v.setup.by='"+first+"'; pushVisit(v)})()"); await pa.wait_for_selector('#dlg-err',timeout=10000)
    print('A: stale save ->',await pa.text_content('#dlg-t'),'|',(await pa.text_content('#dlg-err'))[:30],'| db',admin(VS),'| screen by',await pa.text_content('#setup-by')); await pa.click('#dlg-no'); await gone(pa)
    # B で手続きを終えて卓を空ける → A は卓の一覧へ
    await pb.click('#setup-sim-1'); await pb.click('#setup-dev-1'); await saved(pb); await pb.click('#setup-end'); await pb.click('#move-none'); await saved(pb); print('B: procedures done -> screen',await pb.text_content('#tb-t'))
    await pb.click('#sv-skip'); await pb.click('#thanks-back'); await saved(pb)
    await pa.wait_for_timeout(5600); await pa.evaluate("poll()"); await pa.wait_for_timeout(600)
    print('B: closed -> screen',await pb.text_content('#tb-t'),'| A ->',await pa.text_content('#tb-t'),'| A note',(await pa.text_content('#sync-note')) if await pa.locator('#sync-note').count() else 'none','| open',admin(f"select count(*) from visits where table_id='{tid}' and ended_at is null"))
    print('page errors',ea[:3],eb[:3])
async def run_hq(b,tag,w,h):
    # 全店用の個人ごとのID：稼働する店舗を選んで卓の画面を使う（2026-12-06）
    admin("insert into staff_shops(staff_id,shop_id) values (1,1),(1,2) on conflict do nothing; update devices set revoked_at=now() where role='hq' and revoked_at is null; delete from attendance where staff_id=1 and work_date=(now() at time zone 'Asia/Tokyo')::date")
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    DV="select coalesce(shop_id::text,'null')||'/'||role from devices where role='hq' and revoked_at is null order by registered_at desc limit 1"
    async def login(i,pw):
        await pg.wait_for_selector('#lg-id'); await pg.fill('#lg-id',i); await pg.fill('#lg-pw',pw); await pg.click('#lg-go'); await pg.wait_for_selector('#lg-new, [id^="work-"], .kpi',timeout=20000)
        if await pg.locator('#lg-new').count(): await pg.fill('#lg-new',pw); await pg.fill('#lg-new2',pw); await pg.click('#lg-go'); await pg.wait_for_selector('[id^="work-"], .kpi',timeout=20000)
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(P); await login('kojin-hq','local-test-pass-5')
    await pg.wait_for_selector('#work-note'); print(tag,'hq login -> title',await pg.text_content('#tb-t'),'| shops',await pg.evaluate("[...document.querySelectorAll('[data-a=workshop]')].map(e=>e.innerText.replace(/\\s+/g,' ')).join(' / ')"),'| note',(await pg.text_content('#work-note'))[:24],'| tabs shown',await pg.locator('nav.tabs').is_visible(),'| db',admin(DV)); await ov(pg,tag,'hqpick'); await pg.screenshot(path=f'/home/claude/a_{tag}_hqpick.png')
    await pg.click('#work-2'); await pg.wait_for_selector('#add-table',timeout=15000); await saved(pg)
    print(tag,'picked shop 2 -> who',await pg.text_content('#who'),'| buttons',await pg.evaluate("[...document.querySelectorAll('#bar-btns>*')].map(e=>e.textContent).join('/')"),'| staff',await pg.evaluate("S.staff.map(x=>x.name).join(',')"),'| me',await pg.evaluate("S.me"),'| db',admin(DV),'| event',admin("select action||' '||(after->>'shop_id')||' by '||actor_staff_id from events where action='device.work_shop' order by id desc limit 1"))
    await pg.click('#in-s1'); await pg.fill('#gs-go','3'); await pg.fill('#gs-gm','2'); await pg.click('#gs-save'); await saved(pg)
    print(tag,'clock in at shop 2 -> attendance',admin("select string_agg(shop_id::text,',') from attendance where staff_id=1 and work_date=(now() at time zone 'Asia/Tokyo')::date")); await ov(pg,tag,'hqfloor'); await pg.screenshot(path=f'/home/claude/a_{tag}_hqfloor.png')
    await pg.click('#to-kanri'); await pg.wait_for_selector('.kpi',timeout=20000); print(tag,'to kanri -> url',pg.url.rsplit('/',1)[1],'| shop options',await pg.evaluate("document.querySelectorAll('#shop-sel option').length"))
    await pg.click('text=卓の画面へ'); await pg.wait_for_selector('#add-table',timeout=15000); print(tag,'kanri -> 卓の画面へ: url',pg.url.rsplit('/',1)[1],'| who',(await pg.text_content('#who'))[:12],'| title',await pg.text_content('#tb-t'))
    await pg.reload(); await pg.wait_for_selector('#add-table',timeout=15000); print(tag,'reload keeps floor: who',(await pg.text_content('#who'))[:12])
    await pg.click('#work-change'); await pg.wait_for_selector('#work-note'); print(tag,'change -> warn',await pg.evaluate("(document.getElementById('work-was')||{}).textContent||'none'"),'| current mark',await pg.evaluate("document.querySelector('.pickc.keep .d').textContent"),'| db',admin(DV)); await pg.screenshot(path=f'/home/claude/a_{tag}_hqchange.png')
    await pg.click('#work-1'); await pg.wait_for_selector('#add-table',timeout=15000); await saved(pg); print(tag,'switched to shop 1 -> who',(await pg.text_content('#who'))[:10],'| db',admin(DV),'| open in-button for me',await pg.locator('#in-s1').count())
    # データベース側の検査：登録のない店舗・全店用以外の端末は断る
    CK="""async (sh)=>{try{const r=await call('app_work_shop',{p_device:DEV.device,p_secret:DEV.secret,p_shop:sh}); return 'ok current='+r.current;}catch(e){return String(e.body).includes('forbidden')?'forbidden':'error '+String(e.body).slice(0,60);}}"""
    print(tag,'server: shop 9000 ->',await pg.evaluate(CK,9000),'| shop 3 ->',await pg.evaluate(CK,3),'| db',admin(DV))
    admin("delete from staff_shops where staff_id=1 and shop_id=1"); print(tag,'removed from shop 1 -> read',await pg.evaluate(CK,None),'| db',admin(DV)); admin("insert into staff_shops(staff_id,shop_id) values (1,1) on conflict do nothing")
    await pg.reload(); await pg.wait_for_selector('#work-note'); print(tag,'after removal + reload -> picker, current',await pg.locator('.pickc.keep').count())
    await pg.click('#work-logout'); await pg.wait_for_selector('#lg-id'); print(tag,'logout from picker -> login screen | live hq devices',admin("select count(*) from devices where role='hq' and revoked_at is null"))
    # 閲覧用の全店ID（個人に紐づかない全店用のID・2026-12-09）：ログイン→管理画面、「卓の画面へ」→見る店舗を選ぶ→卓の画面は見るだけ
    admin("select public.app__demo_seed(9000,true); insert into tables(id,shop_id,name) select gen_random_uuid(),1,'卓1' where not exists (select 1 from tables where shop_id=1 and removed_at is null)")
    await login('shiken-honbu','local-test-pass-6'); await pg.wait_for_selector('#work-note',timeout=20000); print(tag,'viewer: login on 卓の画面 -> title',await pg.text_content('#tb-t'))
    await pg.click('#work-kanri'); await pg.wait_for_selector('.kpi',timeout=20000); print(tag,'viewer: 管理画面へ -> url',pg.url.rsplit('/',1)[1],'| shop options',await pg.evaluate("[...document.querySelectorAll('#shop-sel option')].map(o=>o.textContent).join('/')"),'| ids section',await pg.locator('#ids').count())
    await pg.click('text=卓の画面へ'); await pg.wait_for_selector('#work-note',timeout=15000)
    print(tag,'viewer: 卓の画面へ -> title',await pg.text_content('#tb-t'),'| shops',await pg.evaluate("[...document.querySelectorAll('[data-a=workshop]')].map(e=>e.innerText.replace(/\\s+/g,' ')).join(' / ')"),'|',(await pg.text_content('#work-note'))[:30])
    await pg.screenshot(path=f'/home/claude/a_{tag}_viewpick.png')
    await pg.click('#work-1'); await pg.wait_for_selector('.tile',timeout=15000); await pg.wait_for_timeout(800)
    print(tag,'viewer floor: who',await pg.text_content('#who'),'| title',await pg.text_content('#tb-t'),'| band',await pg.evaluate("document.querySelector('.band strong').textContent"),'| tiles as buttons',await pg.locator('button.tile').count(),'| tiles',await pg.locator('.tile').count(),'| visible buttons in app',await pg.evaluate("[...document.querySelectorAll('#app button')].filter(b=>b.offsetParent).length"),'| bar',await pg.evaluate("[...document.querySelectorAll('#bar-btns>*')].map(e=>e.textContent).join('/')"))
    await ov(pg,tag,'viewfloor'); await pg.screenshot(path=f'/home/claude/a_{tag}_viewfloor.png')
    await pg.click('#role-mgr'); await pg.wait_for_timeout(400); print(tag,'viewer 店長 tab -> title',await pg.text_content('#tb-t'))
    await pg.click('#role-staff'); await pg.wait_for_timeout(300)
    W="""async (fn)=>{try{await call(fn,fn==='app_table'?{p_device:DEV.device,p_secret:DEV.secret,p_op:'add',p_id:uuid()}:{p_device:DEV.device,p_secret:DEV.secret,p_visit:{id:uuid()}}); return 'ok(!)';}catch(e){return String(e.body).includes('view_only')?'view_only':'error '+String(e.body).slice(0,60);}}"""
    print(tag,'viewer server writes: table',await pg.evaluate(W,'app_table'),'| visit',await pg.evaluate(W,'app_save_visit'),'| tables in db',admin("select count(*) from tables where shop_id=1 and removed_at is null"))
    await pg.evaluate("document.querySelector('.tile').setAttribute('data-a','table'); document.querySelector('.tile').click()"); await pg.wait_for_timeout(300)
    print(tag,'viewer forced click -> screen',await pg.text_content('#tb-t'),'| note',(await pg.text_content('#sync-note')) if await pg.locator('#sync-note').count() else 'none')
    await pg.click('#work-change'); await pg.wait_for_selector('#work-note'); print(tag,'viewer change -> title',await pg.text_content('#tb-t'))
    await pg.click('#work-2'); await pg.wait_for_function("(document.getElementById('who')||{}).textContent.includes('試験店2')",timeout=15000); print(tag,'viewer switched -> who',(await pg.text_content('#who'))[:20])
    await pg.click('[data-a="logout"]'); await pg.wait_for_selector('#lg-id')
    print(tag,'hq errors',errs,'| rpc errors',[e for e in CALLS['err'] if 'work_shop' in e[0]][-3:]); await ctx.close()
async def run_checks(b,tag,w,h):
    # 2026-12-14 工程ごとの確認事項（70歳以上）・成約時の引き継ぎ・手続きの内容
    pg,errs=await newpage(b,w,h)
    async def shot(n): await pg.screenshot(path=f'/home/claude/c_{tag}_{n}.png',full_page=True)
    for i in range(2):
        if not await pg.locator('[id^="in-"]').count(): break
        await pg.locator('[id^="in-"]').first.click(); await pg.fill('#gs-go','1'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    tid=await pg.evaluate("S.tables.find(t=>!t.v&&!t.auto).id")
    VS=f"select v.phase||'/'||coalesce(v.result,'-')||' | chk='||coalesce(v.checks::text,'null')||' | ho='||coalesce(v.handover::text,'null')||' | items='||coalesce((select string_agg(p.kind||':'||coalesce(p.items::text,'null'),' ' order by p.kind) from visit_procedures p where p.visit_id=v.id),'none') from visits v where v.table_id='{tid}' order by v.started_at desc limit 1"
    await pg.click(f'#table-{tid}'); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-in'); await pg.click('#mode-staff'); await hear(pg,'75〜79歳'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click()
    first=await pg.evaluate("seg(V()).sid")
    await pg.click('#w-carrier'); await pg.click('#serve-won'); await saved(pg)
    print(tag,'won -> screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.box h2'),'| buttons',await pg.locator('#ho-yes').count(),await pg.locator('#ho-no').count()); await shot('1_hochg'); await ov(pg,tag,'hochg')
    await pg.click('#ho-yes'); print(tag,'handover form: next disabled',await pg.is_disabled('#ho-next'),'|',await pg.text_content('#ho-left'))
    for x in ['#ho-cb-dev','#ho-cp-intro','#ho-dc-net','#ho-dc-card','#ho-fee-y','#ho-rno-n','#ho-note-y']: await pg.click(x)
    print(tag,'handover form filled: next',await pg.text_content('#ho-next'),'| disabled',await pg.is_disabled('#ho-next')); await shot('2_ho'); await ov(pg,tag,'ho')
    await pg.click('#ho-next'); print(tag,'note screen ->',await pg.text_content('#tb-t'),'| warn',await pg.text_content('#ho-warn'))
    await pg.click('#ho-save'); print(tag,'empty note ->',await pg.text_content('#ho-err'))
    await pg.fill('#ho-txt','端末は後日お渡し。ケースの色は黒で確定済み'); await shot('3_honote'); await ov(pg,tag,'honote')
    await pg.click('#ho-save'); print(tag,'note saved -> screen',await pg.text_content('#tb-t'),'|',await pg.text_content('.sec h2'))
    other=await pg.evaluate("onDuty().map(s=>s.id).find(i=>i!==seg(V()).sid)")
    await pg.click(f'#pick-{other}'); await saved(pg); print(tag,'picked new staff -> screen',await pg.text_content('#tb-t'),'| db',admin(VS))
    await pg.locator('[data-a="procwho"]').first.click(); await saved(pg)
    print(tag,'setup started (70+): screen',await pg.text_content('#tb-t'),'| fam alert',await pg.locator('#fam-box').count(),'| end disabled',await pg.is_disabled('#setup-end'),'| why',await pg.text_content('#setup-why'))
    print(tag,'handover box',(await pg.text_content('#ho-box')).replace('\n',' ')[:160])
    await shot('4_after_fam'); await ov(pg,tag,'after_fam')
    print(tag,'tile label (home)',await pg.evaluate(f"tableState(S.tables.find(t=>t.id==='{tid}')).l"),'| alerts',await pg.evaluate("alerts().filter(a=>a.t.includes('70歳以上')).map(a=>a.t).join(' / ')"))
    await pg.click('#role-mgr'); await pg.wait_for_timeout(300); print(tag,'manager: 70 table',(await pg.text_content('#mgr-70')).replace('\n',' ')[:140]); await shot('5_mgr'); await pg.click('#role-staff'); await pg.wait_for_timeout(300); print(tag,'back to staff -> screen',await pg.text_content('#tb-t'))
    await pg.click('#go-home'); print(tag,'home counter',(await pg.text_content('#cnt-70')).strip(),'| tile',(await pg.locator(f'#table-{tid} .hd').text_content()).strip()); await shot('6_home'); await pg.click(f'#table-{tid}')
    await pg.click('#fam-done'); await saved(pg); print(tag,'fam done:',await pg.text_content('#fam-ok'),'| end disabled',await pg.is_disabled('#setup-end'),'| why',await pg.text_content('#setup-why'))
    await pg.click('#setup-sim-2'); print(tag,'sim chosen: why',await pg.text_content('#setup-why')); await pg.click('#setup-dev-6'); await saved(pg)
    print(tag,'items chosen: end disabled',await pg.is_disabled('#setup-end'),'| why shown',await pg.locator('#setup-why').count()); await shot('7_setup_items')
    await pg.click('#setup-end'); await saved(pg)
    print(tag,'setup done: fc box',await pg.locator('#fc-box').count(),'| move start disabled',await pg.is_disabled('#move-start'),'| move-none disabled',await pg.is_disabled('#move-none'),'| why',await pg.text_content('#move-why')); await shot('8_fc'); await ov(pg,tag,'fc')
    await pg.click('#fc-ym'); await saved(pg); print(tag,'fc ym: sign button',await pg.locator('#fc-sign').count()); await shot('9_fc_sign')
    await pg.click('#fc-sign'); await saved(pg); print(tag,'fc signed:',await pg.text_content('#fc-ok'),'| move start disabled',await pg.is_disabled('#move-start'),'| alerts 70',await pg.evaluate("alerts().filter(a=>a.t.includes('70歳以上')).length"))
    await pg.click('#move-start'); await pg.locator('[data-a="procwho"]').first.click(); await saved(pg)
    print(tag,'move started: end disabled',await pg.is_disabled('#move-end'),'| why',await pg.text_content('#move-why'))
    await pg.click('#move-data-y'); await pg.click('#move-card'); await pg.click('#move-sup'); await pg.click('#move-cp'); await pg.click('#move-cp'); await saved(pg)
    print(tag,'move items: end disabled',await pg.is_disabled('#move-end'),'| db',admin(VS)); await shot('10_move_items'); await ov(pg,tag,'move_items')
    await pg.click('#move-end'); await saved(pg); print(tag,'move done -> screen',await pg.text_content('#tb-t'))
    await pg.click('#sv-skip'); await pg.click('#thanks-back'); await saved(pg); print(tag,'closed: db',admin(VS))
    # 担当者が変わらない場合・Y!mobile以外
    t2=await pg.evaluate("S.tables.find(t=>!t.v&&!t.auto).id")
    await pg.click(f'#table-{t2}'); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await hear(pg,'85歳以上'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click()
    await pg.click('#w-carrier'); await pg.click('#serve-won'); await pg.click('#ho-no'); print(tag,'no change -> screen',await pg.text_content('#tb-t'),'| same staff',await pg.evaluate("V().segs.slice(-1)[0].sid===V().segs[0].sid"),'| ho',await pg.evaluate("JSON.stringify(V().ho)"))
    await pg.locator('[data-a="procwho"]').first.click(); await pg.click('#fam-done'); await pg.click('#setup-sim-1'); await pg.click('#setup-dev-0'); await pg.click('#setup-end'); await saved(pg)
    await pg.click('#fc-notym'); await saved(pg); print(tag,'not YM:',await pg.text_content('#fc-ok'),'| move start disabled',await pg.is_disabled('#move-start'))
    await pg.click('#move-none'); await pg.click('#sv-skip'); await pg.click('#thanks-back'); await saved(pg)
    # 管理画面の集計
    R=admin("select json_build_object('senior',(public.app__check_report(array[9000],(now() at time zone 'Asia/Tokyo')::date,(now() at time zone 'Asia/Tokyo')::date))->'senior','handover',(public.app__check_report(array[9000],(now() at time zone 'Asia/Tokyo')::date,(now() at time zone 'Asia/Tokyo')::date))->'handover')")
    print(tag,'report today (demo shop):',R)
    print(tag,'errors',errs[:3])
async def run_fix(b,tag,w,h):
    # 記録の修正は店長・巡回だけ（手元の使い捨てデータベース。試験店1、kojin＝修正できないスタッフ、kojin-m1＝修正できる人）
    admin("update staff set can_fix=(staff_id=1); update accounts set pass_hash=extensions.crypt('local-test-pass-3',extensions.gen_salt('bf')),failed=0,locked_until=null where login_id in ('kojin','kojin-m1'); delete from fix_approvals; update visits set ended_at=now(), phase='closed' where shop_id=1 and ended_at is null")
    ctx=await b.new_context(viewport={'width':w,'height':h}); pg=await ctx.new_page(); errs=[]
    pg.on('pageerror',lambda e:errs.append(str(e)))
    await pg.route('**/rest/v1/rpc/*',handler); await pg.goto(P); await pg.wait_for_selector('#lg-id')
    await pg.fill('#lg-id','kojin'); await pg.fill('#lg-pw','local-test-pass-3'); await pg.click('#lg-go'); await pg.wait_for_selector('#add-table',timeout=15000)
    print(tag,'fix state',await pg.evaluate("JSON.stringify(S.fix)"))
    if await tiles(pg).count()==0: await pg.click('#add-table'); await saved(pg)
    for sid in ['s1','s2']:
        if await pg.locator('#in-'+sid).count(): await pg.click('#in-'+sid); await pg.fill('#gs-go','1'); await pg.fill('#gs-gm','1'); await pg.click('#gs-save'); await saved(pg)
    # ③受付の取り消し → 確認の画面
    await tiles(pg).nth(0).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await saved(pg)
    await pg.click('#go-back')
    if await pg.locator('#dlg-yes').count(): await pg.click('#dlg-yes')
    await pg.wait_for_selector('#fa-id'); print(tag,'void -> dialog:',await pg.text_content('#dlg-t')); await ov(pg,tag,'fixauth')
    await pg.fill('#fa-id','kojin'); await pg.fill('#fa-pw','local-test-pass-3'); await pg.click('#fa-ok'); await pg.wait_for_selector('#fa-err'); print(tag,'staff id ->',await pg.text_content('#fa-err'))
    await pg.fill('#fa-id','kojin-m1'); await pg.fill('#fa-pw','wrong-pass-x'); await pg.click('#fa-ok'); await pg.wait_for_function("document.getElementById('fa-err')&&document.getElementById('fa-err').textContent.includes('違います')"); print(tag,'wrong pw ->',await pg.text_content('#fa-err'))
    await pg.fill('#fa-id','kojin-m1'); await pg.fill('#fa-pw','local-test-pass-3'); await pg.click('#fa-ok'); await gone(pg); await saved(pg)
    print(tag,'approved: bar',await pg.locator('#fix-end').count(),await pg.text_content('#fix-end') if await pg.locator('#fix-end').count() else '','| open visits shop1',admin("select count(*) from visits where shop_id=1 and ended_at is null"),'| void event approver',admin("select after->>'approved_by' from events where action='visit.void' order by id desc limit 1"),admin("select before->>'approved_by' from events where action='visit.void' order by id desc limit 1"))
    await pg.click('#fix-end'); await pg.wait_for_timeout(800); print(tag,'ended approval: bar',await pg.locator('#fix-end').count(),'| rows',admin("select count(*) from fix_approvals"))
    # ②出勤の取り消し → 確認なしでは止まる。サーバーも断る
    if await pg.locator('#go-home').count(): await pg.click('#go-home')
    r=await pg.evaluate("call('app_undo',{p_device:DEV.device,p_secret:DEV.secret,p_kind:'clock_in',p_id:'s2'}).then(r=>JSON.stringify(r).slice(0,60))")
    print(tag,'server undo without approval ->',r)
    if await pg.locator('#un-s2').count():
        await pg.click('#un-s2'); await pg.click('#dlg-yes'); await pg.wait_for_selector('#fa-id'); print(tag,'undo -> dialog',await pg.text_content('#dlg-sub'))
        await pg.click('#dlg-no'); await gone(pg)
    # ④成約の取り消し・①完了時刻の修正：サーバーが断ること（古い画面からの保存）
    await tiles(pg).nth(0).click(); await pg.locator('[data-a="recv"]').first.click(); await pg.click('#type-out'); await hear(pg,'50代'); await pg.click('#sh-done'); await pg.locator('[data-a="pick"]').first.click()
    await pg.click('#w-carrier'); await pg.click('#serve-won'); await pg.click('#ho-no'); await pg.locator('[data-a="procwho"]').first.click(); await saved(pg)
    n=0
    while await pg.locator('#go-back').count() and not await pg.locator('#fa-id').count() and n<6:
        await pg.click('#go-back'); n+=1; await pg.wait_for_timeout(250)
    print(tag,'back x',n,'past won -> dialog',await pg.locator('#fa-id').count(),'| result still',await pg.evaluate("V()&&V().result"),'| db',admin("select result from visits where shop_id=1 and ended_at is null"))
    await pg.click('#dlg-no'); await gone(pg)
    if await pg.locator('#go-home').count(): await pg.click('#go-home')
    await pg.click('#table-'+await pg.evaluate("S.tables.find(t=>t.v).id")); await pg.wait_for_timeout(300)
    if await pg.locator('#ho-no').count(): await pg.click('#ho-no')
    if await pg.locator('[data-a="procwho"]').count(): await pg.locator('[data-a="procwho"]').first.click(); await saved(pg)
    print(tag,'reopened ->',await pg.text_content('#tb-t'),'| setup',await pg.evaluate("JSON.stringify(V().setup)"),'| acts',await pg.evaluate("[...new Set([...document.querySelectorAll('#app [data-a]')].map(e=>e.dataset.a+'#'+e.id))].slice(0,12).join(' ')"))
    await pg.click('#setup-sim-1'); await pg.click('#setup-dev-0')
    await pg.click('#setup-late'); await pg.fill('#pf-time',await pg.evaluate("hm(now())")); await pg.locator('[data-a="pfby"]').first.click(); await pg.click('#pf-save'); await pg.wait_for_selector('#fa-id'); print(tag,'time fix -> dialog',await pg.text_content('#dlg-t'))
    await pg.fill('#fa-id','kojin-m1'); await pg.fill('#fa-pw','local-test-pass-3'); await pg.click('#fa-ok'); await gone(pg); await saved(pg)
    print(tag,'fixed after approval: count',admin("select p.ended_at is not null, p.fix_count from visit_procedures p join visits v on v.id=p.visit_id where v.shop_id=1 and p.kind='setup' order by v.started_at desc limit 1"),'| approver',admin("select after->>'approved_by' from events where action='procedure.end_fix' order by id desc limit 1"))
    # 成約の取り消し：確認なしの保存はデータベースが断る／確認ありなら通る
    await pg.evaluate("fixEnd()"); await pg.wait_for_timeout(500)
    msg=await pg.evaluate("""(async()=>{const v=JSON.parse(JSON.stringify(V())); v.phase='serving'; v.result=null; v.setup={}; v.move={}; pushVisit(v);
      for(let i=0;i<40&&!document.getElementById('dlg-err');i++) await new Promise(r=>setTimeout(r,150)); const e=document.getElementById('dlg-err'); return e?e.textContent:'none'})()""")
    print(tag,'unwon without approval ->',msg[:40],'| db',admin("select coalesce(result,'null') from visits where shop_id=1 and ended_at is null"))
    await pg.click('#dlg-no'); await gone(pg)
    ok=await pg.evaluate("call('app_fix_auth',{p_device:DEV.device,p_secret:DEV.secret,p_id:'kojin-m1',p_password:'local-test-pass-3'}).then(r=>r.ok)")
    await pg.evaluate("(()=>{const v=JSON.parse(JSON.stringify(V())); v.phase='serving'; v.result=null; v.setup={}; v.move={}; pushVisit(v);})()"); await saved(pg)
    print(tag,'unwon with approval',ok,'-> db',admin("select coalesce(result,'null')||'/'||phase from visits where shop_id=1 and ended_at is null"),'| approver',admin("select actor_staff_id from events where action='visit.unwon' order by id desc limit 1"))
    await pg.evaluate("fixEnd()"); await pg.wait_for_timeout(300)
    admin("update visits set ended_at=now(), phase='closed' where shop_id=1 and ended_at is null")
    await pg.reload(); await pg.wait_for_selector('#add-table',timeout=15000)
    print(tag,'open visits left',admin("select count(*) from visits where shop_id=1 and ended_at is null"))
    # 修正できる人の個人IDの端末は、確認なし
    admin("delete from fix_approvals")
    await pg.click('#logout'); await pg.wait_for_selector('#lg-id'); await pg.fill('#lg-id','kojin-m1'); await pg.fill('#lg-pw','local-test-pass-3'); await pg.click('#lg-go'); await pg.wait_for_selector('#add-table',timeout=15000)
    print(tag,'leader own device fix',await pg.evaluate("JSON.stringify(S.fix)"),'| fixOk',await pg.evaluate("fixOk()"))
    print(tag,'events approved',admin("select count(*) from events where action in ('fix_auth.ok','fix_auth.failed','fix_auth.not_allowed','visit.unwon','fix.approved')"),'| page errors',errs[:3])
    await pg.click('#logout'); await ctx.close()
async def main():
    async with async_playwright() as p:
        b=await p.chromium.launch(executable_path='/usr/bin/google-chrome',args=['--no-sandbox','--allow-file-access-from-files'])
        import os
        admin("insert into accounts(login_id,kind,shop_id,staff_id) values ('kojin','table',1,2) on conflict do nothing")
        admin("insert into shops(shop_id,name,area,active,is_demo,opens_at,closes_at) values (2,'試験店2','試験',true,false,'10:00','19:00') on conflict do nothing; insert into accounts(login_id,kind,shop_id,staff_id) values ('kojin-m1','manager',1,1),('kojin-m2','manager',2,1),('kojin-hq','hq',null,1),('shiken-honbu','hq',null,null) on conflict do nothing")
        if os.environ.get('FONLY'):
            await run_fix(b,'t',1024,768); await run_fix(b,'m',390,844); print('rpc errors',CALLS['err'][:8]); await b.close(); return
        if os.environ.get('CONLY'):
            admin("select public.app__demo_seed(9000,true)"); await run_checks(b,'t',1024,768); admin("select public.app__demo_seed(9000,true)"); await run_checks(b,'m',390,844); print('rpc errors',CALLS['err'][:5]); await b.close(); return
        if os.environ.get('HONLY'):
            admin("select public.app__demo_seed(9000,true)"); await run_handover(b,1024,768); admin("select public.app__demo_seed(9000,true)"); await run_handover(b,390,844); print('rpc errors',CALLS['err'][:5]); await b.close(); return
        if os.environ.get('BONLY'):
            admin("select public.app__demo_seed(9000,true)"); await run_backbug(b,'t',1024,768); await run_backbug(b,'m',390,844); print('rpc errors',CALLS['err'][:5]); await b.close(); return
        if os.environ.get('QONLY'):
            await run_hq(b,'t',1024,768); await run_hq(b,'m',390,844); await b.close(); return
        if os.environ.get('KONLY'):
            await run_kanri(b,'t',1280,800,False); await run_kanri(b,'m',390,844,False); await b.close(); return
        if os.environ.get('SKIP'):
            await run_login(b,'t',1024,768,os.environ.get('SKIP')=='first'); await run_login(b,'m',390,844,False); await run_personal(b,'t',1024,768,os.environ.get('SKIP')=='first'); await run_personal(b,'m',390,844,False); await run_kanri(b,'t',1280,800,os.environ.get('SKIP')=='first'); await run_kanri(b,'m',390,844,False); print('rpc errors',CALLS['err'][:5]); await b.close(); return
        admin("update accounts set pass_hash=null, pass_set_at=null, failed=0, locked_until=null")
        pg1=await run(b,'t',1024,768)
        admin("select public.app__demo_seed(9000,true)")
        pg2=await run(b,'m',390,844)
        await pg1.bring_to_front(); await pg1.wait_for_timeout(6000); await pg1.click('#role-mgr')
        print('device1 sees device2 data: kpi',await pg1.evaluate("[...document.querySelectorAll('.kpi .v')].map(e=>e.textContent).join('/')"))
        print('db: devices',admin("select count(*) from devices"),'visits',admin("select count(*)||' closed '||count(*) filter (where ended_at is not null) from visits"),'events',admin("select count(*) from events"),'surveys',admin("select count(*) from surveys"))
        await run_login(b,'t',1024,768,True); await run_login(b,'m',390,844,False)
        await run_personal(b,'t',1024,768,True); await run_personal(b,'m',390,844,False)
        await run_kanri(b,'t',1280,800,True); await run_kanri(b,'m',390,844,False)
        await run_hq(b,'t',1024,768); await run_hq(b,'m',390,844)
        print('rpc calls',CALLS['n'],'rpc errors',CALLS['err'][:5])
        await b.close()
asyncio.run(main())
