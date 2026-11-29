const collections = ['companies', 'contacts', 'deals', 'activities', 'tasks', 'templates', 'attachments'];
const targets = { company: 'companies', contact: 'contacts', deal: 'deals' };

function idsFor(rows, name) {
  if (!Array.isArray(rows)) throw Error(`Invalid CRM ${name}.`);
  const ids = new Set();
  for (const row of rows) {
    if (typeof row?.id !== 'string' || !row.id || ids.has(row.id)) throw Error(`Invalid or duplicate CRM ${name} record.`);
    ids.add(row.id);
  }
  return ids;
}

function validateRecords(backup, trash, { strictAttachmentOwners = true } = {}) {
  if (backup?.app !== 'crm' || backup.version !== 1 || !backup.settings
    || typeof backup.settings !== 'object' || Array.isArray(backup.settings)) throw Error('Invalid CRM backup.');
  const known = Object.fromEntries(collections.map((key) => [key, idsFor(backup[key], key)]));
  const check = (value, key, label) => {
    if (value != null && !known[key].has(value)) throw Error(`Invalid CRM ${label} link.`);
  };
  for (const row of backup.contacts) check(row.companyId, 'companies', 'contact company');
  for (const row of backup.deals) {
    check(row.companyId, 'companies', 'deal company');
    check(row.contactId, 'contacts', 'deal contact');
    if (row.contacts !== undefined) {
      if (!Array.isArray(row.contacts) || (row.contacts[0]?.contactId ?? null) !== (row.contactId ?? null)) {
        throw Error('Invalid CRM primary deal contact.');
      }
      const contacts = row.contacts.map(({ contactId }) => ({ id: contactId }));
      for (const id of idsFor(contacts, 'deal contacts')) check(id, 'contacts', 'deal contact');
    }
  }
  for (const [key, rows] of [['activity', backup.activities], ['follow-up', backup.tasks]]) {
    for (const row of rows) {
      check(row.contactId, 'contacts', `${key} contact`);
      check(row.companyId, 'companies', `${key} company`);
      check(row.dealId, 'deals', `${key} deal`);
    }
  }
  if (strictAttachmentOwners) {
    for (const entry of trash) {
      const type = targets[entry.kind];
      if (type) known[type].add(entry.record.id);
    }
    for (const row of backup.attachments) {
      const owners = Object.entries(targets).filter(([kind]) => row[kind + 'Id'] != null);
      if (!owners.length) throw Error('Invalid CRM attachment owner.');
      for (const [kind, collection] of owners) check(row[kind + 'Id'], collection, 'attachment ' + kind);
    }
  }
}

export function validateCrmProject(doc) {
  idsFor(doc.trash, 'trash');
  for (const entry of doc.trash) {
    if (!['company', 'contact', 'deal', 'activity', 'task', 'template', 'attachment'].includes(entry.kind)
      || typeof entry.record?.id !== 'string' || !entry.record.id) throw Error('Invalid CRM trash record.');
  }
  validateRecords(doc.backup, doc.trash);
  if (doc.restorePoint) validateRecords(doc.restorePoint.data, doc.trash, { strictAttachmentOwners: false });
}
