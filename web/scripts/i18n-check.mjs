// Lists every translatable string in src/ and reports what each dictionary is missing.
//   node scripts/i18n-check.mjs            → summary
//   node scripts/i18n-check.mjs --missing  → also list the missing texts
//   node scripts/i18n-check.mjs --write    → sort the files and drop texts that are no longer used
//   node scripts/i18n-check.mjs --keys     → print all keys as JSON (for translators)
// Fails when a translation lacks a {placeholder}; with --strict also when one is missing.
import fs from 'node:fs';
import path from 'node:path';
import ts from 'typescript';
import { fileURLToPath } from 'node:url';

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), '..', 'src');
const files = [];
(function walk(d) {
  for (const f of fs.readdirSync(d)) {
    const p = path.join(d, f);
    if (fs.statSync(p).isDirectory()) { if (f !== 'i18n') walk(p); } else if (/\.tsx?$/.test(f)) files.push(p);
  }
})(root);

const keys = new Set();
const strings = (n) => {
  if (ts.isStringLiteralLike(n)) keys.add(n.text);
  else if (ts.isConditionalExpression(n)) { strings(n.whenTrue); strings(n.whenFalse); }
  else if (ts.isParenthesizedExpression(n)) strings(n.expression);
};
for (const file of files) {
  const sf = ts.createSourceFile(file, fs.readFileSync(file, 'utf8'), ts.ScriptTarget.Latest, true, file.endsWith('x') ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
  const visit = (n) => {
    if (ts.isCallExpression(n) && ts.isIdentifier(n.expression) && n.expression.text === 't' && n.arguments[0]) strings(n.arguments[0]);
    // Labels passed to t() through a variable: tool names and annotation-type names.
    if (ts.isPropertyAssignment(n) && ts.isStringLiteral(n.initializer)) {
      const name = n.name.getText(sf);
      const parent = n.parent?.parent?.parent;
      const owner = parent && ts.isVariableDeclaration(parent) ? parent.name.getText(sf) : '';
      if ((name === 'label' && /TOOLS/.test(owner)) || /LABELS/.test(n.parent?.parent?.getText(sf).slice(0, 0) + owner)) keys.add(n.initializer.text);
    }
    ts.forEachChild(n, visit);
  };
  visit(sf);
}
// LABELS object values (components/labels.ts)
const cp = fs.readFileSync(path.join(root, 'components/labels.ts'), 'utf8');
for (const m of cp.matchAll(/^\s*(?:\w+: '[^']*',?\s*)+$/gm)) for (const v of m[0].matchAll(/: '([^']*)'/g)) keys.add(v[1]);

const all = [...keys].sort();
if (process.argv.includes('--keys')) { console.log(JSON.stringify(all, null, 2)); process.exit(0); }
const dir = path.join(root, 'i18n');
const vars = (s) => [...s.matchAll(/\{\w+\}/g)].map((m) => m[0]).sort().join();
let missingTotal = 0, wrong = 0;
for (const file of fs.readdirSync(dir).filter((f) => f.endsWith('.json')).sort()) {
  const p = path.join(dir, file), have = JSON.parse(fs.readFileSync(p, 'utf8'));
  const missing = all.filter((k) => !have[k]), unused = Object.keys(have).filter((k) => !keys.has(k));
  missingTotal += missing.length;
  console.log(`${path.basename(file, '.json')}: ${all.length - missing.length}/${all.length} translated` + (unused.length ? `, ${unused.length} unused` : ''));
  if (process.argv.includes('--missing')) missing.forEach((k) => console.log('   - ' + k));
  for (const [k, v] of Object.entries(have)) {
    const problem = vars(k) !== vars(v) ? 'placeholders differ' : /^\s|\s$/.test(v) && !/^\s|\s$/.test(k) ? 'space at the end' : /…$/.test(k) && !/(…|\.\.\.)[)"»”]?$/.test(v) ? '… is missing' : '';
    if (problem) { wrong++; console.log(`   ! ${problem}: ${JSON.stringify(k)} → ${JSON.stringify(v)}`); }
  }
  if (process.argv.includes('--write')) fs.writeFileSync(p, JSON.stringify(Object.fromEntries(all.filter((k) => have[k]).map((k) => [k, have[k]])), null, 2) + '\n');
}
process.exit(wrong || (missingTotal && process.argv.includes('--strict')) ? 1 : 0);
