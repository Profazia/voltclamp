import { chromium } from 'playwright'
const url = process.argv[2] || 'http://127.0.0.1:4173/#/dashboard'
const b = await chromium.launch()
const ctx = await b.newContext({ viewport: { width: 390, height: 844 }, colorScheme: 'dark' })
const p = await ctx.newPage()
const logs = []
p.on('console', m => logs.push('CONSOLE['+m.type()+'] '+m.text()))
p.on('pageerror', e => logs.push('PAGEERROR '+(e && e.stack ? e.stack : e)))
await p.goto(url, { waitUntil: 'load', timeout: 20000 })
await p.waitForTimeout(2500)
const info = await p.evaluate(() => {
  const app = document.getElementById('app')
  return {
    appChildren: app ? app.childElementCount : 'NO #app',
    appHTMLlen: app ? app.innerHTML.length : 0,
    bodyText: (document.body.innerText || '').slice(0, 500),
    firstAppClass: app && app.firstElementChild ? app.firstElementChild.className : null,
  }
})
console.log(JSON.stringify(info, null, 2))
console.log('--- CONSOLE ---')
console.log(logs.join('\n'))
await b.close()
