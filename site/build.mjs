// Adds the pages in site/pages, the sitemap and the search details of the start page to a built web app.
// Only the public demo has them (.github/workflows/pages.yml), so apps that host the web app themselves don't.
//
//   node site/build.mjs web/dist https://example.github.io/pdf-studio/
import { copyFileSync, cpSync, mkdirSync, readFileSync, readdirSync, writeFileSync } from 'node:fs';
import { dirname, join } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const [out, address] = process.argv.slice(2);
if (!out || !address) throw new Error('Usage: node site/build.mjs <folder of the built web app> <public address>');
const base = address.endsWith('/') ? address : address + '/';
const repo = 'https://github.com/nandkishormewara/pdf-studio';
const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/"/g, '&quot;');
const replaceOnce = (text, pattern, value) => {
  if (!pattern.test(text)) throw new Error(`Not found in index.html: ${pattern}`);
  return text.replace(pattern, () => value);
};

// Each page starts with a comment that holds its title, menu name and description as JSON.
const pages = readdirSync(join(here, 'pages')).filter((f) => f.endsWith('.html')).sort().map((file) => {
  const text = readFileSync(join(here, 'pages', file), 'utf8');
  const head = /^<!--(\{[\s\S]*?\})-->\n/.exec(text);
  if (!head) throw new Error(`${file} has no details at the top`);
  return { slug: file.replace(/\.html$/, ''), ...JSON.parse(head[1]), body: text.slice(head[0].length) };
}).sort((a, b) => a.order - b.order);

const social = (title, description, url) => `<link rel="canonical" href="${url}" />
    <meta property="og:title" content="${esc(title)}" />
    <meta property="og:description" content="${esc(description)}" />
    <meta property="og:type" content="website" />
    <meta property="og:url" content="${url}" />
    <meta property="og:image" content="${base}social-preview.png" />
    <meta name="twitter:card" content="summary_large_image" />`;

for (const p of pages) {
  const menu = pages.map((q) => `<a href="../${q.slug}/"${q === p ? ' aria-current="page"' : ''}>${esc(q.menu)}</a>`).join('\n      ');
  mkdirSync(join(out, p.slug), { recursive: true });
  writeFileSync(join(out, p.slug, 'index.html'), `<!doctype html>
<html lang="en">
  <head>
    <meta charset="UTF-8" />
    <meta name="viewport" content="width=device-width, initial-scale=1" />
    <title>${esc(p.title)}</title>
    <meta name="description" content="${esc(p.description)}" />
    ${social(p.title, p.description, `${base}${p.slug}/`)}
    <link rel="icon" type="image/svg+xml" href="../favicon.svg" />
    <link rel="stylesheet" href="../site.css" />
  </head>
  <body>
  <header class="top">
    <nav aria-label="Main">
      <a href="../">PDF Studio</a>
      ${menu}
      <a href="${repo}">GitHub</a>
    </nav>
${p.body.trimEnd()}
  <footer>
    <p>PDF Studio is open source under the <a href="${repo}/blob/main/LICENSE">MIT licence</a>. It is not affiliated with Apryse, PDFTron or Adobe. Those names are used only to describe compatibility.</p>
  </footer>
  </body>
</html>
`);
}

copyFileSync(join(here, 'site.css'), join(out, 'site.css'));
cpSync(join(here, 'images'), join(out, 'images'), { recursive: true });
copyFileSync(join(here, '../docs/images/demo.gif'), join(out, 'images/editor.gif'));
copyFileSync(join(here, '../docs/images/social-preview.png'), join(out, 'social-preview.png'));
writeFileSync(join(out, 'sitemap.xml'), `<?xml version="1.0" encoding="UTF-8"?>
<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">
${['', ...pages.map((p) => p.slug + '/')].map((p) => `  <url><loc>${base}${p}</loc></url>`).join('\n')}
</urlset>
`);

// The start page is the app itself, so what search engines and link previews read goes into its head.
let index = readFileSync(join(out, 'index.html'), 'utf8');
const title = 'PDF Studio: open-source PDF viewer and editor';
const description = /<meta name="description" content="([^"]*)"/.exec(index)?.[1];
if (!description) throw new Error('index.html has no description');
index = index.replace(/\s*<meta property="og:[^>]*>/g, '');
index = replaceOnce(index, /<title>[^<]*<\/title>/, `<title>${title}</title>`);
index = replaceOnce(index, /<\/head>/, `  ${social(title, description, base)}
    <script type="application/ld+json">${JSON.stringify({
    '@context': 'https://schema.org', '@type': 'SoftwareApplication', name: 'PDF Studio', url: base, description,
    applicationCategory: 'BusinessApplication', operatingSystem: 'Web, iOS, Android', license: 'https://opensource.org/license/mit',
    isAccessibleForFree: true, offers: { '@type': 'Offer', price: '0', priceCurrency: 'USD' }, sameAs: [repo],
  })}</script>
  </head>`);
index = replaceOnce(index, /<\/body>/, `  <noscript>
      <h1>PDF Studio</h1>
      <p>${description} The editor needs JavaScript.</p>
      <ul>${pages.map((p) => `<li><a href="${p.slug}/">${esc(p.title)}</a></li>`).join('')}<li><a href="${repo}">Source code on GitHub</a></li></ul>
    </noscript>
  </body>`);
writeFileSync(join(out, 'index.html'), index);
console.log(`Added ${pages.length} pages and the sitemap for ${base}`);
