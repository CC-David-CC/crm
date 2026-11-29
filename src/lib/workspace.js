let active;
export const recordStore = () => active.records;
export const documentStore = () => active.files;
export const workspaceUser = () => Promise.resolve(active?.user);
export function useWorkspace(workspace) { active = workspace; }

export function createWorkspace(identity, doc, blobs) {
  const values = new Map();
  const docs = new Map(blobs);
  if (doc) {
    for (const key of ['settings', 'companies', 'contacts', 'deals', 'activities', 'tasks', 'templates', 'attachments', 'trash', 'backup']) {
      const value = key === 'trash' ? doc.trash : key === 'backup' ? doc.restorePoint : doc.backup[key];
      if (value != null) values.set('crm:' + key + ':v1', JSON.stringify(value));
    }
  }
  return {
    user: { username: identity.displayName, uuid: identity.owner },
    records: {
      async get(key) { return values.get(key) ?? null; },
      async set(key, value) { values.set(key, value); },
    },
    files: {
      async read(path) {
        if (!docs.has(path)) throw Error('Missing CRM attachment.');
        return docs.get(path);
      },
      async write(path, value) { docs.set(path, value); },
      async delete(path) { docs.delete(path); },
    },
  };
}
