import { chromium } from 'playwright'
import { mkdir } from 'node:fs/promises'
await mkdir('screenshots/drive', { recursive: true })
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto('http://127.0.0.1:4173/#/dashboard', { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(1500)
// --- sparkline / telemetry animation: sample a mono readout twice ~1.6s apart
const read = async () => p.evaluate(() => {
  const els = [...document.querySelectorAll('.vc-mono, [class*="stat"], [class*="readout"]')].map(e=>e.textContent.trim()).filter(Boolean)
  return els.slice(0, 12).join(' | ')
})
const s1 = await read()
await p.waitForTimeout(1800)
const s2 = await read()
console.log('TELEMETRY_T0: ' + s1)
console.log('TELEMETRY_T1: ' + s2)
console.log('CHANGED: ' + (s1 !== s2))
// --- PANIC confirm dialog gating
const panic = await p.$('.vc-panic')
console.log('PANIC_BUTTON_PRESENT: ' + !!panic)
if (panic) {
  await panic.click()
  await p.waitForTimeout(600)
  const dlg = await p.evaluate(() => {
    const m = document.querySelector('[class*="modal"], [role="dialog"], .vc-modal')
    return m ? { present: true, text: (m.textContent||'').slice(0,220) } : { present: false }
  })
  console.log('CONFIRM_DIALOG: ' + JSON.stringify(dlg))
  await p.screenshot({ path: 'screenshots/drive/panic-confirm.png' })
}
await b.close()
