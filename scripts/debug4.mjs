import { chromium } from 'playwright'
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
await p.goto('http://127.0.0.1:4173/#/dashboard', { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(2000)
const info = await p.evaluate(() => {
  const app = document.getElementById('app')
  return {
    tag: app.tagName,
    styleAttr: app.getAttribute('style'),
    inlineDisplay: app.style.display,
    // enumerate stylesheet rules that mention 'app'
    rules: [...document.styleSheets].flatMap(s => { try { return [...s.cssRules].map(r=>r.cssText) } catch { return [] } }).filter(t => /#app|body|html|\.vc-app|display\s*:\s*inline\b/.test(t)).slice(0,20)
  }
})
console.log(JSON.stringify(info, null, 2))
await b.close()
