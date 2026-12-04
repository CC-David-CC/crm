# CRM for WebOS

Keep leads, companies, deals, follow-ups, and notes in one sales project. Open **Management → Client Services → CRM** to track contacts and move opportunities through your pipeline.

Name the default pipeline and add a pipeline for each location that needs its own calendar and currency. Each keeps its own contacts, deals, follow-ups, and files. All pipelines save in one editable project. **Pipeline report** compares them and exports a CSV with the original currencies.

Signed in, use **Save**, **Save as** and **Open** in CRM. PostgreSQL keeps the accepted pipeline records and history for your workspace. **Download** exports a portable `.crmpipeline` with its attachments. **Import** opens a portable project as an editable draft. Existing `.crmpipeline` entries in **My files** still open in CRM. Use **Team projects** to share a saved pipeline with a member of the same business. In Anon, use temporary **My files** for the life of your guest session.

With Node 24.22.3, run `npm ci`, `npm test -- --maxWorkers=2`, and `npm run build`. The JavaScript editor mounts in the WebOS Desktop document host. [Integration and review notes](WEBOS.md)

[Original HeyPuter source revision](https://github.com/HeyPuter/everything/tree/4942b165249ac1bec4109063cee242824877309e/src/crm) · [MIT license](LICENSE) · [Third-party notices](public/legal)
