import { chromium } from 'playwright'
import { mkdir } from 'node:fs/promises'
await mkdir('screenshots/drive', { recursive: true })
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto('http://127.0.0.1:4173/#/dashboard', { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(1600)
const geo = await p.evaluate(() => {
  const all = [...document.querySelectorAll('.vc-panic')]
  const info = all.map(el => {
    const r = el.getBoundingClientRect()
    return { w: Math.round(r.width), h: Math.round(r.height), x: Math.round(r.x), y: Math.round(r.y) }
  })
  const el = all[0]
  let chain = []
  let n = el
  while (n && n !== document.body) { const r = n.getBoundingClientRect(); chain.push(n.tagName+'.'+(n.className||'').toString().slice(0,20)+' '+Math.round(r.width)+'x'+Math.round(r.height)); n = n.parentElement }
  return { count: all.length, info, chain }
})
console.log('PANIC_GEO:', JSON.stringify(geo, null, 2))
// Trigger via native click
const clicked = await p.evaluate(() => { const el = document.querySelector('.vc-panic'); if (!el) return false; el.click(); return true })
console.log('JS_CLICK:', clicked)
await p.waitForTimeout(700)
const dlg = await p.evaluate(() => {
  const m = document.querySelector('[class*="modal"], [role="dialog"], .vc-modal, [class*="dialog"], [class*="scrim"], [class*="overlay"]')
  return m ? { present: true, text: (m.textContent||'').replace(/\s+/g,' ').slice(0,280) } : { present: false, tail: document.body.innerText.replace(/\s+/g,' ').slice(-160) }
})
console.log('CONFIRM_DIALOG:', JSON.stringify(dlg))
await p.screenshot({ path: 'screenshots/drive/panic-confirm.png' })
await b.close()
