import { chromium } from 'playwright'
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto('http://127.0.0.1:4173/#/dashboard', { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(2500)
const info = await p.evaluate(() => {
  const q = (s) => {
    const el = s === 'html' ? document.documentElement : (s==='body'?document.body:document.querySelector(s))
    if (!el) return 'MISSING'
    const cs = getComputedStyle(el)
    const r = el.getBoundingClientRect()
    return { w: Math.round(r.width), h: Math.round(r.height), pos: cs.position, disp: cs.display, minH: cs.minHeight, height: cs.height, overflow: cs.overflow, contain: cs.contain, transform: cs.transform }
  }
  return { html: q('html'), body: q('body'), app: q('#app'), vcapp: q('.vc-app'), win: { iw: window.innerWidth, ih: window.innerHeight } }
})
console.log(JSON.stringify(info, null, 2))
await b.close()
