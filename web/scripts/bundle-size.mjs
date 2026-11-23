// Measures the first-load JavaScript of the phone route and fails when it goes over the budget (WIP C6).
// Run after `next build`:  npm run size   (or: node scripts/bundle-size.mjs --json)
// "First load" = every script the browser must fetch before /join/:code is interactive, from
// .next/app-build-manifest.json, gzipped (what travels over a venue's Wi-Fi). Chunks fetched later by
// dynamic import() are not counted: they are the point of splitting.
import { readFileSync, existsSync } from 'node:fs';
import { gzipSync } from 'node:zlib';
import { fileURLToPath } from 'node:url';

// Gzipped KB. Set from the measured size after the C6 work, with a little headroom; see .notes/web-bundle.md.
const BUDGETS = { '/join/[code]/page': 120 };

const root = fileURLToPath(new URL('../.next/', import.meta.url));
const manifestPath = root + 'app-build-manifest.json';
if (!existsSync(manifestPath)) { console.error('No .next build found. Run `npm run build` first.'); process.exit(2); }
const pages = JSON.parse(readFileSync(manifestPath, 'utf8')).pages;

const kb = (n) => Math.round((n / 1024) * 10) / 10;
const results = Object.entries(BUDGETS).map(([page, budget]) => {
  const files = [...new Set(pages[page] ?? [])].filter((f) => f.endsWith('.js'));
  if (!files.length) { console.error(`Route ${page} not in the build manifest.`); process.exit(2); }
  const chunks = files.map((f) => {
    const raw = readFileSync(root + f);
    return { file: f.replace('static/chunks/', ''), raw: kb(raw.length), gzip: kb(gzipSync(raw).length) };
  });
  const gzip = Math.round(chunks.reduce((s, c) => s + c.gzip, 0) * 10) / 10;
  const rawTotal = Math.round(chunks.reduce((s, c) => s + c.raw, 0) * 10) / 10;
  return { page, budget, gzip, raw: rawTotal, chunks };
});

if (process.argv.includes('--json')) console.log(JSON.stringify(results, null, 2));
else for (const r of results) {
  console.log(`${r.page}: ${r.gzip} kB gzip (${r.raw} kB raw), budget ${r.budget} kB gzip`);
  for (const c of r.chunks.sort((a, b) => b.gzip - a.gzip)) console.log(`  ${String(c.gzip).padStart(6)} kB  ${c.file}`);
}
const over = results.filter((r) => r.gzip > r.budget);
if (over.length) { console.error(`Over budget: ${over.map((r) => r.page).join(', ')}`); process.exit(1); }
