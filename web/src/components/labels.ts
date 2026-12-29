import type { Annotation, FieldType } from '../sdk/types';

/** Annotation kind names shown in the comments panel and read by screen readers (English keys for t()). */
export const LABELS: Record<Annotation['kind'], string> = {
  highlight: 'Highlight', underline: 'Underline', strikeout: 'Strikeout', rect: 'Rectangle', ellipse: 'Ellipse',
  line: 'Line', arrow: 'Arrow', ink: 'Ink', freetext: 'Text', note: 'Note', stamp: 'Stamp', signature: 'Signature',
  distance: 'Distance', perimeter: 'Perimeter', area: 'Area', redact: 'Redaction mark',
};

/** Kinds of form fields. */
export const FIELD_LABELS: Record<FieldType, string> = {
  text: 'Text field', checkbox: 'Checkbox', radio: 'Radio button', select: 'Dropdown', listbox: 'List', signature: 'Signature field',
};

export const COLOR_LABELS = {
  yellow: 'Yellow', green: 'Green', lightBlue: 'Light blue', pink: 'Pink', red: 'Red', blue: 'Blue', black: 'Black', purple: 'Purple',
};
