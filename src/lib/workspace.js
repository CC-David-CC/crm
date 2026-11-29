const values=new Map(),docs=new Map();
let user;
const localRecords={async get(key){return values.get(key)??null;},async set(key,value){values.set(key,value);}};
const localFiles={async read(path){if(!docs.has(path))throw Error('Missing CRM attachment.');return docs.get(path);},
  async write(path,value){docs.set(path,value);},async delete(path){docs.delete(path);}};
export const recordStore=()=>import.meta.env?.PROD?localRecords:globalThis.puter.kv;
export const documentStore=()=>import.meta.env?.PROD?localFiles:globalThis.puter?.fs;
export const workspaceUser=()=>import.meta.env?.PROD?Promise.resolve(user):globalThis.puter.auth.getUser();
export function openWorkspace(identity,doc,blobs){
  user={username:identity.displayName,uuid:identity.owner};
  if(doc)for(const key of ['settings','companies','contacts','deals','activities','tasks','templates','attachments','trash','backup']){
    const value=key==='trash'?doc.trash:key==='backup'?doc.restorePoint:doc.backup[key];
    if(value!=null)values.set('crm:'+key+':v1',JSON.stringify(value));
  }
  for(const [path,blob] of blobs)docs.set(path,blob);
}
