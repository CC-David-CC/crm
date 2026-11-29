import { CURRENCIES, pipelineSummary } from '../lib/pipelines.js';
import { guardFormula, toCSV } from '../lib/csv.js';
import { formatMoney } from '../lib/util.js';
import { el } from './dom.js';
import { downloadFile } from './download.js';
import { openModal } from './modal.js';
import { toast } from './toast.js';

const field = (name, control) => el('label.field', {}, el('span.field-label', {}, name), control);

export function pipelineTools(stores, active, { switchPipeline, savePipeline }) {
  const profile = active.profile;
  const index = String(stores.indexOf(active));
  const picker = el('select.select', { 'aria-label': 'CRM pipeline' }, stores.map((item, i) =>
    el('option', { value: String(i), selected: String(i) === index }, item.profile?.name ?? 'Default pipeline')));
  picker.addEventListener('change', async () => {
    const next = stores[Number(picker.value)];
    picker.value = index;
    if (!next || next === active) return;
    picker.disabled = true;
    try { await switchPipeline(next); }
    catch (error) { toast(error.message || 'Couldn’t switch pipelines.', { icon: 'alert' }); }
    finally { picker.disabled = false; }
  });
  return el('div.pipeline-tools', { 'aria-label': 'CRM pipelines' },
    picker,
    profile && el('span.muted.small', {}, `${profile.zone} · ${profile.currency}`),
    el('button.btn.btn-ghost', { type: 'button', onclick: () => editPipeline(active, active, savePipeline) },
      profile ? 'Rename pipeline' : 'Name pipeline'),
    stores[0].profile && el('button.btn.btn-ghost', { type: 'button', onclick: () => editPipeline(null, active, savePipeline) }, 'Add pipeline'),
    stores.length > 1 && el('button.btn.btn-ghost', { type: 'button', onclick: () => report(stores) }, 'Pipeline report'));
}

function editPipeline(existing, active, savePipeline) {
  const profile = existing?.profile;
  const currency = el('select.select', { name: 'pipeline-currency' }, CURRENCIES.map((code) =>
    el('option', { value: code, selected: code === active.settings.currency }, code)));
  const name = el('input.input', { name: 'pipeline-name', required: true, maxLength: 80, value: profile?.name ?? '' });
  const zone = el('input.input', { name: 'pipeline-zone', required: true, readOnly: Boolean(profile),
    value: profile?.zone ?? Intl.DateTimeFormat().resolvedOptions().timeZone });
  const error = el('p.field-error', { role: 'alert', hidden: true });
  const save = el('button.btn.btn-primary', { type: 'submit' }, 'Save pipeline');
  const form = el('form.pipeline-form', {},
    field('Pipeline name', name), field('Time zone', zone),
    existing ? el('p.small.muted', {}, `Pipeline currency: ${existing.settings.currency}`) : field('Currency', currency),
    !profile && el('p.small.muted', {}, 'The time zone and currency stay fixed after setup.'),
    error, save);
  const modal = openModal({ title: profile ? 'Rename pipeline' : existing ? 'Name the default pipeline' : 'Add pipeline', content: form });
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    save.disabled = true;
    try {
      await savePipeline(existing, { name: name.value, zone: zone.value, currency: currency.value });
      modal.close();
    } catch (failure) {
      error.textContent = failure.message;
      error.hidden = false;
      save.disabled = false;
    }
  });
}

function report(stores) {
  const at = new Date();
  const rows = stores.map((item) => pipelineSummary(item, at));
  const headings = ['Pipeline', 'Time zone', 'Local date', 'Currency', 'Open deals', 'Open value',
    'Weighted value', 'Won this month', 'Won contract value', 'Pending follow-ups', 'Overdue'];
  const fields = (row, money) => [row.name, row.zone, row.date, row.currency, row.openCount,
    money(row.openValue, row.currency), money(row.weighted, row.currency), row.wonCount,
    money(row.wonValue, row.currency), row.pending, row.overdue];
  const table = el('table.data-table', {},
    el('thead', {}, el('tr', {}, headings.map((label) => el('th', { scope: 'col' }, label)))),
    el('tbody', {}, rows.map((row) => {
      const [name, ...values] = fields(row, formatMoney);
      return el('tr', {}, el('th', { scope: 'row' }, name), values.map((value) => el('td', {}, value)));
    })));
  const exportButton = el('button.btn.btn-primary', { type: 'button', onclick: () => {
    const data = rows.map((row) => fields(row, (amount) => amount.toFixed(2)));
    downloadFile('crm-pipeline-report.csv', '\ufeff' + toCSV([headings,
      ...data.map((row) => [guardFormula(row[0]), ...row.slice(1)])]), 'text/csv');
  } }, 'Download pipeline CSV');
  openModal({ title: 'Pipeline report', wide: true, content: el('div.pipeline-form', {},
    el('p.muted.small', {}, 'Won totals use each pipeline’s local month. Amounts stay in their recorded currencies.'),
    el('div.table-wrap', { tabindex: 0, 'aria-label': 'Pipeline totals' }, table), exportButton) });
}
