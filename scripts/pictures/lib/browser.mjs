// Picture tools: a headless Chromium driven over the DevTools protocol, with no package to
// install (Node's own WebSocket). This is the one layer the tests replace with a stub: the
// capture tool calls only findBrowser and launchBrowser, and the page object they return.
//
// What it does, and what it does not:
//   - The browser runs in its own process group with a new empty profile in the tool's own
//     folder (never a user profile) and an environment of PATH and a scratch HOME only. Every
//     path out of launchBrowser that fails kills the whole group.
//   - Every request the page and its frames and workers make, each redirect hop included, is
//     paused and handed to the tool's handler, which fulfils it (a fixture), lets it go on, or
//     aborts it. A handler that throws aborts the request. New targets (workers, frames) are
//     attached paused and get the same rules before they run. A pop-up window is closed and
//     reported to the handler as kind 'popup'. Service worker registration is turned off.
//   - The host resolver answers nothing for any host name but the allowed ones, and no proxy
//     is used. This narrows what an unpaused request (a WebSocket, a beacon) can reach; it is
//     not a network sandbox: an address written as a number, on loopback included, still
//     resolves.
//   - A WebSocket cannot be paused. The handler hears of it when it opens, and every document
//     and worker script response is held and answered again with its own body plus a
//     connect-src policy (setup.connectSrc), so the page and its workers cannot open one to
//     another origin or another loopback port. (Adding the header with Fetch.continueResponse
//     is not enough: Chromium does not enforce a policy added that way.) A response whose body
//     cannot be read is aborted.
//   - Cookies: the profile starts empty, and cookies are not blocked. A cookie a host sets
//     during the capture shows in the Cookie header of the next paused request to it, where
//     the handler can drop it; whether Chromium adds it back after the pause is not checked,
//     so treat a cookie an allowed host sets as able to reach it again.
//   - Every DevTools call is bounded (callTimeoutMs) and fails with capture_failed.
//
//   findBrowser({ configured, home, systemPaths }) -> executable path
//   launchBrowser({ executable, profileDir, allowHosts, path, onGroup, ...timeouts })
//     -> { pgid, newPage(setup), close() }
//     setup: { width, height, scale, clock (epoch ms), timezone, reducedMotion, connectSrc }
//   page: onRequest(handler), goto(url), settle({ timeoutMs, shouldStop }),
//         click(selector) -> found, screenshot({ maxSide }) -> PNG Buffer, close()
//   handler(request) gets { url, method, headers, isNavigation, kind: 'document' | 'fetch' |
//     'websocket' | 'popup', redirectedFrom } and returns { action: 'fulfill', status,
//     headers, body } | { action: 'continue', headers? } | { action: 'abort' }.
//   Pure parts, exported for tests: browserArgs, launchEnv, pausedToRequest,
//   webSocketToRequest, decisionToCommand, handlePaused, withPolicy, pinClockScript,
//   hostResolverRules.
//
// Error codes: no_browser, browser_failed, capture_failed.

import { spawn } from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'

const refuse = (code, message) => Object.assign(new Error(message), { code })
const sleep = ms => new Promise(r => setTimeout(r, ms))
const STDERR_CAP = 64 * 1024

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

// The script every page runs first: Date starts at the pinned moment and runs on from there
// (a date given a value keeps it); Intl formatting with no date uses that clock too; service
// worker registration is turned off.
export function pinClockScript(epochMs) {
  if (!Number.isFinite(epochMs)) throw refuse('capture_failed', 'capture_failed: the clock is not a moment')
  return `(() => {
  const Real = Date
  const delta = ${Number(epochMs)} - Real.now()
  const now = () => Real.now() + delta
  function Pinned(...args) {
    if (!new.target) return new Pinned().toString()
    return args.length ? new Real(...args) : new Real(now())
  }
  Pinned.prototype = Real.prototype
  Object.setPrototypeOf(Pinned, Real)
  Pinned.now = now
  Object.defineProperty(Real.prototype, 'constructor', { value: Pinned, writable: true, configurable: true })
  globalThis.Date = Pinned
  const DTF = Intl.DateTimeFormat.prototype
  const formatGetter = Object.getOwnPropertyDescriptor(DTF, 'format').get
  Object.defineProperty(DTF, 'format', {
    configurable: true,
    get() { const f = formatGetter.call(this); return d => f(d === undefined ? now() : d) },
  })
  const toParts = DTF.formatToParts
  DTF.formatToParts = function (d) { return toParts.call(this, d === undefined ? now() : d) }
  if (globalThis.navigator && navigator.serviceWorker) {
    try {
      Object.defineProperty(navigator.serviceWorker, 'register', {
        configurable: true,
        value: () => Promise.reject(new Error('service workers are off while pictures are taken')),
      })
    } catch {}
  }
})();`
}

