import { chromium } from 'playwright'
import { mkdir } from 'node:fs/promises'
await mkdir('screenshots/drive', { recursive: true })
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto('http://127.0.0.1:4173/#/dashboard', { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(1600)
// Sample the telemetry stat cards (current/temp/voltage/freq) by their labels
const sample = async () => p.evaluate(() => {
  const out = {}
  for (const el of document.querySelectorAll('*')) {
    const t = el.childElementCount === 0 ? (el.textContent||'').trim() : ''
    if (/^-?\d+$/.test(t) && el.className && /stat|value|num|mono/i.test(el.className)) out[el.className+'#'+Math.random().toString(36).slice(2,5)] = t
  }
  // simpler: grab the four big card numbers by structure
  const cards = [...document.querySelectorAll('[class*="vcp-stat"], [class*="card"]')]
  const nums = [...document.querySelectorAll('.vc-mono')].map(e=>e.textContent.trim())
  return nums
})
const a = await sample(); await p.waitForTimeout(2000); const c = await sample()
console.log('SAMPLE_A:', JSON.stringify(a))
console.log('SAMPLE_C:', JSON.stringify(c))
console.log('ANY_CHANGED:', JSON.stringify(a) !== JSON.stringify(c))
// Panic button visibility
const pb = await p.evaluate(() => {
  const el = document.querySelector('.vc-panic')
  if (!el) return 'MISSING'
  const r = el.getBoundingClientRect(); const cs = getComputedStyle(el)
  return { w: Math.round(r.width), h: Math.round(r.height), x: Math.round(r.x), y: Math.round(r.y), display: cs.display, visibility: cs.visibility, opacity: cs.opacity, pointerEvents: cs.pointerEvents }
})
console.log('PANIC_RECT:', JSON.stringify(pb))
// force click and capture modal
await p.click('.vc-panic', { force: true })
await p.waitForTimeout(700)
const dlg = await p.evaluate(() => {
  const m = document.querySelector('[class*="modal"], [role="dialog"], .vc-modal, [class*="dialog"]')
  return m ? { present: true, text: (m.textContent||'').replace(/\s+/g,' ').slice(0,260) } : { present: false, bodyTail: document.body.innerText.slice(-200) }
})
console.log('CONFIRM_DIALOG:', JSON.stringify(dlg))
await p.screenshot({ path: 'screenshots/drive/panic-confirm.png' })
await b.close()
