// Load the SHIPPED webroot and record EVERY network request + console + CSP violation.
import { chromium } from 'playwright';

const base = process.argv[2] || 'http://127.0.0.1:8099/';
const requests = [];
const consoleMsgs = [];
const cspViolations = [];

const browser = await chromium.launch();
const ctx = await browser.newContext();
const page = await ctx.newPage();

page.on('request', (r) => requests.push({ method: r.method(), url: r.url(), rtype: r.resourceType() }));
page.on('requestfailed', (r) => requests.push({ method: r.method(), url: r.url(), rtype: r.resourceType(), failed: r.failure()?.errorText }));
page.on('console', (m) => consoleMsgs.push(`[${m.type()}] ${m.text()}`));
page.on('pageerror', (e) => consoleMsgs.push(`[pageerror] ${e.message}`));

await page.addInitScript(() => {
  document.addEventListener('securitypolicyviolation', (e) => {
    // stash on window; we read it after load
    (window.__csp = window.__csp || []).push(`${e.violatedDirective} :: ${e.blockedURI} :: ${e.sourceFile}:${e.lineNumber}`);
  });
});

await page.goto(base, { waitUntil: 'networkidle', timeout: 20000 });
await page.waitForTimeout(4000); // let telemetry polling / any deferred fetch fire

const csp = await page.evaluate(() => window.__csp || []);

console.log('\n===== NETWORK REQUESTS (' + requests.length + ') =====');
for (const r of requests) {
  const origin = new URL(r.url).origin;
  const local = (origin === new URL(base).origin) || r.url.startsWith('data:') || r.url.startsWith('blob:');
  console.log(`${local ? 'LOCAL ' : '**EXTERNAL**'} ${r.method} ${r.rtype} ${r.url}${r.failed ? '  FAILED:' + r.failed : ''}`);
}
const external = requests.filter(r => { try { return new URL(r.url).origin !== new URL(base).origin && !r.url.startsWith('data:') && !r.url.startsWith('blob:'); } catch { return true; } });
console.log('\nEXTERNAL (non-self) request count: ' + external.length);

console.log('\n===== CSP VIOLATIONS (' + csp.length + ') =====');
csp.forEach(v => console.log(v));

console.log('\n===== CONSOLE (' + consoleMsgs.length + ') =====');
consoleMsgs.forEach(m => console.log(m));

await browser.close();
