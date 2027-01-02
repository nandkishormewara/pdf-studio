import type { FieldProblem } from '../sdk/formRules';
import type { useT } from '../i18n';

/** What is wrong with a field, and what to enter instead. */
export function problemText(t: ReturnType<typeof useT>, p: Pick<FieldProblem, 'name' | 'kind' | 'label' | 'rules'>): string {
  const field = `\u2068${p.label || p.name}\u2069`; // its own direction, whatever language the sentence is in
  switch (p.kind) {
    case 'required': return t('{field}: this field is required.', { field });
    case 'number': return t('{field}: enter a number.', { field });
    case 'date': return t('{field}: enter a date as {format}.', { field, format: p.rules?.format?.kind === 'date' ? `\u2066${p.rules.format.pattern}\u2069` : '' });
    case 'min': return t('{field}: enter {n} or more.', { field, n: p.rules?.min ?? 0 });
    case 'max': return t('{field}: enter {n} or less.', { field, n: p.rules?.max ?? 0 });
  }
}
