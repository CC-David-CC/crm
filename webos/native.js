import '../src/styles/index.css';
import { Store, useStore } from '../src/lib/store.js';
import { createWorkspace, useWorkspace } from '../src/lib/workspace.js';
import { isAppFilePath } from '../src/lib/files.js';
import { useWorkspaceCalendar } from '../src/lib/util.js';
import { validateCrmProject } from '../src/lib/project.js';
import { pipelineProfile, projectPipelines } from '../src/lib/pipelines.js';
import { applyTheme } from '../src/ui/theme.js';
import { mountShell } from '../src/ui/shell.js';
import { pipelineTools } from '../src/ui/pipelines.js';
import { clearWorkspaceToasts } from '../src/ui/toast.js';

function attachments(backup, trash, restorePoint) {
  const refs = [...backup.attachments, ...trash.filter((entry) => entry.kind === 'attachment').map((entry) => entry.record),
    ...(restorePoint?.data?.attachments || [])];
  if (refs.some((ref) => !isAppFilePath(ref.path))) throw Error('Invalid CRM attachment.');
  return refs;
}

async function preparePipeline(identity, codec, profile, document) {
  let files = new Map();
  if (document) {
    validateCrmProject(document);
    files = codec.unpack(attachments(document.backup, document.trash, document.restorePoint), document.files);
  }
  const workspace = createWorkspace(identity, document, files);
  const store = new Store(workspace);
  await store.init();
  if (!document && profile) await store.updateSettings({ currency: profile.currency });
  store.profile = profile;
  return { store, workspace };
}

async function snapshotPipeline({ store, workspace }, codec) {
  await store.settle();
  store.captureStageHistory();
  const backup = structuredClone(store.exportAll());
  const trash = structuredClone(store.trash);
  const restorePoint = structuredClone(store.backup);
  return { backup, trash, restorePoint,
    files: await codec.pack(attachments(backup, trash, restorePoint), (path) => workspace.files.read(path)) };
}

window.prepareWebOSProject = async (doc, identity, codec) => {
  const pipelines = [];
  for (const { profile, document } of projectPipelines(doc)) {
    pipelines.push(await preparePipeline(identity, codec, profile, document));
  }
  let active;
  let unmount;
  let dirty;

  function show(pipeline) {
    unmount?.();
    clearWorkspaceToasts();
    active = pipeline;
    useWorkspace(pipeline.workspace);
    useStore(pipeline.store);
    useWorkspaceCalendar(pipeline.store.profile?.zone);
    applyTheme(pipeline.store.settings.theme || 'system');
    history.replaceState(null, '', location.pathname + '#/leads');
    unmount = mountShell(document.querySelector('#app'),
      pipelineTools(pipelines.map(({ store }) => store), pipeline.store, { switchPipeline, savePipeline }));
  }

  async function switchPipeline(store) {
    await active.store.settle();
    show(pipelines.find((pipeline) => pipeline.store === store));
  }

  async function savePipeline(existing, fields) {
    const previous = existing?.profile;
    const profile = pipelineProfile({
      ...fields, zone: previous?.zone ?? fields.zone,
      currency: existing?.settings.currency ?? fields.currency,
    }, previous?.id);
    if (pipelines.some(({ store }) => store !== existing && store.profile?.name.toLowerCase() === profile.name.toLowerCase())) {
      throw Error('A pipeline with that name already exists.');
    }
    await active.store.settle();
    if (existing) {
      existing.profile = profile;
      show(pipelines.find(({ store }) => store === existing));
    } else {
      const pipeline = await preparePipeline(identity, codec, profile, null);
      pipelines.push(pipeline);
      pipeline.store.addEventListener('change', dirty);
      show(pipeline);
    }
    dirty();
  }

  return {
    activate(change) {
      dirty = change;
      for (const { store } of pipelines) store.addEventListener('change', dirty);
      show(pipelines[0]);
    },
    async snapshot() {
      const [primary, ...rest] = await Promise.all(pipelines.map(async (pipeline) => ({
        pipeline: pipeline.store.profile, document: await snapshotPipeline(pipeline, codec),
      })));
      return {
        ...primary.document,
        ...(primary.pipeline ? { pipeline: primary.pipeline } : {}),
        ...(rest.length ? { pipelines: rest } : {}),
      };
    },
  };
};
