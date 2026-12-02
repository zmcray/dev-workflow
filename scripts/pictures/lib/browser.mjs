// Picture tools: a headless Chromium driven over the DevTools protocol, with no package to
// install (Node's own WebSocket). This is the one layer the tests replace with a stub: the
// capture tool calls only findBrowser and launchBrowser, and the page object they return.
//
// The browser starts with a new empty profile in the tool's own folder (never a user
// profile), an environment of PATH and a scratch HOME only, and a host resolver that answers
// nothing for any host but the allowed ones, so a request the interception does not see (a
// WebSocket, a beacon) still cannot leave the Mac. Every request the page makes, each redirect
// hop included, is paused and handed to the tool's handler, which fulfils it (a fixture),
// lets it go on, or aborts it.
//
//   findBrowser({ configured, home, systemPaths }) -> executable path
//   launchBrowser({ executable, profileDir, allowHosts }) -> { newPage(setup), close() }
//     setup: { width, height, scale, clock (epoch ms), timezone, reducedMotion }
//   page: onRequest(handler), goto(url), settle({ timeoutMs }), click(selector) -> found,
//         screenshot({ maxSide }) -> PNG Buffer, close()
//   handler(request) gets { url, method, headers, isNavigation, kind: 'document' | 'fetch' |
//     'websocket', redirectedFrom } and returns { action: 'fulfill', status, headers, body } |
//     { action: 'continue', headers? } | { action: 'abort' }.
//
// Error codes: no_browser, browser_failed, capture_failed.

import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const refuse = (code, message) => Object.assign(new Error(message), { code })
const sleep = ms => new Promise(r => setTimeout(r, ms))

const isExecutable = p => {
  try {
    const st = fs.statSync(p)
    if (!st.isFile()) return false
    fs.accessSync(p, fs.constants.X_OK)
    return true
  } catch {
    return false
  }
}

function playwrightCandidates(home, platform, arch) {
  const root = platform === 'darwin' ? path.join(home, 'Library', 'Caches', 'ms-playwright') : path.join(home, '.cache', 'ms-playwright')
  let dirs
  try {
    dirs = fs.readdirSync(root)
  } catch {
    return []
  }
  const rev = name => Number(/-(\d+)$/.exec(name)?.[1] ?? -1)
  const mac = arch === 'arm64' ? 'mac-arm64' : 'mac-x64'
  const shells = dirs.filter(d => d.startsWith('chromium_headless_shell-')).sort((a, b) => rev(b) - rev(a))
    .map(d => path.join(root, d, platform === 'darwin' ? `chrome-headless-shell-${mac}` : 'chrome-headless-shell-linux64', 'chrome-headless-shell'))
  const full = dirs.filter(d => /^chromium-\d+$/.test(d)).sort((a, b) => rev(b) - rev(a)).flatMap(d =>
    platform === 'darwin'
      ? [path.join(root, d, `chrome-${mac}`, 'Google Chrome for Testing.app', 'Contents', 'MacOS', 'Google Chrome for Testing'),
         path.join(root, d, `chrome-${mac}`, 'Chromium.app', 'Contents', 'MacOS', 'Chromium')]
      : [path.join(root, d, 'chrome-linux', 'chrome'), path.join(root, d, 'chrome-linux64', 'chrome')])
  return [...shells, ...full]
}

