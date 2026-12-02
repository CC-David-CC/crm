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


def verify(database, start, reference, original, *, catalog=False):
    checks = []
    timings = {}
    if database != 'webos_qa_crm_native01' and not database.startswith('webos_qa_crm_catalog'):
        raise ValueError('Use the isolated CRM database')
    with psycopg.connect(dbname=database) as db:
        sql = db.execute
        sql("SET LOCAL statement_timeout='45s'")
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
        def session(identity):
            with db.transaction():
                sql('SET LOCAL ROLE webos_live_files')
                assert sql('SELECT rolsuper,rolbypassrls FROM pg_roles WHERE rolname=current_user').fetchone()==(False,False)
                for name,value in zip(('subject','session','key_x','key_y','tree_epoch','admission_epoch'),identity,strict=True):
                    sql('SELECT set_config(%s,%s,true)',('webos_files.'+name,value))
                if sql('SELECT webos_files.open_home()').fetchone()==('pending',):
                    sql("SELECT webos_files.finish_tree_home(ARRAY['Documents'])")
                yield
                sql('RESET ROLE')

        projects = {}

        def save(name, project, prior=None):
            body = json.dumps(project,indent=2,ensure_ascii=False).encode()
            if catalog:
                item = projects.setdefault(name, uuid4())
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
        sql('SET CONSTRAINTS ALL IMMEDIATE')
        db.rollback()
    return dict(checks=checks,timings=timings)
