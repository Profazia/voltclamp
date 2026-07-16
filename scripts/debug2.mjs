import { chromium } from 'playwright'
const url = process.argv[2] || 'http://127.0.0.1:4173/#/dashboard'
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto(url, { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(2500)
const info = await p.evaluate(() => {
  const out = {}
  const sel = (s) => document.querySelector(s)
  for (const s of ['.vc-app', '.vc-header', '.vc-brand__name', '.vc-main', '.vc-nav']) {
    const el = sel(s)
    if (!el) { out[s] = 'MISSING'; continue }
    const cs = getComputedStyle(el)
    const r = el.getBoundingClientRect()
    out[s] = { display: cs.display, visibility: cs.visibility, opacity: cs.opacity, color: cs.color, w: Math.round(r.width), h: Math.round(r.height), text: (el.textContent||'').slice(0,40) }
  }
  // how many stylesheets and do body styles apply
  out._sheets = document.styleSheets.length
  out._bodyBg = getComputedStyle(document.body).backgroundColor
  out._appBg = getComputedStyle(document.querySelector('.vc-app')).backgroundColor
  // check a CSS var resolves
  out._varText = getComputedStyle(document.documentElement).getPropertyValue('--vc-text')
  return out
})
console.log(JSON.stringify(info, null, 2))
await b.close()
