/**
 * The "Email…" flow on lead and deal pages, and the template editor
 * Settings uses.
 *
 * Pick a template (or start blank), preview it with the merge fields
 * filled from the record and edit freely, hand the draft to the user's
 * own mail client via mailto:, then offer to log it as an email activity
 * - which feeds last-contacted and going-cold without manual bookkeeping.
 */

import { el } from './dom.js';
import { icon } from './icons.js';
import { openModal } from './modal.js';
import { toast } from './toast.js';
import { store } from '../lib/store.js';
import {
  MERGE_FIELDS, fillTemplate, templateContext, buildMailto,
} from '../lib/templates.js';
import { maybeNudgeNextStep } from './nudge.js';
import { wireForm } from './forms.js';
import { requiredMark } from './bits.js';
import { todayISO } from '../lib/util.js';

/* ---------- template editor (Settings) ---------- */

export function openTemplateForm(template = null, { onSaved = null } = {}) {
  const name = el('input.input', {
    type: 'text', value: template?.name || '', required: true, maxlength: 80,
    id: 'tpl-name', placeholder: 'e.g. Proposal follow-up', autocomplete: 'off',
  });
  const subject = el('input.input', {
    type: 'text', value: template?.subject || '', maxlength: 200,
    id: 'tpl-subject', placeholder: 'e.g. Next steps for {{company}}', autocomplete: 'off',
  });
  const body = el('textarea.input.textarea', {
    rows: 8, value: template?.body || '', id: 'tpl-body',
    placeholder: 'Hi {{firstName}},\n\n…',
  });

  /* Merge-field chips insert at the caret of whichever text field was
     last in use, so building a template never means typing braces. */
  let target = body;
  for (const field of [subject, body]) {
    field.addEventListener('focus', () => { target = field; });
  }
  const chips = el('div.chip-row.tpl-chips', {}, MERGE_FIELDS.map((f) =>
    el('button.filter-chip', {
      type: 'button',
      title: `Insert ${f.token}`,
      onclick: () => {
        const at = target.selectionStart ?? target.value.length;
        target.setRangeText(f.token, at, target.selectionEnd ?? at, 'end');
        target.focus();
      },
    }, f.label)));

  const form = el('form.form', {},
    el('div.field', {},
      el('label.field-label', { for: 'tpl-name' }, 'Template name', requiredMark()), name),
    el('div.field', {}, el('label.field-label', { for: 'tpl-subject' }, 'Subject'), subject),
    el('div.field', {},
      el('label.field-label', { for: 'tpl-body' }, 'Body'),
      body,
      el('p.field-hint', {}, 'Click to insert a merge field. It fills from the lead or deal when you use the template:'),
      chips
    ),
    el('div.form-actions', {},
      el('div.grow'),
      el('button.btn.btn-primary', { type: 'submit' }, template ? 'Save changes' : 'Add template')
    )
  );

  const modal = openModal({ title: template ? 'Edit template' : 'New email template', content: form, guardUnsaved: true });

  // The same wiring every other form in the app uses, for the same reason:
  // it disables the submit button before awaiting the save, so a second
  // click (or Enter) while the write is in flight can't file a second copy.
  wireForm(form, async () => {
    const data = { name: name.value.trim(), subject: subject.value.trim(), body: body.value };
    const saved = template
      ? await store.updateTemplate(template.id, data)
      : await store.addTemplate(data);
    modal.close();
    toast(template ? 'Template updated' : 'Template added');
    onSaved?.(saved);
  });
  return modal;
}
