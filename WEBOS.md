# CRM on WebOS

This checkout uses src/crm and the root MIT license from HeyPuter/everything at 4942b165249ac1bec4109063cee242824877309e. The dependency lock and packaged dependency notices accompany it. Run npm ci, npm test -- --maxWorkers=2 --testTimeout=30000 and npm run build.

The .crmpipeline file holds the upstream backup with contacts, companies, opportunities, stage history, tasks, activity and templates. The file also carries the local trash, safety copy and referenced attachment bytes. The silo validates identifiers, lead relationships and its attachment paths. Its webos/index.mjs uses the shared Desktop project adapter and the Files gateway for signed-in project revisions. The viewer's mountFramedJsonProject runs the native store in an isolated document, and projectAttachments packs and restores files. Signed-in previews store CRM facts in PostgreSQL. Team projects allows scoped sharing of a saved project through existing WebOS business membership and project grants. External email delivery, AI drafting, notifications and cloud backups are separate candidates. [Storage and qualification](server/POSTGRES.md) Hiring overlaps pipeline management and Invoicing overlaps sales administration.

The native document loads the viewer’s project-frame-storage.js before its modules. The host mountFramedJsonProject gives that document private in-memory Web Storage and disables native IndexedDB.

## Physical phone replay

1. Open Management → Client Services → CRM, create a test lead and add a deal in Pipeline. Select the lead, enter a value and open the deal. Move it to the next open stage and attach a test document.
2. Save as CRM review, close and reopen with Open in a fresh sign-in. Check the holder, stage history and attachment. Move the deal forward again, save and reopen.
3. Keep an unsaved edit open while another session saves a newer revision. Attempt to save the older edit and confirm that the newer revision and your pending change both survive. Download the accepted project and import it as a new draft.
4. In Anon create a different lead, save and reopen the temporary pipeline, then confirm account files and the earlier guest file are absent in a fresh guest session.