// Chromium's resolver rules: every host name resolves to nothing but the allowed ones.
export function hostResolverRules(allowHosts = []) {
  return ['MAP * ~NOTFOUND', 'EXCLUDE 127.0.0.1', ...allowHosts.map(h => `EXCLUDE ${h}`)].join(', ')
}

export function browserArgs({ profileDir, allowHosts = [] }) {
  return [
    '--headless',
    '--remote-debugging-port=0',
    `--user-data-dir=${profileDir}`,
    `--host-resolver-rules=${hostResolverRules(allowHosts)}`,
    '--no-proxy-server',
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

// The browser's whole environment: the given PATH and a scratch HOME.
export function launchEnv({ path: pathVar, home }) {
  return { PATH: pathVar || '/usr/bin:/bin', HOME: home }
}

// ---------- requests: the pure mapping from DevTools events to the handler and back ----------

// A paused request event, as the handler sees it.
export function pausedToRequest(params) {
  const doc = params.resourceType === 'Document'
  return {
    url: params.request.url,
    method: params.request.method,
    headers: params.request.headers ?? {},
    isNavigation: doc,
    kind: doc ? 'document' : 'fetch',
    redirectedFrom: params.redirectedRequestId ?? null,
  }
}

export function webSocketToRequest(params) {
  return { url: params.url, method: 'GET', headers: {}, isNavigation: false, kind: 'websocket', redirectedFrom: null }
}

const headerList = headers => Object.entries(headers ?? {}).map(([name, value]) => ({ name, value: String(value) }))

// A response's headers with a connect-src policy added (a second policy only narrows). The
// body is sent again decoded, so its encoding and length headers go.
const RESENT = new Set(['content-encoding', 'content-length', 'transfer-encoding'])
export function withPolicy(responseHeaders = [], connectSrc) {
  return [...responseHeaders.filter(h => !RESENT.has(String(h.name).toLowerCase())), { name: 'Content-Security-Policy', value: `connect-src ${connectSrc}` }]
}

// The DevTools command that carries out a decision for one paused request.
export function decisionToCommand(params, decision) {
  const requestId = params.requestId
  if (decision.action === 'fulfill')
    return ['Fetch.fulfillRequest', {
      requestId,
      responseCode: decision.status,
      responseHeaders: headerList(decision.headers),
      body: Buffer.from(decision.body ?? '').toString('base64'),
    }]
  if (decision.action === 'continue') return ['Fetch.continueRequest', { requestId, ...(decision.headers ? { headers: headerList(decision.headers) } : {}) }]
  return ['Fetch.failRequest', { requestId, errorReason: 'BlockedByClient' }]
}

// One paused event to the command to send. At the response stage (a document's or a worker
// script's response, held to add the connect-src policy) the request was already judged: the
// response is answered again with its body (getBody) and the policy. A redirect or a failed
// response goes on as it is; a body that cannot be read aborts it. A handler that throws
// aborts the request.
export async function handlePaused(params, handler, { connectSrc, getBody } = {}) {
  if (params.responseStatusCode !== undefined || params.responseErrorReason !== undefined) {
    const status = params.responseStatusCode
    if (params.responseErrorReason !== undefined || !connectSrc || (status >= 300 && status < 400)) return ['Fetch.continueResponse', { requestId: params.requestId }]
    let got
    try {
      got = await getBody(params.requestId)
    } catch {
      return ['Fetch.failRequest', { requestId: params.requestId, errorReason: 'BlockedByClient' }]
    }
    return ['Fetch.fulfillRequest', {
      requestId: params.requestId,
      responseCode: status,
      responseHeaders: withPolicy(params.responseHeaders, connectSrc),
      body: got.base64Encoded ? got.body : Buffer.from(got.body ?? '').toString('base64'),
    }]
  }
  let decision
  try {
    decision = await handler(pausedToRequest(params))
  } catch {
    decision = { action: 'abort' }
  }
  return decisionToCommand(params, decision ?? { action: 'abort' })
}

// ---------- the process ----------

function killGroup(pgid, signal) {
  if (!pgid) return
  try {
    process.kill(-pgid, signal)
  } catch {}
}

const groupAlive = pgid => {
  if (!pgid) return false
  try {
    process.kill(-pgid, 0)
    return true
  } catch {
    return false
  }
}

async function endGroup(pgid) {
  if (!groupAlive(pgid)) return
  killGroup(pgid, 'SIGTERM')
  for (let i = 0; i < 30 && groupAlive(pgid); i++) await sleep(100)
  killGroup(pgid, 'SIGKILL')
}

// Starts the browser in its own process group. Its profile and HOME are inside profileDir.
export async function launchBrowser({
  executable, profileDir, allowHosts = [], path: pathVar = process.env.PATH,
  startTimeoutMs = 20_000, connectTimeoutMs = 10_000, callTimeoutMs = 30_000, onGroup = () => {},
} = {}) {
  fs.mkdirSync(profileDir, { recursive: true, mode: 0o700 })
  const home = path.join(profileDir, 'home')
  fs.mkdirSync(home, { recursive: true, mode: 0o700 })
  const child = spawn(executable, browserArgs({ profileDir: path.join(profileDir, 'profile'), allowHosts }), {
    stdio: ['ignore', 'ignore', 'pipe'],
    env: launchEnv({ path: pathVar, home }),
    detached: true,
  })
  const pgid = child.pid
  if (pgid) onGroup(pgid)
  const fail = async e => {
    child.stderr?.destroy()
    await endGroup(pgid)
    throw e
  }
  let stderr = ''
  let cdp
  try {
    const wsUrl = await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(refuse('browser_failed', `browser_failed: the browser did not start within ${startTimeoutMs / 1000} s`)), startTimeoutMs)
      child.on('error', e => { clearTimeout(timer); reject(refuse('browser_failed', `browser_failed: ${e.message}`)) })
      child.on('exit', code => { clearTimeout(timer); reject(refuse('browser_failed', `browser_failed: the browser exited (${code}): ${stderr.slice(-400)}`)) })
      child.stderr.on('data', d => {
        stderr = (stderr + d).slice(-STDERR_CAP)
        const m = /DevTools listening on (ws:\/\/\S+)/.exec(stderr)
        if (m) { clearTimeout(timer); resolve(m[1]) }
      })
    })
    // The line is all that was needed: keep draining, keep nothing.
    child.stderr.removeAllListeners('data')
    child.stderr.resume()
    cdp = await connect(wsUrl, { connectTimeoutMs, callTimeoutMs })
  } catch (e) {
    return fail(e)
  }
  const pages = new Set()
  return {
    pgid,
    async newPage(setup) {
      try {
        const page = await openPage(cdp, setup, { callTimeoutMs })
        pages.add(page)
        return page
      } catch (e) {
        throw e.code ? e : refuse('capture_failed', `capture_failed: ${e.message}`)
      }
    },
    async close() {
      for (const p of pages) await p.close().catch(() => {})
      await cdp.send('Browser.close', {}, undefined, 2000).catch(() => {})
      cdp.close()
      child.stderr?.destroy()
      await endGroup(pgid)
    },
  }
}

