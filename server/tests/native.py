"""Run CRM project and isolation checks as the non-owner Files database role."""
from contextlib import contextmanager
from copy import deepcopy
from hashlib import sha256
import base64
import json
import secrets
import time
from uuid import uuid4

import psycopg


def verify(database, start, reference, original, *, catalog=False, retirement=False, migration=None):
    checks = []
    timings = {}
    allowed=database in ('webos_qa_retired_fleet_package01','webos_qa_retired_crm_package01') if retirement else (
        database == 'webos_qa_crm_native01' or database.startswith('webos_qa_crm_catalog'))
    if not allowed or (migration and not retirement):
        raise ValueError('Use the isolated CRM database')
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        sql("SET LOCAL statement_timeout='45s'")
        if migration:
            sql('SET LOCAL ROLE webos_live_migrator')
            sql(migration)
            sql('RESET ROLE')
        epochs = sql('SELECT t.epoch::text,a.epoch::text FROM webos_files.tree_authority t CROSS JOIN webos_files.admission_authority a').fetchone()

        def check(label, matched):
            assert matched, label
            checks.append(label)

        def account(preview):
            who, sid = 'user:'+str(uuid4()), str(uuid4())
            x, y = [secrets.token_urlsafe(32) for _ in range(2)]
            sql('INSERT INTO webos_identity.account(subject,username,password_hash,created) VALUES(%s,%s,%s,1)',
                (who,'qacrm'+uuid4().hex[:12],'unusable'))
            sql('INSERT INTO webos_identity.registered_session VALUES(%s,%s,%s,0,%s,%s,%s)',
                (secrets.token_urlsafe(32),sid,who,int(time.time())+900,x,y))
            sql('INSERT INTO webos_teams.enrolled VALUES(%s)',(who,))
            if preview:
                sql("INSERT INTO webos_files.app_preview VALUES('crm',%s)",(who,))
            return who,sid,x,y,*epochs

        @contextmanager
        def session(identity, ready=True):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for name,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+name,value))
                if ready and sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        projects = {}

        def save(name, project, prior=None):
            body = json.dumps(project,indent=2,ensure_ascii=False).encode()
            if catalog:
                item = prior[0] if prior else projects.setdefault(name, uuid4())
                saved, title, accepted, digest, size = sql('SELECT * FROM webos_crm.save_project(%s,%s,%s,%s)',
                    (item,name,revision(prior) if prior else None,body)).fetchone()
                assert saved == item and title == name
                return saved, int(accepted.rsplit('.',1)[1]), digest, size, True
            row = sql('SELECT * FROM webos_files.accept_transfer(%s,%s,%s,%s,%s)',([name],prior[2] if prior else None,
                body,sha256(body).hexdigest(),revision(prior) if prior else None)).fetchone()
            assert row[4] is True
            return row

        def revision(row):
            return f'{row[0]}.{row[1]}'

        def opened(name, row):
            if catalog:
                body, = sql('SELECT body FROM webos_crm.open_project(%s,%s)',(row[0],revision(row))).fetchone()
            else:
                body, = sql('SELECT webos_files.open_generated(%s,%s,%s)',([name],*row[:2])).fetchone()
            assert sha256(body).hexdigest()==row[2] and len(body)==row[3]
            return json.loads(body)

        def reject(label, code, act):
            try:
                with db.transaction():
                    act()
            except psycopg.Error as exc:
                assert exc.sqlstate == code,(label,exc.sqlstate,str(exc))
            else:
                raise AssertionError(label)
            checks.append(label)

        manager, worker, outsider = [account(preview) for preview in (True,True,False)]
        filename = 'Buyer opportunity.crmpipeline'
        fixture = deepcopy(reference)
        buyer = fixture['backup']['contacts'][0]
        deal = fixture['backup']['deals'][0]
        vendor = {'id':'lantern','name':'Lantern Grocers','tags':['wholesale'],'custom':{},'createdAt':1}
        fixture['backup']['companies'].append(vendor)
        buyer['companyId'] = deal['companyId'] = vendor['id']
        fixture['backup']['contacts'].append(dict(buyer,id='second-buyer',name='Imani West'))
        deal['contacts'].append({'contactId':'second-buyer','role':'receiving'})
        deal['tags']=['repeat','wholesale']
        deal['custom']={'decision':{'reasons':['awaiting buyer','no proposal sent']}}
        fixture['backup']['tasks'].append(dict(id='follow',title='Recheck order',date='2026-12-05',dealId=deal['id'],
            contactId='second-buyer',repeat={'every':1,'unit':'week'}))
        path = 'attachments/order-evidence.pdf'
        fixture['backup']['attachments'].append(dict(id='file-a',dealId=deal['id'],path=path,size=len(original),name='Buyer slip.pdf',type='application/pdf'))
        fixture['files'][path] = base64.b64encode(original).decode()
        fixture['trash'] = [dict(id='trash-company',kind='company',record=dict(vendor,id='archived-company'),refs={'contacts':[]},at=1796472000000)]
        fixture['restorePoint'] = dict(at=1796472000000,reason='before-import',data=deepcopy(reference['backup']))
        book = {key:deepcopy(fixture[key]) for key in ('backup','trash','restorePoint','files')}
        book['backup']['settings']['currency']='JPY'
        book['backup']['deals'][0]['value']=14800
        fixture['pipeline']=dict(id='ridge',name='North Ridge',zone='America/Los_Angeles',currency='USD')
        fixture['pipelines']=[dict(pipeline=dict(id='tokyo',name='Tokyo Grocers',zone='Asia/Tokyo',currency='JPY'),document=book)]

        with session(manager):
            first = save(filename,start)
            check('ZIP opening document reconstructs',opened(filename,first)==start)
            second = save(filename,reference,first)
            check('ZIP buyer decision and four ordered stages reconstruct',opened(filename,second)==reference)
            rich = save(filename,fixture,second)
            check('Two currencies, shared local identifiers, trash, safety copy and attachments reconstruct',opened(filename,rich)==fixture)
            changed = deepcopy(fixture)
            changed['backup']['contacts'][0]['name']='Jules H.'
            fourth = save(filename,changed,rich)
            check('One edited field changes the accepted bytes',opened(filename,fourth)==changed and fourth[2]!=rich[2])
            if catalog:
                check('Catalog lists only the latest accepted receipt', sql(
                    'SELECT id,title,revision,digest,size FROM webos_crm.list_projects(NULL)').fetchall() ==
                    [(fourth[0],filename,revision(fourth),fourth[2],fourth[3])])
                reject('A stale open cannot silently replace the expected revision','WF409',lambda:opened(filename,rich))
            reject('A stale revision cannot overwrite the change','WF409',lambda:save(filename,fixture,rich))
            for label, alter in [
                ('Missing deal relationship',lambda d:d['backup']['deals'][0].update(companyId='unknown')),
                ('Contact only known in another pipeline',lambda d:d['backup']['contacts'].pop(1)),
                ('Forged primary contact',lambda d:d['backup']['deals'][0].update(contactId='second-buyer')),
                ('Duplicate secondary contact',lambda d:d['backup']['deals'][0]['contacts'].append(dict(d['backup']['deals'][0]['contacts'][0]))),
                ('Duplicate company identifier',lambda d:d['backup']['companies'].append(dict(d['backup']['companies'][0]))),
                ('Invalid regional currency',lambda d:d['pipelines'][0]['pipeline'].update(currency='USD')),
                ('Missing attachment bytes',lambda d:d['files'].pop(path)),
                ('Unsafe attachment path',lambda d:d['backup']['attachments'][0].update(path='attachments/../private.pdf')),
                ('Wrong attachment size',lambda d:d['backup']['attachments'][0].update(size=2)),
                ('Invalid safety-copy links',lambda d:d['restorePoint']['data']['contacts'][0].update(companyId='original-relative')),
            ]:
                broken=deepcopy(changed)
                alter(broken)
                reject(label,'22023',lambda:save(filename,broken,fourth))
            check('Rejected writes preserve the accepted file',opened(filename,fourth)==changed)
            reject('Runtime cannot read raw CRM facts','42501',lambda:sql('SELECT count(*) FROM webos_crm.field_fact'))

            scale=deepcopy(start)
            for i in range(450):
                scale['backup']['contacts'].append(dict(buyer, id='lead-'+str(i),companyId=None))
                scale['backup']['deals'].append(dict(reference['backup']['deals'][0], id='opportunity-'+str(i),
                    contactId='lead-'+str(i),contacts=[dict(contactId='lead-'+str(i),role='buyer')]))
            t=time.monotonic()
            large=save('Scale CRM.crmpipeline',scale)
            timings['scaleSaveSeconds']=round(time.monotonic()-t,3)
            t=time.monotonic()
            check('450 contacts and 450 opportunities round trip in their original order',opened('Scale CRM.crmpipeline',large)==scale)
            timings['scaleReopenSeconds']=round(time.monotonic()-t,3)
        with session(worker):
            reject('Independent account cannot open the known revision of the manager project',
                   'WF404' if catalog else 'WF409',lambda:opened(filename,fourth))
            if catalog:
                check('Worker catalog does not list the manager project',
                      sql('SELECT id FROM webos_crm.list_projects(NULL)').fetchall()==[])
                projects.clear()
            own=save(filename,start)
            check('The same path and project ID are independent in a different account',own[0]!=first[0])
        with session(outsider):
            if retirement:
                independent=save('Other buyer pipeline.crmpipeline',fixture)
                check('An ordinary registered account owns its independent pipeline',opened('Other buyer pipeline.crmpipeline',independent)==fixture)
            else:
                reject('An account without preview cannot save a CRM project','42501',lambda:save(filename,start))
                if catalog:
                    reject('An account without preview cannot list CRM projects','42501',
                           lambda:sql('SELECT * FROM webos_crm.list_projects(NULL)'))

        check('A one-field edit stores exactly one new fact and no position changes',sql("""
            SELECT (SELECT count(*) FROM webos_crm.field_fact WHERE subject=%s AND item=%s AND since=4),
                   (SELECT count(*) FROM webos_crm.record_position WHERE subject=%s AND item=%s AND since=4)
            """,(manager[0],first[0],manager[0],first[0])).fetchone()==(1,0))
        events=sql("""SELECT pipeline,array_agg(stage ORDER BY event_position) FROM webos_crm.current_stage_events
                      WHERE subject=%s AND item=%s GROUP BY pipeline ORDER BY pipeline""",(manager[0],first[0])).fetchall()
        check('SQL independently orders all stage changes for both pipelines',events==[
            ('ridge',['new','qualified','proposal','qualified']),('tokyo',['new','qualified','proposal','qualified'])])
        check('Identical original bytes in both regional pipelines are stored once',sql("""
            SELECT count(*),count(DISTINCT digest) FROM webos_crm.attachment_path WHERE subject=%s AND item=%s AND until IS NULL
            """,(manager[0],first[0])).fetchone()==(2,1) and sql('SELECT count(*) FROM webos_files.content WHERE bytes=%s',(original,)).fetchone()==(1,))
        check('No routine CRM revision stores serialized project bytes',sql("""SELECT count(*) FROM webos_files.revision r
            JOIN webos_files.content c USING(digest) WHERE r.codec='crm/1-json-1'""").fetchone()==(0,))
        check('Original generated revision still has its accepted digest',sha256(sql(
            'SELECT webos_files.revision_bytes(%s,%s,%s)',(manager[0],*first[:2])).fetchone()[0]).hexdigest()==first[2])
        if retirement:
            team=uuid4()
            share_command='share_app_document' if catalog else 'share_document'
            take_command='take_app_document' if catalog else 'take_document'
            submit_command='submit_app_document' if catalog else 'submit_document'
            worker_name='Buyer decision copy.crmpipeline'

            def share(row,permission):
                return sql(f"SELECT webos_teams.{share_command}('crm',%s,%s,%s,%s,%s)",
                           (team,row[0] if catalog else [filename],revision(row),worker[0],permission)).fetchone()[0]

            def take(name):
                return sql(f"SELECT webos_teams.{take_command}('crm',%s,%s,%s,%s)",
                           (team,team_project,name,uuid4())).fetchone()[0]

            def submit(local):
                return sql(f"SELECT webos_teams.{submit_command}('crm',%s,%s,%s,%s,%s)",
                           (team,team_project,local[0] if catalog else [worker_name],revision(local),revision(fourth))).fetchone()[0]

            with session(manager):
                sql('SELECT webos_teams.create_business(%s,%s)',(team,'Fictional buyer and carrier'))
                sql('SELECT webos_teams.set_worker(%s,%s,true)',(team,worker[0]))
                team_project=share(fourth,'edit')
                reject('The Files role cannot execute the CRM cleanup hook','42501',lambda:sql(
                    'SELECT webos_crm.purge_private_project(%s,%s)',(manager[0],first[0])))
            with session(worker):
                copied=take(worker_name)
                working=(copied,1,fourth[2],fourth[3])
                closing=opened(worker_name,working)
                won=closing['backup']['deals'][0]
                won.update(stage='won',value=96)
                won['stageHistory'].append(dict(stage='won',at=1796486400000))
                proposed=save(worker_name,closing,working)
                accepted=submit(proposed)
                check('The worker accepts the USD 96 buyer order once and receives the same submission receipt on retry',
                      accepted==f'{first[0]}.5' and submit(proposed)==accepted)

            accepted_row=(first[0],5,proposed[2],proposed[3])
            draft_pdf=original+b'\n% fictional unissued CRM draft '+uuid4().hex.encode()
            draft_path='attachments/private-buyer-notes.pdf'
            draft=deepcopy(closing)
            draft['files'][draft_path]=base64.b64encode(draft_pdf).decode()
            tag='private-buyer-'+uuid4().hex
            draft['backup']['contacts'].append(dict(buyer,id=tag,name='Private prospect'))
            draft['backup']['attachments'].append(dict(id='draft-slip',contactId=tag,path=draft_path,
                size=len(draft_pdf),name='Private notes.pdf',type='application/pdf'))
            with session(worker):
                unsent=save(worker_name,draft,proposed)
                reject('The original share rejects a stale proposal and keeps the private worker edit','WF409',lambda:submit(unsent))
                check('The worker can still reopen that unsent copy',opened(worker_name,unsent)==draft)
            with session(manager):
                owner_draft=save(filename,draft,accepted_row)
                if catalog:
                    latest=save(filename,closing,owner_draft)
                else:
                    check('The named Files share can be withdrawn before retirement',share(owner_draft,'none')==team_project)

            protected=(fourth,accepted_row,latest) if catalog else (fourth,accepted_row)
            exact={row[1]:sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(manager[0],*row[:2])).fetchone()[0]
                   for row in protected}
            worker_bytes,=sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(worker[0],*proposed[:2])).fetchone()

            def maintenance(statement,*args):
                with db.transaction():
                    sql('SET LOCAL ROLE webos_live_renewal')
                    assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                    result,=sql(statement,args).fetchone()
                    sql('RESET ROLE')
                    return result

            def retire(subject):
                charge=str(uuid4())
                sql('SELECT webos_credit.finish_signup(%s)',(subject,))
                sql("SELECT webos_ledger.reserve_charge(%s,%s,9801,'Synthetic prior service')",(charge,subject))
                sql("SELECT webos_ledger.finish_charge(%s,%s,'posted')",(charge,subject))
                due,=sql('UPDATE webos_credit.account_lifetime SET paid_through='
                         'floor(extract(epoch FROM clock_timestamp()))-60 WHERE subject=%s RETURNING paid_through',(subject,)).fetchone()
                return maintenance('SELECT webos_credit.process_due(%s,%s)',subject,due)

            check('The restricted renewal role retires the exhausted manager',retire(manager[0])=='retiring')
            sweep='SELECT webos_credit.purge_retired_files(%s)'
            result=maintenance(sweep,manager[0])
            check('The private CRM pipeline is removed without deferring the signed order',
                  (result['removed'],result['preserved'],result['deferred'])==(1,1,0))
            check('Only the accepted decision and its base or explicit archive revisions survive',sql(
                'SELECT ordinal FROM webos_files.revision WHERE (subject,id)=(%s,%s) ORDER BY ordinal',
                (manager[0],first[0])).fetchall()==[(key,) for key in sorted(exact)])
            for ordinal,raw in exact.items():
                assert sql('SELECT webos_files.revision_bytes(%s,%s,%s)',(manager[0],first[0],ordinal)).fetchone()==(raw,)
            checks.append('The exact buyer decision, two regional pipelines and original acknowledgement regenerate byte for byte')
            rows=sql('''SELECT s.pipeline,s.stage,(v.value#>>'{}')::numeric
                FROM webos_crm.current_stage_events s JOIN webos_crm.field_fact v
                  ON (v.subject,v.item,v.pipeline,v.native_id)=(s.subject,s.item,s.pipeline,s.deal_id)
                WHERE (s.subject,s.item,s.deal_id)=(%s,%s,%s) AND v.collection='live.deals'
                  AND v.path=ARRAY['value'] AND v.until IS NULL
                  AND s.event_position=(SELECT max(t.event_position) FROM webos_crm.current_stage_events t
                    WHERE (t.subject,t.item,t.pipeline,t.deal_id)=(s.subject,s.item,s.pipeline,s.deal_id))
                ORDER BY s.pipeline''',(manager[0],first[0],won['id'])).fetchall()
            check('SQL independently preserves the USD 96 Won decision and the separate JPY 14,800 pipeline',
                  rows==[('ridge','won',96),('tokyo','qualified',14800)])
            check('The retired owner loses private contact keys and the private 450-opportunity pipeline',not sql('''
                SELECT 1 FROM webos_crm.record_key WHERE subject=%s AND native_id=%s
                UNION ALL SELECT 1 FROM webos_crm.partition_key WHERE (subject,item)=(%s,%s)''',
                (manager[0],tag,manager[0],large[0])).fetchone())
            owner_open='SELECT body FROM webos_crm.open_project(%s,%s)' if catalog else 'SELECT * FROM webos_files.file_info(%s)'
            with session(manager,ready=False):
                reject('Retired manager session cannot reopen the owned pipeline','42501',lambda:sql(
                    owner_open,(first[0],None) if catalog else ([filename],)))
            with session(outsider):
                reject('An unrelated registered buyer cannot recover the team order','42501',lambda:take('Known order.crmpipeline'))
                check('The independent account keeps its own two-region copy and original PDF',
                      opened('Other buyer pipeline.crmpipeline',independent)==fixture)
            with session(worker):
                reject('An archived order cannot be edited through the old team share','42501',lambda:submit(unsent))
                if catalog:
                    archived=take('Archived buyer decision')
                    check('An active worker can reopen the exact shared order from the catalog',sql(
                          'SELECT body FROM webos_crm.open_project(%s,NULL)',(archived,)).fetchone()==(exact[latest[1]],))
                else:
                    reject('A withdrawn share cannot reopen the owner’s retained order','42501',lambda:take('Withdrawn.crmpipeline'))
            check('The named and catalog archives match the exiting owner’s active grant',sql(
                'SELECT catalog FROM webos_teams.retired_project WHERE (business,project)=(%s,%s)',
                (team,team_project)).fetchone()==((True,) if catalog else None))
            sql('DELETE FROM webos_teams.member WHERE (business,subject)=(%s,%s)',(team,worker[0]))
            if catalog:
                with session(worker):
                    reject('Membership revocation prevents a new archived copy','42501',lambda:take('Blocked buyer decision'))
                    check('Revocation preserves the worker’s earlier accepted copy',sql(
                          'SELECT body FROM webos_crm.open_project(%s,NULL)',(archived,)).fetchone()==(exact[latest[1]],))
            check('The worker can also retire through the renewal role',retire(worker[0])=='retiring')
            worker_sweep=maintenance(sweep,worker[0])
            check('Worker cleanup preserves the signed proposal and removes unsubmitted project copies',
                  (worker_sweep['removed'],worker_sweep['preserved'],worker_sweep['deferred'])==(2 if catalog else 1,1,0))
            check('The worker’s unsigned nodes and unique draft bytes are gone',not sql('''
                SELECT 1 FROM webos_crm.record_key WHERE subject=%s AND native_id=%s
                UNION ALL SELECT 1 FROM webos_files.content WHERE digest=%s''',
                (worker[0],tag,sha256(draft_pdf).hexdigest())).fetchone())
            check('The signed submission still resolves the worker, base and exact accepted order',sql('''
                SELECT r.actor,base.ordinal,accepted.ordinal,webos_files.revision_bytes(src.owner_subject,src.item,src.ordinal)
                FROM webos_teams.submission s JOIN webos_exchange.file_revision src ON src.revision=s.proposed
                JOIN webos_exchange.file_revision base ON base.revision=s.base
                JOIN webos_exchange.file_revision accepted ON accepted.revision=s.accepted
                JOIN webos_files.revision r ON (r.subject,r.id,r.ordinal)=(accepted.owner_subject,accepted.item,accepted.ordinal)
                WHERE (src.owner_subject,src.item,src.ordinal)=(%s,%s,%s)''',
                (worker[0],*proposed[:2])).fetchone()==(worker[0],fourth[1],accepted_row[1],worker_bytes))
            check('Retry leaves the retained order and shared original bytes intact',
                  maintenance(sweep,manager[0])['content']==0 and maintenance(sweep,worker[0])['content']==0)
        sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return dict(checks=checks,timings=timings)
