BEGIN;
CREATE SCHEMA webos_crm;

-- Pipeline IDs remain local to the accepted Files item. An unnamed pipeline
-- uses the empty key. The project envelope never shares an ID with a pipeline.
CREATE TABLE webos_crm.partition_key (
    subject text, item uuid, pipeline text CHECK(octet_length(pipeline)<=240),
    PRIMARY KEY(subject,item,pipeline),
    FOREIGN KEY(subject,item) REFERENCES webos_files.item
);
CREATE TABLE webos_crm.record_key (
    subject text, item uuid, pipeline text, collection text, native_id text CHECK(octet_length(native_id)<=240),
    PRIMARY KEY(subject,item,pipeline,collection,native_id),
    FOREIGN KEY(subject,item,pipeline) REFERENCES webos_crm.partition_key,
    CHECK(collection IN ('project','profile','settings','backup','checkpoint','checkpoint.settings','checkpoint.backup','trash')
        OR collection ~ '^(live|checkpoint)\.(companies|contacts|deals|activities|tasks|templates|attachments)$')
);

-- Order is independent of field values. Closing an interval leaves historical
-- revisions readable and subsequent writes share the unchanged rows.
CREATE TABLE webos_crm.record_position (
    subject text, item uuid, pipeline text, collection text, native_id text,
    since bigint, until bigint, slot integer NOT NULL CHECK(slot>=0),
    PRIMARY KEY(subject,item,pipeline,collection,native_id,since),
    FOREIGN KEY(subject,item,pipeline,collection,native_id) REFERENCES webos_crm.record_key,
    FOREIGN KEY(subject,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(subject,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(until>since)
);
CREATE UNIQUE INDEX crm_current_position ON webos_crm.record_position(subject,item,pipeline,collection,native_id) WHERE until IS NULL;

-- One fact per field or ordered child of a single record. Object and array
-- nodes carry only presence. No serialized record arrays or composites.
CREATE TABLE webos_crm.field_fact (
    subject text, item uuid, pipeline text, collection text, native_id text,
    path text[] CHECK(cardinality(path)<=24 AND octet_length(path::text)<=1200),
    since bigint, until bigint, kind text NOT NULL CHECK(kind IN ('object','array','scalar','primary')),
    value jsonb, PRIMARY KEY(subject,item,pipeline,collection,native_id,path,since),
    FOREIGN KEY(subject,item,pipeline,collection,native_id) REFERENCES webos_crm.record_key,
    FOREIGN KEY(subject,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(subject,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(until>since),
    CHECK(CASE WHEN kind='scalar' THEN value IS NOT NULL AND jsonb_typeof(value) IN ('null','number','boolean','string') ELSE value IS NULL END)
);
CREATE UNIQUE INDEX crm_current_field ON webos_crm.field_fact(subject,item,pipeline,collection,native_id,path) WHERE until IS NULL;

CREATE TABLE webos_crm.attachment_path (
    subject text, item uuid, pipeline text, path text CHECK(octet_length(path)<=240),
    since bigint, until bigint, digest text NOT NULL REFERENCES webos_files.content,
    PRIMARY KEY(subject,item,pipeline,path,since),
    FOREIGN KEY(subject,item,pipeline) REFERENCES webos_crm.partition_key,
    FOREIGN KEY(subject,item,since) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    FOREIGN KEY(subject,item,until) REFERENCES webos_files.revision(subject,id,ordinal) DEFERRABLE INITIALLY DEFERRED,
    CHECK(until>since)
);
CREATE UNIQUE INDEX crm_current_attachment ON webos_crm.attachment_path(subject,item,pipeline,path) WHERE until IS NULL;

ALTER TABLE webos_crm.partition_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_crm.record_key ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_crm.record_position ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_crm.field_fact ENABLE ROW LEVEL SECURITY;
ALTER TABLE webos_crm.attachment_path ENABLE ROW LEVEL SECURITY;

CREATE FUNCTION webos_crm.collections() RETURNS text[] LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT ARRAY['companies','contacts','deals','activities','tasks','templates','attachments']
$$;

CREATE FUNCTION webos_crm.check_backup(model jsonb,trash jsonb,live boolean)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE section text; ids jsonb:='{}'; indexed jsonb; deal jsonb; reference record;
BEGIN
    IF model->>'app' IS DISTINCT FROM 'crm' OR model->'version' IS DISTINCT FROM '1'::jsonb
        OR jsonb_typeof(model->'settings') IS DISTINCT FROM 'object'
        OR model-(webos_crm.collections()||ARRAY['app','version','settings','exportedAt'])<>'{}' THEN
        RAISE EXCEPTION 'Invalid CRM backup';
    END IF;
    FOREACH section IN ARRAY webos_crm.collections() LOOP
        IF jsonb_typeof(model->section) IS DISTINCT FROM 'array'
            OR EXISTS(SELECT FROM jsonb_array_elements(model->section) r
                  WHERE jsonb_typeof(r->'id') IS DISTINCT FROM 'string' OR length(r->>'id')=0 OR octet_length(r->>'id')>240)
            OR EXISTS(SELECT FROM jsonb_array_elements(model->section) r GROUP BY r->>'id' HAVING count(*)>1) THEN
            RAISE EXCEPTION 'Invalid or repeated CRM record identifier';
        END IF;
        SELECT coalesce(jsonb_object_agg(value->>'id',true),'{}') INTO indexed FROM jsonb_array_elements(model->section);
        ids:=jsonb_set(ids,ARRAY[section],indexed);
    END LOOP;
    FOR reference IN SELECT j.collection,j.field,j.target FROM
        (VALUES('contacts','companyId','companies'),('deals','companyId','companies'),('deals','contactId','contacts'),
               ('activities','companyId','companies'),('activities','contactId','contacts'),('activities','dealId','deals'),
               ('tasks','companyId','companies'),('tasks','contactId','contacts'),('tasks','dealId','deals'))
        j(collection,field,target) LOOP
        IF EXISTS(SELECT FROM jsonb_array_elements(model->reference.collection) c
            WHERE c->reference.field IS NOT NULL AND c->reference.field<>'null'
              AND (jsonb_typeof(c->reference.field) IS DISTINCT FROM 'string' OR NOT (ids->reference.target ? (c->>reference.field)))) THEN
            RAISE EXCEPTION 'CRM link belongs in the same pipeline and edition';
        END IF;
    END LOOP;
    FOR deal IN SELECT value FROM jsonb_array_elements(model->'deals') LOOP
        IF deal ? 'contacts' THEN
            IF jsonb_typeof(deal->'contacts') IS DISTINCT FROM 'array' OR deal#>>'{contacts,0,contactId}' IS DISTINCT FROM deal->>'contactId'
              OR EXISTS(SELECT FROM jsonb_array_elements(deal->'contacts') p
                WHERE jsonb_typeof(p->'contactId') IS DISTINCT FROM 'string' OR NOT (ids->'contacts' ? (p->>'contactId')))
              OR EXISTS(SELECT FROM jsonb_array_elements(deal->'contacts') p GROUP BY p->>'contactId' HAVING count(*)>1) THEN
                RAISE EXCEPTION 'Invalid CRM primary or additional deal contact';
            END IF;
        END IF;
        IF deal ? 'stageHistory' AND (jsonb_typeof(deal->'stageHistory') IS DISTINCT FROM 'array'
            OR EXISTS(SELECT FROM jsonb_array_elements(deal->'stageHistory') e
                WHERE jsonb_typeof(e->'stage') IS DISTINCT FROM 'string' OR jsonb_typeof(e->'at') IS DISTINCT FROM 'number')) THEN
            RAISE EXCEPTION 'Invalid CRM stage history';
        END IF;
    END LOOP;
    IF live THEN
        IF EXISTS(SELECT FROM jsonb_array_elements(model->'attachments') a
            WHERE NOT EXISTS(SELECT FROM unnest(ARRAY['contact','company','deal']) k WHERE a->(k||'Id') IS NOT NULL AND a->(k||'Id')<>'null')
              OR EXISTS(SELECT FROM unnest(ARRAY['contact','company','deal']) k WHERE a->(k||'Id') IS NOT NULL AND a->(k||'Id')<>'null'
                 AND (jsonb_typeof(a->(k||'Id')) IS DISTINCT FROM 'string' OR NOT (ids->(CASE WHEN k='company' THEN 'companies' ELSE k||'s' END)
                    ? (a->>(k||'Id'))) AND NOT EXISTS(SELECT FROM jsonb_array_elements(trash) x
                     WHERE x->>'kind'=k AND x#>>'{record,id}'=a->>(k||'Id'))))) THEN
            RAISE EXCEPTION 'Missing or cross-pipeline CRM attachment owner';
        END IF;
    END IF;
END;
$$;

CREATE FUNCTION webos_crm.check_pipeline(book jsonb) RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE e jsonb; trash jsonb:=book->'trash';
BEGIN
    IF jsonb_typeof(book) IS DISTINCT FROM 'object' OR book-ARRAY['backup','trash','restorePoint','files']<>'{}'
        OR NOT (book ? 'restorePoint') OR jsonb_typeof(book->'files') IS DISTINCT FROM 'object'
        OR jsonb_typeof(trash) IS DISTINCT FROM 'array'
        OR EXISTS(SELECT FROM jsonb_array_elements(trash) t WHERE jsonb_typeof(t->'id') IS DISTINCT FROM 'string'
           OR octet_length(t->>'id') NOT BETWEEN 1 AND 240 OR jsonb_typeof(t#>'{record,id}') IS DISTINCT FROM 'string'
           OR length(t#>>'{record,id}')=0 OR t->>'kind' IS NULL
           OR t->>'kind' NOT IN ('company','contact','deal','activity','task','template','attachment'))
        OR EXISTS(SELECT FROM jsonb_array_elements(trash) t GROUP BY t->>'id' HAVING count(*)>1) THEN
        RAISE EXCEPTION 'Invalid CRM pipeline or trash';
    END IF;
    PERFORM webos_crm.check_backup(book->'backup',trash,true);
    e:=book->'restorePoint';
    IF e<>'null' THEN
        IF jsonb_typeof(e) IS DISTINCT FROM 'object' THEN RAISE EXCEPTION 'Invalid CRM safety copy'; END IF;
        PERFORM webos_crm.check_backup(e->'data',trash,false);
    END IF;
END;
$$;

CREATE FUNCTION webos_crm.members(book jsonb)
RETURNS TABLE(collection text,native_id text,slot integer,datum jsonb) LANGUAGE sql STABLE SET search_path=pg_catalog AS $$
    WITH backups AS (SELECT 'live' AS lane,book->'backup' AS body UNION ALL
                      SELECT 'checkpoint',book#>'{restorePoint,data}' WHERE book->'restorePoint'<>'null')
    SELECT x.section,'',0,x.datum FROM (VALUES
        ('backup',(book->'backup')-(webos_crm.collections()||ARRAY['settings','app','version'])),
        ('settings',book#>'{backup,settings}'),
        ('checkpoint',CASE WHEN book->'restorePoint'='null' THEN 'null' ELSE (book->'restorePoint')-'data' END),
        ('checkpoint.backup',(book#>'{restorePoint,data}')-(webos_crm.collections()||ARRAY['settings','app','version'])),
        ('checkpoint.settings',book#>'{restorePoint,data,settings}')) AS x(section,datum)
        WHERE x.datum IS NOT NULL
    UNION ALL SELECT 'trash',r->>'id',n::integer,r-'id' FROM jsonb_array_elements(book->'trash') WITH ORDINALITY a(r,n)
    UNION ALL SELECT b.lane||'.'||c.kind,r->>'id',n::integer,r-'id' FROM backups b
        CROSS JOIN unnest(webos_crm.collections()) c(kind)
        CROSS JOIN LATERAL jsonb_array_elements(b.body->c.kind) WITH ORDINALITY a(r,n)
$$;

CREATE FUNCTION webos_crm.flatten(datum jsonb,derive_primary boolean)
RETURNS TABLE(path text[],kind text,value jsonb) LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    WITH RECURSIVE tree(path,data) AS (
        SELECT ARRAY[]::text[],datum
        UNION ALL
        SELECT t.path||c.key,c.value FROM tree t
        CROSS JOIN LATERAL (
            SELECT * FROM jsonb_each(CASE WHEN jsonb_typeof(t.data)='object' THEN t.data ELSE '{}' END)
            UNION ALL SELECT (n-1)::text,v FROM jsonb_array_elements(
                CASE WHEN jsonb_typeof(t.data)='array' THEN t.data ELSE '[]' END) WITH ORDINALITY e(v,n)
        ) c
    )
    SELECT t.path,CASE WHEN derive_primary AND t.path=ARRAY['contactId'] THEN 'primary'
        WHEN jsonb_typeof(t.data) IN ('array','object') THEN jsonb_typeof(t.data) ELSE 'scalar' END,
        CASE WHEN NOT (derive_primary AND t.path=ARRAY['contactId'])
          AND jsonb_typeof(t.data) NOT IN ('array','object') THEN t.data END
    FROM tree t
$$;

CREATE FUNCTION webos_crm.rebuild(nodes jsonb,max_depth integer) RETURNS jsonb
LANGUAGE plpgsql IMMUTABLE SET search_path=pg_catalog AS $$
DECLARE depth integer; layer jsonb:='{}'; result jsonb;
BEGIN
    FOR depth IN REVERSE max_depth..0 LOOP
        WITH entries AS MATERIALIZED (SELECT * FROM jsonb_to_recordset(nodes) f(path text[],kind text,value jsonb))
        SELECT coalesce(jsonb_object_agg(f.path::text,
            CASE f.kind
                WHEN 'scalar' THEN f.value
                WHEN 'object' THEN (SELECT coalesce(jsonb_object_agg(c.path[depth+1],layer->c.path::text),'{}')
                    FROM entries c WHERE cardinality(c.path)=depth+1 AND c.path[1:depth]=f.path)
                WHEN 'array' THEN (SELECT coalesce(jsonb_agg(layer->c.path::text ORDER BY c.path[depth+1]::integer),'[]')
                    FROM entries c WHERE cardinality(c.path)=depth+1 AND c.path[1:depth]=f.path)
                ELSE 'null'::jsonb
            END),'{}') INTO layer FROM entries f WHERE cardinality(f.path)=depth;
    END LOOP;
    result:=layer->'{}';
    IF nodes @> '[{"path":["contactId"],"kind":"primary"}]' THEN
        result:=jsonb_set(result,'{contactId}',result#>'{contacts,0,contactId}');
    END IF;
    RETURN result;
END;
$$;

CREATE FUNCTION webos_crm.apply_members(who text,file_id uuid,edition bigint,members jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE fields jsonb;
BEGIN
    INSERT INTO webos_crm.partition_key
    SELECT DISTINCT who,file_id,m.pipeline FROM jsonb_to_recordset(members) m(pipeline text) ON CONFLICT DO NOTHING;
    INSERT INTO webos_crm.record_key
    SELECT who,file_id,m.pipeline,m.collection,m.native_id
    FROM jsonb_to_recordset(members) m(pipeline text,collection text,native_id text) ON CONFLICT DO NOTHING;

    UPDATE webos_crm.record_position p SET until=edition
    WHERE (p.subject,p.item)=(who,file_id) AND p.until IS NULL AND NOT EXISTS(
        SELECT FROM jsonb_to_recordset(members) m(pipeline text,collection text,native_id text,slot integer)
        WHERE (p.pipeline,p.collection,p.native_id,p.slot)=(m.pipeline,m.collection,m.native_id,m.slot));
    INSERT INTO webos_crm.record_position(subject,item,pipeline,collection,native_id,since,slot)
    SELECT who,file_id,m.pipeline,m.collection,m.native_id,edition,m.slot
    FROM jsonb_to_recordset(members) m(pipeline text,collection text,native_id text,slot integer)
    WHERE NOT EXISTS(SELECT FROM webos_crm.record_position p
        WHERE (p.subject,p.item,p.pipeline,p.collection,p.native_id)=(who,file_id,m.pipeline,m.collection,m.native_id) AND p.until IS NULL);

    SELECT jsonb_agg(jsonb_build_object('pipeline',m.pipeline,'collection',m.collection,'id',m.native_id,
                    'path',f.path,'kind',f.kind,'value',f.value)) INTO fields
    FROM jsonb_to_recordset(members) m(pipeline text,collection text,native_id text,datum jsonb)
    CROSS JOIN LATERAL webos_crm.flatten(m.datum,m.collection IN ('live.deals','checkpoint.deals')
        AND m.datum#>'{contacts,0,contactId}' IS NOT NULL AND m.datum ? 'contactId') f;

    UPDATE webos_crm.field_fact f SET until=edition
    WHERE (f.subject,f.item)=(who,file_id) AND f.until IS NULL AND NOT EXISTS(
        SELECT FROM jsonb_to_recordset(fields) n(pipeline text,collection text,id text,path text[],kind text,value jsonb)
        WHERE (f.pipeline,f.collection,f.native_id,f.path,f.kind)=(n.pipeline,n.collection,n.id,n.path,n.kind)
            AND f.value IS NOT DISTINCT FROM CASE n.kind WHEN 'scalar' THEN coalesce(n.value,'null') END);
    INSERT INTO webos_crm.field_fact(subject,item,pipeline,collection,native_id,path,since,kind,value)
    SELECT who,file_id,n.pipeline,n.collection,n.id,n.path,edition,n.kind,CASE n.kind WHEN 'scalar' THEN coalesce(n.value,'null') END
    FROM jsonb_to_recordset(fields) n(pipeline text,collection text,id text,path text[],kind text,value jsonb)
    WHERE NOT EXISTS(SELECT FROM webos_crm.field_fact f
        WHERE (f.subject,f.item,f.pipeline,f.collection,f.native_id,f.path)=(who,file_id,n.pipeline,n.collection,n.id,n.path) AND f.until IS NULL);
END;
$$;

CREATE FUNCTION webos_crm.apply_attachments(who text,file_id uuid,site text,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE file record; checksum text; raw bytea; digests jsonb:='{}';
BEGIN
    FOR file IN
        WITH refs AS (
            SELECT value AS a FROM jsonb_array_elements(doc#>'{backup,attachments}')
            UNION ALL
            SELECT value->'record' FROM jsonb_array_elements(doc->'trash') WHERE value->>'kind'='attachment'
            UNION ALL
            SELECT value FROM jsonb_array_elements(doc#>'{restorePoint,data,attachments}')
        ), paths AS (
            SELECT a->>'path' AS path,array_agg(DISTINCT a->'size') AS sizes,bool_and(jsonb_typeof(a->'path')='string') AS typed
            FROM refs GROUP BY a->>'path')
        SELECT k AS name,v AS encoded,p.path,p.sizes,p.typed FROM jsonb_each(doc->'files') f(k,v) FULL JOIN paths p ON p.path=f.k
    LOOP
        IF file.name IS NULL OR file.path IS NULL OR file.typed IS DISTINCT FROM true
            OR file.path !~ '^attachments/[A-Za-z0-9][A-Za-z0-9._-]*$' OR strpos(file.path,'..')>0
            OR octet_length(file.path)>240 OR cardinality(file.sizes) IS DISTINCT FROM 1
            OR jsonb_typeof(file.encoded) IS DISTINCT FROM 'string' THEN
            RAISE EXCEPTION 'Invalid, missing or unreferenced CRM attachment';
        END IF;
        raw:=decode(file.encoded#>>'{}','base64');
        IF octet_length(raw)>26214400 OR file.sizes[1] IS DISTINCT FROM to_jsonb(octet_length(raw))
            OR replace(encode(raw,'base64'),chr(10),'') IS DISTINCT FROM file.encoded#>>'{}' THEN
            RAISE EXCEPTION 'CRM attachment size or encoding differs';
        END IF;
        checksum:=encode(sha256(raw),'hex');
        INSERT INTO webos_files.content(bytes) VALUES(raw) ON CONFLICT(digest) DO NOTHING;
        IF NOT EXISTS(SELECT FROM webos_files.content c WHERE c.digest=checksum AND c.bytes=raw) THEN
            RAISE EXCEPTION 'CRM attachment digest does not identify these bytes';
        END IF;
        digests:=jsonb_set(digests,ARRAY[file.path],to_jsonb(checksum));
    END LOOP;
    UPDATE webos_crm.attachment_path p SET until=edition
    WHERE (p.subject,p.item,p.pipeline)=(who,file_id,site) AND p.until IS NULL AND p.digest IS DISTINCT FROM digests->>p.path;
    INSERT INTO webos_crm.attachment_path(subject,item,pipeline,path,since,digest)
    SELECT who,file_id,site,k,edition,v FROM jsonb_each_text(digests) f(k,v)
    WHERE NOT EXISTS(SELECT FROM webos_crm.attachment_path p
        WHERE (p.subject,p.item,p.pipeline,p.path)=(who,file_id,site,k) AND p.until IS NULL);
END;
$$;

CREATE FUNCTION webos_crm.write_native(who text,file_id uuid,edition bigint,doc jsonb)
RETURNS void LANGUAGE plpgsql SET search_path=pg_catalog AS $$
DECLARE pipeline record; profile jsonb; site text; sites jsonb; ids text[]:=ARRAY[]::text[];
    names text[]:=ARRAY[]::text[]; members jsonb; parts jsonb; previous text;
BEGIN
    IF jsonb_typeof(doc) IS DISTINCT FROM 'object' OR doc->>'app' IS DISTINCT FROM 'crm'
        OR doc->'version' IS DISTINCT FROM '1'::jsonb
        OR (doc ? 'projectId' AND (jsonb_typeof(doc->'projectId') IS DISTINCT FROM 'string' OR doc->>'projectId'=''))
        OR (doc ? 'pipelines' AND jsonb_typeof(doc->'pipelines') IS DISTINCT FROM 'array') THEN
        RAISE EXCEPTION 'Invalid CRM project';
    END IF;
    SELECT f.value#>>'{}' INTO previous FROM webos_crm.field_fact f
        WHERE (f.subject,f.item,f.pipeline,f.collection,f.native_id,f.path)=(who,file_id,'','project','',ARRAY['projectId']) AND f.until IS NULL;
    IF previous IS NOT NULL AND previous IS DISTINCT FROM doc->>'projectId' THEN RAISE EXCEPTION 'CRM project identifier changed'; END IF;
    sites:=coalesce(doc->'pipelines','[]');
    IF (doc ? 'pipeline' OR jsonb_array_length(sites)>0) AND jsonb_typeof(doc->'pipeline') IS DISTINCT FROM 'object' THEN
        RAISE EXCEPTION 'CRM primary pipeline profile required';
    END IF;
    IF EXISTS(SELECT FROM jsonb_array_elements(sites) e WHERE jsonb_typeof(e) IS DISTINCT FROM 'object'
        OR e-ARRAY['document','pipeline']<>'{}' OR NOT (e ?& ARRAY['pipeline','document'])) THEN
        RAISE EXCEPTION 'Invalid CRM secondary pipeline';
    END IF;
    members:=jsonb_build_array(jsonb_build_object('pipeline','','collection','project','native_id','','slot',0,
        'datum',jsonb_build_object('hasPipelines',doc ? 'pipelines')||CASE WHEN doc ? 'projectId'
            THEN jsonb_build_object('projectId',doc->'projectId') ELSE '{}' END));
    FOR pipeline IN SELECT doc->'pipeline' AS profile,doc-ARRAY['app','version','projectId','pipeline','pipelines'] AS book,0 AS pos
        UNION ALL SELECT e->'pipeline',e->'document',n::integer FROM jsonb_array_elements(sites) WITH ORDINALITY a(e,n)
    LOOP
        profile:=pipeline.profile;
        site:=coalesce(profile->>'id','');
        PERFORM webos_crm.check_pipeline(pipeline.book);
        IF profile IS NOT NULL THEN
            IF jsonb_typeof(profile) IS DISTINCT FROM 'object' OR profile-ARRAY['id','name','zone','currency']<>'{}'
                OR jsonb_typeof(profile->'id') IS DISTINCT FROM 'string' OR octet_length(site) NOT BETWEEN 1 AND 240 OR site=ANY(ids)
                OR jsonb_typeof(profile->'name') IS DISTINCT FROM 'string' OR length(trim(profile->>'name')) NOT BETWEEN 1 AND 80
                OR lower(trim(profile->>'name'))=ANY(names)
                OR NOT EXISTS(SELECT FROM pg_timezone_names WHERE name=profile->>'zone')
                OR profile->>'currency' IS NULL OR profile->>'currency' NOT IN ('USD','EUR','GBP','CAD','AUD','INR','JPY','BRL','CHF','SEK')
                OR profile->'currency' IS DISTINCT FROM pipeline.book#>'{backup,settings,currency}' THEN
                RAISE EXCEPTION 'Invalid CRM pipeline name, calendar or currency';
            END IF;
            ids:=array_append(ids,site);
            names:=array_append(names,lower(trim(profile->>'name')));
        END IF;
        members:=members||jsonb_build_array(jsonb_build_object('pipeline',site,'collection','profile','native_id','',
            'slot',pipeline.pos,'datum',coalesce(profile-ARRAY['id','currency'],'null')));
        SELECT coalesce(jsonb_agg(to_jsonb(m)||jsonb_build_object('pipeline',site)),'[]') INTO parts FROM webos_crm.members(pipeline.book) m;
        members:=members||parts;
        INSERT INTO webos_crm.partition_key VALUES(who,file_id,site) ON CONFLICT DO NOTHING;
        PERFORM webos_crm.apply_attachments(who,file_id,site,edition,pipeline.book);
    END LOOP;
    UPDATE webos_crm.attachment_path p SET until=edition WHERE (p.subject,p.item)=(who,file_id) AND p.until IS NULL
        AND p.pipeline<>ALL(CASE WHEN cardinality(ids)=0 THEN ARRAY[''] ELSE ids END);
    PERFORM webos_crm.apply_members(who,file_id,edition,members);
EXCEPTION WHEN data_exception OR integrity_constraint_violation OR raise_exception THEN
    RAISE EXCEPTION 'Invalid CRM project: %',SQLERRM USING ERRCODE='22023';
END;
$$;

CREATE FUNCTION webos_crm.read_native(who text,file_id uuid,edition bigint)
RETURNS jsonb LANGUAGE plpgsql STABLE SET search_path=pg_catalog AS $$
DECLARE pipeline record; book jsonb; primary_book jsonb; profile jsonb; envelope jsonb; extra jsonb:='[]';
BEGIN
    WITH facts AS MATERIALIZED (
        SELECT f.pipeline,f.collection,f.native_id,max(cardinality(f.path)) AS depth,
            jsonb_agg(jsonb_build_object('path',f.path,'kind',f.kind,'value',f.value)) AS nodes
        FROM webos_crm.field_fact f WHERE (f.subject,f.item)=(who,file_id)
            AND f.since<=edition AND (f.until IS NULL OR f.until>edition)
        GROUP BY f.pipeline,f.collection,f.native_id
    )
    SELECT webos_crm.rebuild(nodes,depth) INTO STRICT envelope FROM facts WHERE collection='project';

    FOR pipeline IN
        WITH facts AS MATERIALIZED (
            SELECT f.pipeline,f.collection,f.native_id,max(cardinality(f.path)) AS depth,
                jsonb_agg(jsonb_build_object('path',f.path,'kind',f.kind,'value',f.value)) AS nodes
            FROM webos_crm.field_fact f WHERE (f.subject,f.item)=(who,file_id) AND f.collection<>'project'
                AND f.since<=edition AND (f.until IS NULL OR f.until>edition)
            GROUP BY f.pipeline,f.collection,f.native_id
        ), members AS (
            SELECT f.pipeline,f.collection,f.native_id,p.slot,webos_crm.rebuild(f.nodes,f.depth) AS body
            FROM facts f JOIN webos_crm.record_position p USING (pipeline,collection,native_id)
            WHERE (p.subject,p.item)=(who,file_id) AND p.since<=edition AND (p.until IS NULL OR p.until>edition)
        ), groups AS (
            SELECT m.pipeline,m.collection,
                CASE WHEN (m.native_id='') THEN (jsonb_agg(m.body)->0)
                     ELSE jsonb_agg(m.body||jsonb_build_object('id',m.native_id) ORDER BY m.slot) END AS value,
                min(m.slot) AS first
            FROM members m GROUP BY m.pipeline,m.collection,(m.native_id='')
        )
        SELECT g.pipeline AS id,jsonb_object_agg(g.collection,g.value) AS records
        FROM groups g GROUP BY g.pipeline ORDER BY min(g.first) FILTER(WHERE g.collection='profile')
    LOOP
        WITH collections AS (
            SELECT jsonb_object_agg(k,coalesce(pipeline.records->('live.'||k),'[]')) AS active,
                jsonb_object_agg(k,coalesce(pipeline.records->('checkpoint.'||k),'[]')) AS checkpoint
            FROM unnest(webos_crm.collections()) k
        ), files AS (
            SELECT coalesce(jsonb_object_agg(p.path,replace(encode(c.bytes,'base64'),chr(10),'')),'{}') AS body
            FROM webos_crm.attachment_path p JOIN webos_files.content c USING(digest)
            WHERE (p.subject,p.item,p.pipeline)=(who,file_id,pipeline.id)
                AND p.since<=edition AND (p.until IS NULL OR p.until>edition)
        )
        SELECT jsonb_build_object('backup',pipeline.records->'backup'||active||
             jsonb_build_object('app','crm','version',1,'settings',pipeline.records->'settings'),
            'trash',coalesce(pipeline.records->'trash','[]'),
            'restorePoint',CASE WHEN pipeline.records->'checkpoint'='null' THEN 'null'::jsonb
                 ELSE pipeline.records->'checkpoint'||jsonb_build_object('data',pipeline.records->'checkpoint.backup'||checkpoint||
                     jsonb_build_object('app','crm','version',1,'settings',pipeline.records->'checkpoint.settings')) END,
            'files',files.body) INTO book FROM collections,files;
        profile:=pipeline.records->'profile';
        IF profile<>'null' THEN profile:=profile||jsonb_build_object('id',pipeline.id,'currency',book#>'{backup,settings,currency}'); END IF;
        IF primary_book IS NULL THEN
            primary_book:=book||CASE WHEN profile<>'null' THEN jsonb_build_object('pipeline',profile) ELSE '{}' END;
        ELSE
            extra:=extra||jsonb_build_array(jsonb_build_object('pipeline',profile,'document',book));
        END IF;
    END LOOP;
    RETURN primary_book||(envelope-'hasPipelines')||jsonb_build_object('app','crm','version',1)
        ||CASE WHEN envelope->'hasPipelines'='true' THEN jsonb_build_object('pipelines',extra) ELSE '{}' END;
END;
$$;

-- Current projection for audits and local integration. History remains keyed
-- by the accepted Files revision in field_fact.
CREATE VIEW webos_crm.current_stage_events AS
    SELECT s.subject,s.item,s.pipeline,s.native_id AS deal_id,s.path[2]::integer+1 AS event_position,
        s.value#>>'{}' AS stage,(t.value#>>'{}')::numeric AS occurred_ms
    FROM webos_crm.field_fact s JOIN webos_crm.field_fact t USING(subject,item,pipeline,collection,native_id)
    WHERE s.collection='live.deals' AND s.until IS NULL AND t.until IS NULL AND cardinality(s.path)=3
        AND s.path[1]='stageHistory' AND s.path[3]='stage' AND t.path=ARRAY['stageHistory',s.path[2],'at'];
CREATE VIEW webos_crm.native_editions AS
    SELECT r.subject AS owner_subject,r.id AS item,r.ordinal,f.value#>>'{}' AS document_key
    FROM webos_files.revision r LEFT JOIN webos_crm.field_fact f ON (f.subject,f.item,f.pipeline,f.collection,f.native_id,f.path)=
        (r.subject,r.id,'','project','',ARRAY['projectId']) AND f.since<=r.ordinal AND (f.until IS NULL OR f.until>r.ordinal)
    WHERE r.codec='crm/1-json-1';

INSERT INTO webos_files.project_codec VALUES('crm/1-json-1','crm','webos_crm','write_native','read_native');
INSERT INTO webos_files.project_extension VALUES('.crmpipeline','crm/1-json-1');
INSERT INTO webos_teams.document_format VALUES('crm','.crmpipeline','webos_crm.native_editions'::regclass);
INSERT INTO webos_teams.command VALUES('crm','crm.read-project'),('crm','crm.edit-project');
REVOKE ALL ON ALL FUNCTIONS IN SCHEMA webos_crm FROM PUBLIC;
COMMIT;
