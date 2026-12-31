/**
 * Translations of the iOS and Android viewers. English texts are the keys, as in the web app (web/src/i18n).
 *
 * The keys are read from the code: every `tr("…")` and `trKey("…")` in Swift and Kotlin. A translation comes from
 * mobile/i18n/xx.json, or from the web app's xx.json when it has the same text. From these this script writes
 *   iOS      Sources/PDFStudioKit/Resources/xx.lproj/Localizable.strings
 *   Android  res/values(-xx)/pdfstudio_strings.xml and the table from English to resource, TranslationKeys.kt
 *
 *   node mobile/i18n/build.mjs            write the files
 *   node mobile/i18n/build.mjs --check    fail when a file is out of date or a translation is missing
 *   node mobile/i18n/build.mjs --missing  print the texts each language still needs
 */
import { createHash } from 'node:crypto';
import fs from 'node:fs';
import path from 'node:path';

const root = path.resolve(import.meta.dirname, '../..');
const at = (...p) => path.join(root, ...p);
const IOS = at('mobile/ios/PDFStudioKit/Sources/PDFStudioKit');
const ANDROID = at('mobile/android/pdfstudio/src/main');
const TABLE = path.join(ANDROID, 'java/com/pdfstudio/sdk/viewer/TranslationKeys.kt');
const mode = process.argv[2];

const LANGUAGES = fs.readdirSync(at('web/src/i18n')).filter((f) => f.endsWith('.json')).map((f) => f.slice(0, -5)).sort();
// Android's older codes and script qualifiers; iOS names Brazilian Portuguese in full.
const ANDROID_NAME = { id: 'in', 'zh-Hans': 'b+zh+Hans', 'zh-Hant': 'b+zh+Hant' };
const IOS_NAME = { pt: 'pt-BR' };

const read = (file) => (fs.existsSync(file) ? JSON.parse(fs.readFileSync(file, 'utf8')) : {});
const sources = (dir, end) => fs.readdirSync(dir, { recursive: true }).filter((f) => f.endsWith(end)).map((f) => path.join(dir, f)).filter((f) => f !== TABLE);

/** The texts in `tr("…")` and `trKey("…")`. Escapes are the ones Swift, Kotlin and JSON share. */
function keys(files) {
  const found = new Set();
  for (const file of files) {
    for (const [, text] of fs.readFileSync(file, 'utf8').matchAll(/\btr(?:Key)?\(\s*(?:\w+,\s*)?"((?:[^"\\]|\\.)*)"/g)) {
      if (/\\\(|(?<!\\)\$[\w{]/.test(text)) throw new Error(`${path.relative(root, file)}: "${text}" has a value in it. Use {name} and pass the value.`);
      found.add(JSON.parse(`"${text.replaceAll('\\$', '$').replaceAll("\\'", "'")}"`));
    }
  }
  return [...found].sort();
}
const ios = keys(sources(IOS, '.swift')), android = keys(sources(ANDROID, '.kt'));
const all = [...new Set([...ios, ...android])].sort();

const translations = Object.fromEntries(LANGUAGES.map((l) => [l, { ...read(at('web/src/i18n', `${l}.json`)), ...read(at('mobile/i18n', `${l}.json`)) }]));
const problems = [], missing = {};
const holes = (s) => (s.match(/\{\w+\}/g) ?? []).sort().join();
for (const l of LANGUAGES) {
  missing[l] = all.filter((k) => !translations[l][k]);
  if (missing[l].length) problems.push(`${l}: ${missing[l].length} texts have no translation`);
  for (const k of all) if (translations[l][k] && holes(k) !== holes(translations[l][k])) problems.push(`${l}: "${k}" and its translation name different values`);
  for (const k of Object.keys(read(at('mobile/i18n', `${l}.json`)))) if (!all.includes(k)) problems.push(`${l}: "${k}" is not used`);
}
if (mode === '--missing') {
  fs.writeFileSync(1, `${JSON.stringify(missing, null, 1)}\n`); // all of it, also into a pipe
  process.exit();
}

const files = new Map();
const quoted = (s) => JSON.stringify(s);
for (const l of ['en', ...LANGUAGES]) {
  const lines = ios.map((k) => [k, l === 'en' ? k : translations[l][k]]).filter(([, v]) => v).map(([k, v]) => `${quoted(k)} = ${quoted(v)};`);
  files.set(path.join(IOS, 'Resources', `${IOS_NAME[l] ?? l}.lproj`, 'Localizable.strings'), `/* Written by mobile/i18n/build.mjs */\n${lines.join('\n')}\n`);
}

const name = (k) => {
  const slug = k.toLowerCase().replace(/[^a-z0-9]+/g, '_').replace(/^_|_$/g, '').slice(0, 40).replace(/_$/, '');
  return `pdfstudio_${slug}_${createHash('sha256').update(k).digest('hex').slice(0, 4)}`;
};
const names = new Set(android.map(name));
if (names.size !== android.length) throw new Error('Two Android texts got the same resource name.');
const xml = (s) => s.replaceAll('\\', '\\\\').replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll("'", "\\'").replaceAll('"', '\\"').replaceAll('\n', '\\n').replace(/^([@?])/, '\\$1');
for (const l of ['en', ...LANGUAGES]) {
  const lines = android.map((k) => [k, l === 'en' ? k : translations[l][k]]).filter(([, v]) => v).map(([k, v]) => `    <string name="${name(k)}" formatted="false">${xml(v)}</string>`);
  files.set(path.join(ANDROID, 'res', l === 'en' ? 'values' : `values-${ANDROID_NAME[l] ?? l}`, 'pdfstudio_strings.xml'),
    `<?xml version="1.0" encoding="utf-8"?>\n<!-- Written by mobile/i18n/build.mjs -->\n<resources>\n${lines.join('\n')}\n</resources>\n`);
}
files.set(TABLE, `// Written by mobile/i18n/build.mjs
package com.pdfstudio.sdk.viewer

import com.pdfstudio.sdk.R

/** From the English text in the code to its string resource. */
internal val TRANSLATION_KEYS: Map<String, Int> = mapOf(
${android.map((k) => `    ${quoted(k).replaceAll('$', '\\$')} to R.string.${name(k)},`).join('\n')}
)
`);

for (const [file, text] of files) {
  if (mode === '--check') {
    if (!fs.existsSync(file) || fs.readFileSync(file, 'utf8') !== text) problems.push(`${path.relative(root, file)} is out of date: run node mobile/i18n/build.mjs`);
  } else {
    fs.mkdirSync(path.dirname(file), { recursive: true });
    fs.writeFileSync(file, text);
  }
}
console.log(`${ios.length} texts on iOS, ${android.length} on Android, ${all.length} in all, ${LANGUAGES.length} languages`);
if (problems.length) {
  console.log(problems.join('\n'));
  if (mode === '--check') process.exitCode = 1;
}
