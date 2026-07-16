#!/usr/bin/env node
// Playwright screenshotter — scaffolded by scaffold_screenshot_script.
// EDIT FREELY: add routes, tweak waits/selectors, log in before capturing, or
// change viewports to fit your review. This file is yours to modify.
//
// Captures each page IN PARTS (viewport-height folds), not one tall full-page
// image: a full-page shot shrinks everything and you miss detail; fold-by-fold
// shots keep every region at full resolution so layout, spacing, and clipping
// bugs stay visible. Use --full-page only when you truly need the whole page.
//
// Examples:
//   node shoot.mjs --server http://localhost:3000 --route / --route /login --viewport all
//   node shoot.mjs --html ./dist/index.html --viewport mobile --dark-mode
//   node shoot.mjs --url http://localhost:5173/dashboard --scheme both --out screenshots
//
// Flags:
//   --server <baseUrl>     Base URL of a running dev server; combine with --route.
//   --route <path>         Route to capture (repeatable). Defaults to / with --server.
//   --url <fullUrl>        A full URL to capture (repeatable).
//   --html <file>          A local HTML file to capture via file:// (repeatable).
//   --viewport <name>      desktop | tablet | mobile | all   (default: all)
//   --scheme <name>        light | dark | both   (default: light)
//   --dark-mode            Shortcut for --scheme dark.
//   --out <dir>            Output directory for PNGs (default: screenshots).
//   --wait <ms>            Settle time after load and after each scroll (default: 600).
//   --section-height <px>  Fold height; defaults to the viewport height.
//   --full-page            One tall screenshot per page instead of fold-by-fold.
//   --help                 Print this help.

import { mkdir } from 'node:fs/promises'
import { join } from 'node:path'
import { pathToFileURL } from 'node:url'

const VIEWPORTS = {
  desktop: { width: 1280, height: 800 },
  tablet: { width: 768, height: 1024 },
  mobile: { width: 390, height: 844 }
}

const HELP = [
  'Usage: node shoot.mjs [targets] [options]',
  '  --server <baseUrl> --route <path>   capture routes on a running server',
  '  --url <fullUrl>                     capture a full URL (repeatable)',
  '  --html <file>                       capture a local HTML file (repeatable)',
  '  --viewport desktop|tablet|mobile|all   (default all)',
  '  --scheme light|dark|both   |   --dark-mode',
  '  --out <dir>   --wait <ms>   --section-height <px>   --full-page'
].join('\n')

function parseArgs(argv) {
  const a = {
    server: '', routes: [], urls: [], html: [],
    viewport: 'all', scheme: 'light', out: 'screenshots',
    wait: 600, sectionHeight: 0, fullPage: false
  }
  for (let i = 0; i < argv.length; i++) {
    const t = argv[i]
    if (t === '--server') a.server = argv[++i]
    else if (t === '--route') a.routes.push(argv[++i])
    else if (t === '--url') a.urls.push(argv[++i])
    else if (t === '--html') a.html.push(argv[++i])
    else if (t === '--viewport') a.viewport = argv[++i]
    else if (t === '--scheme') a.scheme = argv[++i]
    else if (t === '--dark-mode') a.scheme = 'dark'
    else if (t === '--out') a.out = argv[++i]
    else if (t === '--wait') a.wait = Number(argv[++i])
    else if (t === '--section-height') a.sectionHeight = Number(argv[++i])
    else if (t === '--full-page') a.fullPage = true
    else if (t === '--help' || t === '-h') { console.log(HELP); process.exit(0) }
    else { console.error('Unknown flag: ' + t + '\n' + HELP); process.exit(2) }
  }
  return a
}

function slug(s) {
  const cleaned = String(s).replace(/[^a-zA-Z0-9]+/g, '-').replace(/^-+|-+$/g, '')
  return cleaned.toLowerCase() || 'home'
}
function labelFromPath(p) { return p === '/' ? 'home' : slug(p) }
function labelFromUrl(u) { try { return labelFromPath(new URL(u).pathname) } catch { return slug(u) } }
function labelFromFile(f) { const b = (String(f).split('/').pop() || f); return slug(b.replace(/\.[^.]+$/, '')) }

