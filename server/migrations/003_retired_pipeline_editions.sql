BEGIN;

-- The Team archive, signed submissions and addressed exchanges pin accepted
-- Files editions. Local stage events remain part of their own pipeline.
CREATE FUNCTION webos_crm.purge_unreferenced_editions(who text,file_id uuid,kept bigint[])
RETURNS TABLE(ordinals bigint[],attachments text[],pending boolean)
LANGUAGE plpgsql SET search_path=pg_catalog SET jit=off AS $$
DECLARE prior_digests text[];
BEGIN
    SELECT array_agg(r.ordinal ORDER BY r.ordinal) INTO ordinals FROM webos_files.revision r
    WHERE (r.subject,r.id)=(who,file_id) AND NOT r.ordinal=ANY(kept);
    pending:=false;
    IF ordinals IS NULL THEN RETURN NEXT; RETURN; END IF;
    SELECT array_agg(DISTINCT a.digest) INTO prior_digests
    FROM webos_crm.attachment_path a WHERE (a.subject,a.item)=(who,file_id);

    PERFORM webos_files.prune_temporal_periods('webos_crm.record_position',who,file_id,kept);
    PERFORM webos_files.prune_temporal_periods('webos_crm.field_fact',who,file_id,kept);
    PERFORM webos_files.prune_temporal_periods('webos_crm.attachment_path',who,file_id,kept);

    DELETE FROM webos_crm.record_key k WHERE (k.subject,k.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM webos_crm.record_position p
          WHERE (p.subject,p.item,p.pipeline,p.collection,p.native_id)=(k.subject,k.item,k.pipeline,k.collection,k.native_id))
      AND NOT EXISTS(SELECT FROM webos_crm.field_fact f
          WHERE (f.subject,f.item,f.pipeline,f.collection,f.native_id)=(k.subject,k.item,k.pipeline,k.collection,k.native_id));
    DELETE FROM webos_crm.partition_key k WHERE (k.subject,k.item)=(who,file_id)
      AND NOT EXISTS(SELECT FROM webos_crm.record_key r WHERE (r.subject,r.item,r.pipeline)=(k.subject,k.item,k.pipeline))
      AND NOT EXISTS(SELECT FROM webos_crm.attachment_path a WHERE (a.subject,a.item,a.pipeline)=(k.subject,k.item,k.pipeline));

    SELECT array_agg(digest) INTO attachments FROM unnest(prior_digests) AS b(digest)
    WHERE NOT EXISTS(SELECT FROM webos_crm.attachment_path a WHERE (a.subject,a.item,a.digest)=(who,file_id,b.digest));
    RETURN NEXT;
END;
$$;

CREATE FUNCTION webos_crm.purge_private_project(who text,file_id uuid) RETURNS text[]
LANGUAGE sql SET search_path=pg_catalog AS $$
    SELECT r.attachments FROM webos_crm.purge_unreferenced_editions(who,file_id,'{}') r
$$;

REVOKE ALL ON FUNCTION webos_crm.purge_private_project(text,uuid),
    webos_crm.purge_unreferenced_editions(text,uuid,bigint[]) FROM PUBLIC;
INSERT INTO webos_files.private_project_cleanup(app,function_schema,function_name,edition_function,capture_full_project)
VALUES('crm','webos_crm','purge_private_project','purge_unreferenced_editions',false);

COMMIT;
