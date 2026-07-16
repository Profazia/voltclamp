import { chromium } from 'playwright'
import { mkdir } from 'node:fs/promises'
await mkdir('screenshots/final', { recursive: true })
const B = 'http://127.0.0.1:4188'
const b = await chromium.launch()

// 1) Panic confirm dialog (mobile)
{
  const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
  const p = await ctx.newPage()
  await p.goto(B + '/#/dashboard', { waitUntil: 'load' }); await p.waitForTimeout(1400)
  await p.click('.vc-panic')
  await p.waitForTimeout(600)
  await p.screenshot({ path: 'screenshots/final/panic-confirm-mobile.png' })
  await ctx.close()
}
// 2) tablet + desktop dashboard + charge, and light-scheme dashboard
const shots = [
  { vp:{width:768,height:1024}, scheme:'dark', route:'/#/dashboard', name:'dashboard-tablet' },
  { vp:{width:1280,height:800}, scheme:'dark', route:'/#/dashboard', name:'dashboard-desktop' },
  { vp:{width:1280,height:800}, scheme:'dark', route:'/#/cpu', name:'cpu-desktop' },
  { vp:{width:390,height:844}, scheme:'light', route:'/#/dashboard', name:'dashboard-mobile-lightscheme' },
]
for (const s of shots) {
  const ctx = await b.newContext({ viewport: s.vp, colorScheme: s.scheme })
  const p = await ctx.newPage()
  await p.goto(B + s.route, { waitUntil: 'load' }); await p.waitForTimeout(1400)
  await p.screenshot({ path: 'screenshots/final/' + s.name + '.png' })
  console.log('SAVED screenshots/final/' + s.name + '.png')
  await ctx.close()
}
await b.close()