async function connect(wsUrl, { connectTimeoutMs, callTimeoutMs }) {
  if (typeof WebSocket !== 'function') throw refuse('browser_failed', 'browser_failed: this Node has no WebSocket (Node 22 or later is needed)')
  const ws = new WebSocket(wsUrl)
  await new Promise((resolve, reject) => {
    const timer = setTimeout(() => {
      try { ws.close() } catch {}
      reject(refuse('browser_failed', `browser_failed: the DevTools socket did not open within ${connectTimeoutMs / 1000} s`))
    }, connectTimeoutMs)
    ws.onopen = () => { clearTimeout(timer); resolve() }
    ws.onerror = () => { clearTimeout(timer); reject(refuse('browser_failed', 'browser_failed: cannot reach the DevTools socket')) }
  })
  let nextId = 0
  const waiting = new Map()
  const listeners = new Set()
  ws.onmessage = event => {
    let msg
    try {
      msg = JSON.parse(event.data)
    } catch {
      return
    }
    if (msg.id && waiting.has(msg.id)) {
      const { resolve, reject, timer } = waiting.get(msg.id)
      clearTimeout(timer)
      waiting.delete(msg.id)
      if (msg.error) reject(refuse('capture_failed', `capture_failed: ${msg.error.message}`))
      else resolve(msg.result ?? {})
    } else if (msg.method) {
      for (const l of listeners) l(msg)
    }
  }
  ws.onclose = () => {
    for (const { reject, timer } of waiting.values()) {
      clearTimeout(timer)
      reject(refuse('capture_failed', 'capture_failed: the DevTools socket closed'))
    }
    waiting.clear()
  }
  return {
    send(method, params = {}, sessionId, timeoutMs = callTimeoutMs) {
      return new Promise((resolve, reject) => {
        const id = ++nextId
        const timer = setTimeout(() => {
          waiting.delete(id)
          reject(refuse('capture_failed', `capture_failed: ${method} got no answer within ${timeoutMs / 1000} s`))
        }, timeoutMs)
        waiting.set(id, { resolve, reject, timer })
        try {
          ws.send(JSON.stringify({ id, method, params, ...(sessionId ? { sessionId } : {}) }))
        } catch (e) {
          clearTimeout(timer)
          waiting.delete(id)
          reject(refuse('capture_failed', `capture_failed: ${e.message}`))
        }
      })
    },
    listen(fn) {
      listeners.add(fn)
      return () => listeners.delete(fn)
    },
    close() {
      for (const { timer } of waiting.values()) clearTimeout(timer)
      try { ws.close() } catch {}
    },
  }
}

