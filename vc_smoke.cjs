const { chromium } = require('playwright');
(async () => {
  const b = await chromium.launch();
  const p = await b.newPage({ viewport: { width: 390, height: 844 } });
  const csp = [], errs = [];
  p.on('console', m => { const t=m.text(); if (/Content Security Policy|violates/i.test(t)) csp.push(t); if (m.type()==='error') errs.push(t); });
  p.on('pageerror', e => errs.push(String(e)));
  await p.goto('http://127.0.0.1:8231/', { waitUntil: 'networkidle' });
  await p.waitForTimeout(900);
  const r = await p.evaluate(() => {
    const el = document.getElementById('vc-root');
    const rect = el && el.getBoundingClientRect();
    return { tag: el && el.tagName, w: rect && Math.round(rect.width), h: rect && Math.round(rect.height),
             childCount: el ? el.childElementCount : -1,
             hasHeader: !!document.querySelector('.vc-header, header'),
             iconUses: document.querySelectorAll('use').length };
  });
  console.log('RENDER', JSON.stringify(r));
  console.log('CSP_VIOLATIONS', csp.length, JSON.stringify(csp.slice(0,2)));
  console.log('CONSOLE_ERRORS', errs.length, JSON.stringify(errs.slice(0,2)));
  await b.close();
})();
