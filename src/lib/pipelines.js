import { pipelineValue, weightedPipeline } from './forecast.js';
import { contractValue } from './recurring.js';
import { round2, todayISO, uid } from './util.js';

export const CURRENCIES = ['USD', 'EUR', 'GBP', 'CAD', 'AUD', 'INR', 'JPY', 'BRL', 'CHF', 'SEK'];

export function pipelineProfile({ name, zone, currency }, id = uid()) {
  if (typeof id !== 'string' || !id || typeof name !== 'string' || !name.trim() || name.trim().length > 80) {
    throw Error('Enter a pipeline name of up to 80 characters.');
  }
  if (typeof zone !== 'string' || !/^(?:UTC|[a-z_]+(?:\/[a-z0-9_+.-]+)+)$/i.test(zone)) {
    throw Error('Enter an IANA time zone such as America/Los_Angeles or Asia/Tokyo.');
  }
  try { new Intl.DateTimeFormat(undefined, { timeZone: zone }); }
  catch { throw Error('That time zone is not recognized.'); }
  if (!CURRENCIES.includes(currency)) throw Error('Choose a supported pipeline currency.');
  return { id, name: name.trim(), zone, currency };
}

export function projectPipelines(doc) {
  if (!doc) return [{ profile: null, document: null }];
  const nested = doc.pipelines === undefined ? [] : doc.pipelines;
  if (!Array.isArray(nested) || (nested.length && !doc.pipeline)) throw Error('Invalid CRM pipeline list.');
  const ids = new Set();
  const names = new Set();
  function read(profile, document) {
    if (!profile || typeof profile.id !== 'string' || ids.has(profile.id)) throw Error('Missing or duplicate pipeline identifier.');
    const checked = pipelineProfile(profile, profile.id);
    const name = checked.name.toLowerCase();
    if (names.has(name)) throw Error('Duplicate pipeline name.');
    if (document.backup?.settings?.currency !== checked.currency) throw Error('Pipeline and backup currencies differ.');
    ids.add(checked.id);
    names.add(name);
    return checked;
  }
  return [
    { profile: doc.pipeline === undefined ? null : read(doc.pipeline, doc), document: doc },
    ...nested.map((entry) => {
      if (!entry?.document || entry.document.pipelines !== undefined || entry.document.pipeline !== undefined) {
        throw Error('Invalid nested CRM pipeline.');
      }
      return { profile: read(entry.pipeline, entry.document), document: entry.document };
    }),
  ];
}

export function pipelineSummary(store, at = new Date()) {
  const { profile, deals } = store;
  const date = todayISO(at, profile.zone);
  const month = date.slice(0, 7);
  const won = deals.filter((deal) => deal.stage === 'won' && Number.isFinite(deal.closedAt)
    && todayISO(new Date(deal.closedAt), profile.zone).startsWith(month));
  const openCount = deals.filter((deal) => !['won', 'lost'].includes(deal.stage)).length;
  return {
    ...profile, date, openCount, wonCount: won.length,
    wonValue: round2(won.reduce((sum, deal) => sum + contractValue(deal), 0)),
    openValue: pipelineValue(deals),
    weighted: weightedPipeline(deals, store.settings.stageProbabilities, store.stages()),
    pending: store.tasks.filter((task) => !task.done).length,
    overdue: store.tasks.filter((task) => !task.done && task.due < date).length,
  };
}