function buildTargets(a) {
  const targets = []
  const base = a.server.replace(/\/+$/, '')
  const routes = a.routes.length ? a.routes : (a.server ? ['/'] : [])
  for (const r of routes) {
    const path = r.startsWith('/') ? r : '/' + r
    targets.push({ url: base + path, label: labelFromPath(path) })
  }
  for (const u of a.urls) targets.push({ url: u, label: labelFromUrl(u) })
  for (const f of a.html) targets.push({ url: pathToFileURL(f).href, label: labelFromFile(f) })
  return targets
}

async function capture(page, vp, a, prefix) {
  if (a.fullPage) {
    const file = join(a.out, prefix + '-full.png')
    await page.screenshot({ path: file, fullPage: true })
    return [file]
  }
  const sectionHeight = a.sectionHeight > 0 ? a.sectionHeight : vp.height
  const total = await page.evaluate(() =>
    Math.max(document.body.scrollHeight, document.documentElement.scrollHeight, window.innerHeight)
  )
  const folds = Math.max(1, Math.ceil(total / sectionHeight))
  const out = []
  for (let i = 0; i < folds; i++) {
    const y = Math.min(i * sectionHeight, Math.max(0, total - vp.height))
    await page.evaluate((yy) => window.scrollTo(0, yy), y)
    await page.waitForTimeout(a.wait)
    const file = join(a.out, prefix + '-' + String(i + 1).padStart(2, '0') + '.png')
    await page.screenshot({ path: file })
    out.push(file)
  }
  await page.evaluate(() => window.scrollTo(0, 0))
  return out
}

async function main() {
  const a = parseArgs(process.argv.slice(2))

  let chromium
  try {
    ({ chromium } = await import('playwright'))
  } catch {
    console.error('Playwright not found. Install it:\n  npm i -D playwright && npx playwright install chromium')
    process.exit(1)
  }

  const targets = buildTargets(a)
  if (!targets.length) {
    console.error('No targets. Pass --server (+ --route), --url, or --html.\n' + HELP)
    process.exit(2)
  }
  const vpNames = a.viewport === 'all' ? ['desktop', 'tablet', 'mobile'] : [a.viewport]
  for (const v of vpNames) {
    if (!VIEWPORTS[v]) { console.error('Unknown viewport: ' + v); process.exit(2) }
  }
  const schemes = a.scheme === 'both' ? ['light', 'dark'] : [a.scheme]

  await mkdir(a.out, { recursive: true })
  const browser = await chromium.launch()
  const saved = []
  try {
    for (const t of targets) {
      for (const vpName of vpNames) {
        const vp = VIEWPORTS[vpName]
        for (const scheme of schemes) {
          const context = await browser.newContext({ viewport: vp, colorScheme: scheme })
          const page = await context.newPage()
          page.on('console', (m) => {
            const ty = m.type()
            if (ty === 'error' || ty === 'warning') console.log('CONSOLE[' + ty + '] ' + m.text())
          })
          page.on('pageerror', (e) => console.log('PAGEERROR ' + (e && e.message ? e.message : e)))
          page.on('request', (r) => {
            const u = r.url()
            if (!u.startsWith('data:') && !u.startsWith('blob:')) console.log('REQUEST ' + r.method() + ' ' + u)
          })
          page.on('requestfailed', (r) => console.log('REQFAILED ' + r.url() + ' ' + (r.failure() ? r.failure().errorText : '')))
          try {
            // 'load' (not 'networkidle'): a freshly-built app with HMR/polling/
            // long-poll never goes network-idle, so networkidle would time out and
            // produce zero screenshots. The explicit settle wait below handles the
            // post-load render.
            await page.goto(t.url, { waitUntil: 'load', timeout: 20000 })
            await page.waitForTimeout(a.wait)
            const prefix = t.label + '-' + vpName + '-' + scheme
            const files = await capture(page, vp, a, prefix)
            for (const f of files) { saved.push(f); console.log('SAVED ' + f) }
          } catch (e) {
            console.error('FAILED ' + t.url + ' [' + vpName + '/' + scheme + ']: ' + (e && e.message ? e.message : e))
          } finally {
            await context.close()
          }
        }
      }
    }
  } finally {
    await browser.close()
  }
  console.log('\nDone. ' + saved.length + ' screenshot(s) in ' + a.out + '/')
}

main().catch((err) => { console.error(err); process.exit(1) })