const SYSTEM_PATHS = {
  darwin: ['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '/Applications/Chromium.app/Contents/MacOS/Chromium'],
  linux: ['/usr/bin/google-chrome', '/usr/bin/chromium', '/usr/bin/chromium-browser'],
}

// Finds a headless browser: the block's configured path, else the newest Playwright cache
// (headless shell first), else an installed Chrome. Throws no_browser.
export function findBrowser({ configured = null, home = os.homedir(), systemPaths, platform = process.platform, arch = process.arch } = {}) {
  if (configured) {
    if (isExecutable(configured)) return configured
    throw refuse('no_browser', `no_browser: the configured browser ${configured} is not an executable file`)
  }
  for (const p of [...playwrightCandidates(home, platform, arch), ...(systemPaths ?? SYSTEM_PATHS[platform] ?? [])])
    if (isExecutable(p)) return p
  throw refuse('no_browser', 'no_browser: no headless Chromium in the Playwright cache and no installed Chrome')
}

// The script every page runs first: Date starts at the pinned moment and runs on from there.
// A date given a value keeps it.
export function pinClockScript(epochMs) {
  if (!Number.isFinite(epochMs)) throw refuse('capture_failed', 'the clock is not a moment')
  return `(() => {
  const Real = Date
  const delta = ${Number(epochMs)} - Real.now()
  function Pinned(...args) {
    if (!new.target) return new Pinned().toString()
    return args.length ? new Real(...args) : new Real(Real.now() + delta)
  }
  Pinned.prototype = Real.prototype
  Object.setPrototypeOf(Pinned, Real)
  Pinned.now = () => Real.now() + delta
  Object.defineProperty(Real.prototype, 'constructor', { value: Pinned, writable: true, configurable: true })
  globalThis.Date = Pinned
})();`
}

// Chromium's resolver rules: every host name resolves to nothing but the allowed ones.
export function hostResolverRules(allowHosts = []) {
  return ['MAP * ~NOTFOUND', 'EXCLUDE 127.0.0.1', ...allowHosts.map(h => `EXCLUDE ${h}`)].join(', ')
}

function browserArgs({ profileDir, allowHosts }) {
  return [
    '--headless',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    `--host-resolver-rules=${hostResolverRules(allowHosts)}`,
    '--no-first-run',
    '--no-default-browser-check',
    '--hide-scrollbars',
    '--mute-audio',
    '--disable-background-networking',
    '--disable-component-update',
    '--disable-default-apps',
    '--disable-domain-reliability',
    '--disable-extensions',
    '--disable-sync',
    '--disable-features=Translate,OptimizationHints,MediaRouter,DialMediaRouteProvider,AutofillServerCommunication',
    '--metrics-recording-only',
    '--password-store=basic',
    '--use-mock-keychain',
    '--force-color-profile=srgb',
    'about:blank',
  ]
}

// Starts the browser. Its profile, cache and HOME are all inside profileDir.
export async function launchBrowser({ executable, profileDir, allowHosts = [], timeoutMs = 20_000 } = {}) {
  fs.mkdirSync(profileDir, { recursive: true, mode: 0o700 })
  const home = path.join(profileDir, 'home')
  fs.mkdirSync(home, { recursive: true, mode: 0o700 })
  const child = spawn(executable, browserArgs({ profileDir: path.join(profileDir, 'profile'), allowHosts }), {
    stdio: ['ignore', 'ignore', 'pipe'],
    env: { PATH: process.env.PATH ?? '/usr/bin:/bin', HOME: home },
  })
  let exited = false
  child.on('exit', () => { exited = true })
  let stderr = ''
  const wsUrl = await new Promise((resolve, reject) => {
    const timer = setTimeout(() => reject(refuse('browser_failed', `browser_failed: the browser did not start within ${timeoutMs / 1000} s`)), timeoutMs)
    child.on('error', e => { clearTimeout(timer); reject(refuse('browser_failed', `browser_failed: ${e.message}`)) })
    child.on('exit', code => { clearTimeout(timer); reject(refuse('browser_failed', `browser_failed: the browser exited (${code}): ${stderr.slice(-400)}`)) })
    child.stderr.on('data', d => {
      stderr += d
      const m = /DevTools listening on (ws:\/\/\S+)/.exec(stderr)
      if (m) { clearTimeout(timer); resolve(m[1]) }
    })
  }).catch(e => { child.kill('SIGKILL'); throw e })

  const cdp = await connect(wsUrl)
  const pages = new Set()
  return {
    async newPage(setup) {
      const page = await openPage(cdp, setup)
      pages.add(page)
      return page
    },
    async close() {
      for (const p of pages) await p.close().catch(() => {})
      await cdp.send('Browser.close').catch(() => {})
      cdp.close()
      if (!exited) {
        const done = new Promise(r => child.once('exit', r))
        await Promise.race([done, sleep(3000)])
        if (!exited) child.kill('SIGKILL')
      }
    },
  }
}

async function connect(wsUrl) {
  if (typeof WebSocket !== 'function') throw refuse('browser_failed', 'browser_failed: this Node has no WebSocket (Node 22 or later is needed)')
  const ws = new WebSocket(wsUrl)
  await new Promise((resolve, reject) => {
    ws.onopen = resolve
    ws.onerror = () => reject(refuse('browser_failed', 'browser_failed: cannot reach the DevTools socket'))
  })
  let nextId = 0
  const waiting = new Map()
  const listeners = new Set()
  ws.onmessage = event => {
    const msg = JSON.parse(event.data)
    if (msg.id && waiting.has(msg.id)) {
      const { resolve, reject } = waiting.get(msg.id)
      waiting.delete(msg.id)
      if (msg.error) reject(refuse('browser_failed', `browser_failed: ${msg.error.message}`))
      else resolve(msg.result)
    } else if (msg.method) {
      for (const l of listeners) l(msg)
    }
  }
  ws.onclose = () => {
    for (const { reject } of waiting.values()) reject(refuse('browser_failed', 'browser_failed: the DevTools socket closed'))
    waiting.clear()
  }
  return {
    send(method, params = {}, sessionId) {
      return new Promise((resolve, reject) => {
        const id = ++nextId
        waiting.set(id, { resolve, reject })
        try {
          ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }))
        } catch (e) {
          waiting.delete(id)
          reject(refuse('browser_failed', `browser_failed: ${e.message}`))
        }
      })
    },
    listen(fn) {
      listeners.add(fn)
      return () => listeners.delete(fn)
    },
    close() {
      try { ws.close() } catch {}
    },
  }
}

