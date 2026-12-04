# CRM PostgreSQL storage

The Files gateway uses the CRM codec for catalog projects and named `.crmpipeline` entries. The codec validates each pipeline and saves its accepted facts atomically with the revision. Open reconstructs the original editable document from the corresponding edition. The gateway uses existing account and Files permissions. The CRM schema grants the Files runtime no direct access to its relations.

## Keys and independent facts

- The file owner and item identify a project. Their pipeline key adds the native pipeline ID. Profiles carry a name, calendar and display position. Currency comes from that pipeline's settings. A named pipeline must use the same currency in both places in the wire document.
- Within a pipeline the collection and native record ID identify a membership. Profile and settings records have singleton keys. Active records, trash entries and the safety copy use distinct scopes. The accepted order of records is independent of their values.
- A field is keyed by its record and path. Objects and arrays have marker rows with no payload. Each scalar and ordered membership has its own row. A deal's contacts, tags, custom fields and stage events remain independent. A contact with several event rows produces no invented combinations. CRM's primary contact field is reconstructed from the first contact when the ordered list provides it. Older records can provide a primary contact directly.
- The server checks live and safety-copy references within their pipeline and their own backup. An attachment can name an owner in the live backup or the pipeline's trash. The pipeline path points to the original file digest. Two references can share one immutable byte sequence.

Positions, fields and attachment paths carry accepted revision intervals. A one-field edit adds one value and leaves unrelated facts in their existing intervals. The Files checksum verifies the reconstructed form of each accepted revision. No routine edit stores a serialized copy of the project.

## Product replay

In Management → Client Services → CRM, import the buyer-ticket story’s starter or reference pipeline and save it in CRM. Review the REPEAT-108 opportunity and the buyer it belongs to. Advance to Proposal, then move it back to Qualified when the buyer confirms the proposal was never sent. The history retains both actions. Save and reopen from a new session, and repeat after a service restart.

**Team projects** uses the standard business membership and project grants. A manager shares the whole project with a named worker. A read grant permits taking a private copy. An edit grant also permits submitting a current saved edition. A stale submission keeps the manager's newer edition and the worker's private copy. A customer-facing acknowledgment is a separate handoff from this shared team project.

## Account retirement

Migration 003 uses the existing Files cleanup and archive contracts. An explicit current Team read grant can preserve the exact current accepted project. Signed contributions and addressed handoffs preserve the precise editions they reference. Private stage histories, local drafts and safety-copy rows follow their owning pipeline edition. Cleanup trims period boundaries to retained revisions, removes unreferenced record keys and releases attachment bytes when no surviving reference uses them. A revoked Team grant ends further archival access. [Restricted-role retirement rehearsal](tests/native.py)
