import '../src/styles/index.css';
import {store} from '../src/lib/store.js';
import {openWorkspace,documentStore} from '../src/lib/workspace.js';
import {isAppFilePath} from '../src/lib/files.js';
import {applyTheme} from '../src/ui/theme.js';
import {mountShell} from '../src/ui/shell.js';
import {validateCrmProject} from '../src/lib/project.js';
function attachments(backup,trash,restorePoint){
  const refs=[...backup.attachments,...trash.filter(e=>e.kind==='attachment').map(e=>e.record),...(restorePoint?.data?.attachments||[])];
  if(refs.some(r=>!isAppFilePath(r.path)))throw Error('Invalid CRM attachment.');
  return refs;
}
window.prepareWebOSProject=async(doc,identity,codec)=>{
  if(doc)validateCrmProject(doc);
  openWorkspace(identity,doc,doc?codec.unpack(attachments(doc.backup,doc.trash,doc.restorePoint),doc.files):new Map());
  await store.init();
  return {activate(change){applyTheme(store.settings.theme||'system');history.replaceState(null,'',location.pathname+'#/leads');
    mountShell(document.querySelector('#app'));store.addEventListener('change',change);},
    async snapshot(){const backup=structuredClone(store.exportAll()),trash=structuredClone(store.trash),restorePoint=structuredClone(store.backup);
      return {backup,trash,restorePoint,files:await codec.pack(attachments(backup,trash,restorePoint),p=>documentStore().read(p))};}
  };
};