const headerList = headers => Object.entries(headers ?? {}).map(([name, value]) => ({ name, value: String(value) }))

async function openPage(cdp, setup) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' })
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true })
  const send = (method, params) => cdp.send(method, params, sessionId)
  let handler = async () => ({ action: 'abort' })
  const inflight = new Map()
  let lastActivity = Date.now()
  const touch = () => { lastActivity = Date.now() }

  const unlisten = cdp.listen(async msg => {
    if (msg.sessionId !== sessionId) return
    const { method, params } = msg
    if (method === 'Fetch.requestPaused') {
      touch()
      const req = params.request
      let decision
      try {
        decision = await handler({
          url: req.url,
          method: req.method,
          headers: req.headers ?? {},
          isNavigation: params.resourceType === 'Document',
          kind: params.resourceType === 'Document' ? 'document' : 'fetch',
          redirectedFrom: params.redirectedRequestId ?? null,
        })
      } catch {
        decision = { action: 'abort' }
      }
      const id = params.requestId
      if (decision.action === 'fulfill') {
        await send('Fetch.fulfillRequest', {
          requestId: id,
          responseCode: decision.status,
          responseHeaders: headerList(decision.headers),
          body: Buffer.from(decision.body ?? '').toString('base64'),
        }).catch(() => {})
      } else if (decision.action === 'continue') {
        await send('Fetch.continueRequest', { requestId: id, ...(decision.headers ? { headers: headerList(decision.headers) } : {}) }).catch(() => {})
      } else {
        await send('Fetch.failRequest', { requestId: id, errorReason: 'BlockedByClient' }).catch(() => {})
      }
    } else if (method === 'Network.webSocketCreated') {
      touch()
      // A WebSocket cannot be paused; the handler's answer still stops a capture it refuses.
      await Promise.resolve(handler({ url: params.url, method: 'GET', headers: {}, isNavigation: false, kind: 'websocket', redirectedFrom: null })).catch(() => {})
    } else if (method === 'Network.requestWillBeSent') {
      touch()
      inflight.set(params.requestId, params.request.url)
    } else if (method === 'Network.loadingFinished' || method === 'Network.loadingFailed') {
      touch()
      inflight.delete(params.requestId)
    }
  })

  const { width, height, scale = 1, clock, timezone, reducedMotion = true } = setup
  await send('Page.enable')
  await send('Runtime.enable')
  await send('Network.enable')
  await send('Network.setCacheDisabled', { cacheDisabled: true })
  await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: scale, mobile: width < 600 })
  await send('Emulation.setTimezoneOverride', { timezoneId: timezone })
  await send('Emulation.setEmulatedMedia', {
    features: [
      { name: 'prefers-reduced-motion', value: reducedMotion ? 'reduce' : 'no-preference' },
      { name: 'prefers-color-scheme', value: 'light' },
    ],
  })
  await send('Emulation.setScrollbarsHidden', { hidden: true }).catch(() => {})
  await send('Page.addScriptToEvaluateOnNewDocument', { source: pinClockScript(clock) })
  await send('Fetch.enable', { patterns: [{ urlPattern: '*', requestStage: 'Request' }] })

  const evaluate = async (expression, awaitPromise = false) => {
    const r = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise })
    if (r.exceptionDetails) throw refuse('capture_failed', `capture_failed: the page threw: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`)
    return r.result.value
  }

  return {
    onRequest(fn) { handler = fn },
    async goto(url) {
      touch()
      await send('Page.navigate', { url })
    },
    // Waits for the network to stay quiet for 500 ms, then for fonts and two frames.
    async settle({ timeoutMs = 30_000 } = {}) {
      const start = Date.now()
      await sleep(300)
      for (;;) {
        if (inflight.size === 0 && Date.now() - lastActivity > 500) break
        if (Date.now() - start > timeoutMs)
          throw refuse('capture_failed', `capture_failed: the page did not go quiet within ${timeoutMs / 1000} s (waiting on ${[...inflight.values()].slice(0, 3).join(', ')})`)
        await sleep(100)
      }
      const left = Math.max(1000, timeoutMs - (Date.now() - start))
      // The timer is cleared either way, so a finished capture does not wait it out on exit.
      let timer
      const fonts = await Promise.race([
        evaluate('document.fonts ? document.fonts.ready.then(() => true) : true', true),
        new Promise(r => { timer = setTimeout(() => r(false), left) }),
      ]).finally(() => clearTimeout(timer))
      if (!fonts) throw refuse('capture_failed', 'capture_failed: the page\'s fonts did not load in time')
      await evaluate('new Promise(r => requestAnimationFrame(() => requestAnimationFrame(() => r(true))))', true)
    },
    // A real mouse click at the element's centre. False when nothing matches the selector.
    async click(selector) {
      const box = await evaluate(`(() => {
        const el = document.querySelector(${JSON.stringify(selector)})
        if (!el) return null
        el.scrollIntoView({ block: 'center', inline: 'center' })
        const r = el.getBoundingClientRect()
        return { x: r.left + r.width / 2, y: r.top + r.height / 2 }
      })()`)
      if (!box) return false
      for (const type of ['mouseMoved', 'mousePressed', 'mouseReleased'])
        await send('Input.dispatchMouseEvent', { type, x: box.x, y: box.y, button: 'left', clickCount: type === 'mouseMoved' ? 0 : 1 })
      // Move the pointer off to the corner so no hover style lingers on what was clicked.
      await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x: width - 1, y: height - 1 })
      return true
    },
    // The whole page, cut at maxSide image pixels high.
    async screenshot({ maxSide = 4000 } = {}) {
      const metrics = await send('Page.getLayoutMetrics')
      const content = metrics.cssContentSize ?? metrics.contentSize
      const cssHeight = Math.min(Math.max(height, Math.ceil(content.height)), Math.floor(maxSide / scale))
      const { data } = await send('Page.captureScreenshot', {
        format: 'png',
        captureBeyondViewport: true,
        clip: { x: 0, y: 0, width, height: cssHeight, scale: 1 },
      })
      return Buffer.from(data, 'base64')
    },
    async close() {
      unlisten()
      await cdp.send('Target.closeTarget', { targetId }).catch(() => {})
    },
  }
}