// Every request at the request stage; documents and worker scripts (type Other) again at the
// response stage, for the connect-src policy.
const FETCH_PATTERNS = [
  { urlPattern: '*', requestStage: 'Request' },
  { urlPattern: '*', resourceType: 'Document', requestStage: 'Response' },
  { urlPattern: '*', resourceType: 'Other', requestStage: 'Response' },
]

async function openPage(cdp, setup, { callTimeoutMs }) {
  const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' })
  const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true })
  const send = (method, params, sid = sessionId) => cdp.send(method, params, sid)
  const { width, height, scale = 1, clock, timezone, reducedMotion = true, connectSrc = null } = setup
  let handler = async () => ({ action: 'abort' })
  const sessions = new Set([sessionId])
  const inflight = new Map()
  const docStatus = new Map()
  let lastActivity = Date.now()
  const touch = () => { lastActivity = Date.now() }

  // A target the page starts (a worker, a frame in its own process) is attached paused, gets
  // the same rules, then runs.
  const adopt = async (sid, type) => {
    sessions.add(sid)
    const tries = [
      ['Fetch.enable', { patterns: FETCH_PATTERNS }],
      ['Network.enable', {}],
      ['Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true }],
    ]
    if (type === 'iframe') tries.push(['Page.addScriptToEvaluateOnNewDocument', { source: pinClockScript(clock) }])
    for (const [m, p] of tries) await send(m, p, sid).catch(() => {})
    await send('Runtime.runIfWaitingForDebugger', {}, sid).catch(() => {})
  }

  const unlisten = cdp.listen(async msg => {
    const { method, params } = msg
    if (method === 'Target.targetCreated') {
      // A pop-up window: closed, and the handler hears of it.
      const info = params.targetInfo
      if (info.type === 'page' && info.targetId !== targetId && info.openerId === targetId) {
        await cdp.send('Target.closeTarget', { targetId: info.targetId }).catch(() => {})
        await Promise.resolve(handler({ url: info.url || 'about:blank', method: 'GET', headers: {}, isNavigation: true, kind: 'popup', redirectedFrom: null })).catch(() => {})
      }
      return
    }
    if (!sessions.has(msg.sessionId)) return
    if (method === 'Target.attachedToTarget') {
      await adopt(params.sessionId, params.targetInfo?.type)
    } else if (method === 'Target.detachedFromTarget') {
      sessions.delete(params.sessionId)
      for (const [k, v] of inflight) if (v.sid === params.sessionId) inflight.delete(k)
    } else if (method === 'Fetch.requestPaused') {
      touch()
      const getBody = requestId => send('Fetch.getResponseBody', { requestId }, msg.sessionId)
      const [m, p] = await handlePaused(params, h => handler(h), { connectSrc, getBody })
      await send(m, p, msg.sessionId).catch(() => {})
    } else if (method === 'Network.webSocketCreated') {
      touch()
      // A WebSocket cannot be paused; the handler's answer still stops a capture it refuses.
      await Promise.resolve(handler(webSocketToRequest(params))).catch(() => {})
    } else if (method === 'Network.requestWillBeSent') {
      touch()
      // Keyed by request id alone: a worker's script is asked for on the page's session and
      // finishes on the worker's.
      inflight.set(params.requestId, { sid: msg.sessionId, url: params.request.url })
    } else if (method === 'Network.responseReceived') {
      touch()
      if (params.type === 'Document' && params.loaderId) docStatus.set(params.loaderId, params.response?.status)
    } else if (method === 'Network.loadingFinished' || method === 'Network.loadingFailed') {
      touch()
      inflight.delete(params.requestId)
    }
  })

  await cdp.send('Target.setDiscoverTargets', { discover: true }).catch(() => {})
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
  await send('Fetch.enable', { patterns: FETCH_PATTERNS })
  await send('Target.setAutoAttach', { autoAttach: true, waitForDebuggerOnStart: true, flatten: true }).catch(() => {})

  const evaluate = async (expression, awaitPromise = false) => {
    const r = await send('Runtime.evaluate', { expression, returnByValue: true, awaitPromise })
    if (r.exceptionDetails) throw refuse('capture_failed', `capture_failed: the page threw: ${r.exceptionDetails.exception?.description ?? r.exceptionDetails.text}`)
    return r.result?.value
  }

  return {
    onRequest(fn) { handler = fn },
    // Opens the url. A navigation error (nothing answered) or a document status of 400 or
    // more fails with capture_failed.
    async goto(url) {
      touch()
      const r = await send('Page.navigate', { url })
      if (r.errorText) throw refuse('capture_failed', `capture_failed: opening ${url} failed: ${r.errorText}`)
      if (!r.loaderId) return
      const start = Date.now()
      while (!docStatus.has(r.loaderId)) {
        if (Date.now() - start > callTimeoutMs) throw refuse('capture_failed', `capture_failed: ${url} sent no response within ${callTimeoutMs / 1000} s`)
        await sleep(25)
      }
      const status = docStatus.get(r.loaderId)
      if (!(status < 400)) throw refuse('capture_failed', `capture_failed: ${url} answered ${status}`)
    },
    // Waits for the network to stay quiet for 500 ms, then for fonts and two frames. Returns
    // at once when shouldStop() turns true (the tool has recorded a stop).
    async settle({ timeoutMs = 30_000, shouldStop = () => false } = {}) {
      const start = Date.now()
      const stopped = () => shouldStop()
      await sleep(300)
      for (;;) {
        if (stopped()) return
        if (inflight.size === 0 && Date.now() - lastActivity > 500) break
        if (Date.now() - start > timeoutMs)
          throw refuse('capture_failed', `capture_failed: the page did not go quiet within ${timeoutMs / 1000} s (waiting on ${[...inflight.values()].slice(0, 3).map(v => v.url).join(', ')})`)
        await sleep(100)
      }
      const left = Math.max(1000, Math.min(callTimeoutMs, timeoutMs - (Date.now() - start)))
      // The timer is cleared either way, so a finished capture does not wait it out on exit.
      let timer
      const fonts = await Promise.race([
        evaluate('document.fonts ? document.fonts.ready.then(() => true) : true', true),
        new Promise(r => { timer = setTimeout(() => r(false), left) }),
      ]).finally(() => clearTimeout(timer))
      if (stopped()) return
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
    async screenshot({ maxSide }) {
      const metrics = await send('Page.getLayoutMetrics')
      const content = metrics.cssContentSize ?? metrics.contentSize ?? { height }
      const cssHeight = Math.min(Math.max(height, Math.ceil(content.height)), Math.floor(maxSide / scale))
      const { data } = await send('Page.captureScreenshot', {
        format: 'png',
        captureBeyondViewport: true,
        clip: { x: 0, y: 0, width, height: cssHeight, scale: 1 },
      })
      return Buffer.from(data ?? '', 'base64')
    },
    async close() {
      unlisten()
      await cdp.send('Target.closeTarget', { targetId }, undefined, 2000).catch(() => {})
    },
  }
}
