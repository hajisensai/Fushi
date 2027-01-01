// Minimal Chrome DevTools Protocol (CDP) client over WebSocket using only
// Node built-in modules (no puppeteer / no npm deps). Enough to: launch
// headless Chrome, open a page target, load an HTML string (served from a
// private loopback server, see startPageServer), and run
// Runtime.evaluate to read back JSON-serialisable layout numbers.
//
// Used by TODO-753 horizontal sub-pixel pageStep harness + flutter guard.

import { spawn } from 'node:child_process';
import http from 'node:http';
import net from 'node:net';
import crypto from 'node:crypto';
import os from 'node:os';
import fs from 'node:fs';
import path from 'node:path';

/** Resolve a Chrome/Chromium executable across platforms. Returns null if none. */
export function resolveChrome() {
  const env = process.env.CHROME_PATH || process.env.PUPPETEER_EXECUTABLE_PATH;
  const candidates = [
    env,
    'C:/Program Files/Google/Chrome/Application/chrome.exe',
    'C:/Program Files (x86)/Google/Chrome/Application/chrome.exe',
    '/Applications/Google Chrome.app/Contents/MacOS/Google Chrome',
    '/usr/bin/google-chrome',
    '/usr/bin/google-chrome-stable',
    '/usr/bin/chromium',
    '/usr/bin/chromium-browser',
  ].filter(Boolean);
  for (const c of candidates) {
    try {
      if (fs.existsSync(c)) return c;
    } catch (_) {
      // ignore
    }
  }
  return null;
}

function getJson(url, tries = 24) {
  return new Promise((resolve, reject) => {
    const attempt = (n) => {
      http
        .get(url, (res) => {
          let b = '';
          res.on('data', (d) => (b += d));
          res.on('end', () => {
            try {
              resolve(JSON.parse(b));
            } catch (e) {
              reject(e);
            }
          });
        })
        .on('error', (e) => {
          if (n <= 0) return reject(e);
          setTimeout(() => attempt(n - 1), 250);
        });
    };
    attempt(tries);
  });
}

/**
 * How long a harness process may take when its owner does not say
 * ([HARNESS_BUDGET_VARIABLE], `budgetMs`): less than the 90 s most tests have.
 *
 * It is the only time limit here. How long one command takes says nothing about
 * whether Chrome hangs: a `Runtime.evaluate` runs for as long as the harness's
 * own code in the page does, and longer with other tests on the cores. A limit
 * of 30 s of its own failed lookup_offset_index there with more than half of the
 * process's time left (release run 53103587807). What
 * does say that no answer will come fails at once instead: Chrome gone, its
 * connection closed, the page's renderer crashed.
 */
const HARNESS_BUDGET_MS = 75000;
const HARNESS_BUDGET_VARIABLE = 'FUSHI_HARNESS_BUDGET_MS';

/** Tiny WebSocket client (text frames only) speaking just enough for CDP. */
class CdpSocket {
  constructor(wsUrl) {
    this.wsUrl = wsUrl;
    this.nextId = 1;
    this.pending = new Map();
    this.events = [];
    this.waiters = [];
    this.buf = Buffer.alloc(0);
    this.lost = null;
  }

  async connect(retries = 12) {
    for (let i = 0; ; i++) {
      try {
        await this._connectOnce();
        return;
      } catch (e) {
        if (i >= retries || e.code !== 'ECONNREFUSED') throw e;
        await new Promise((r) => setTimeout(r, 150));
      }
    }
  }

  _connectOnce() {
    const u = new URL(this.wsUrl);
    return new Promise((resolve, reject) => {
      const key = crypto.randomBytes(16).toString('base64');
      const sock = net.connect(
        Number(u.port),
        u.hostname,
        () => {
          const req =
            `GET ${u.pathname}${u.search} HTTP/1.1\r\n` +
            `Host: ${u.host}\r\n` +
            'Upgrade: websocket\r\n' +
            'Connection: Upgrade\r\n' +
            `Sec-WebSocket-Key: ${key}\r\n` +
            'Sec-WebSocket-Version: 13\r\n\r\n';
          sock.write(req);
        }
      );
      this.sock = sock;
      let handshakeDone = false;
      sock.on('data', (chunk) => {
        if (!handshakeDone) {
          this.buf = Buffer.concat([this.buf, chunk]);
          const sep = this.buf.indexOf('\r\n\r\n');
          if (sep === -1) return;
          const header = this.buf.slice(0, sep).toString();
          if (!/101/.test(header)) {
            reject(new Error('WS handshake failed: ' + header.split('\r\n')[0]));
            return;
          }
          handshakeDone = true;
          this.buf = this.buf.slice(sep + 4);
          resolve();
          this._drain();
        } else {
          this.buf = Buffer.concat([this.buf, chunk]);
          this._drain();
        }
      });
      sock.on('error', reject);
      sock.on('close', () => {
        if (handshakeDone) this.fail(new Error('Chrome closed the DevTools connection'));
      });
    });
  }

  /** No answer or event comes any more: everything waiting for one fails. */
  fail(error) {
    if (this.lost) return;
    this.lost = error;
    const waiting = [...this.pending.values(), ...this.waiters];
    this.pending.clear();
    this.waiters = [];
    for (const { what, reject } of waiting) {
      reject(new Error(`${error.message} (waiting for ${what()})`));
    }
  }

  /** What is waited for, for a message. */
  waitingFor() {
    return [...this.pending.values(), ...this.waiters].map((w) => w.what());
  }

  _drain() {
    // Parse server->client text frames (no masking from server).
    while (this.buf.length >= 2) {
      const b0 = this.buf[0];
      const b1 = this.buf[1];
      const opcode = b0 & 0x0f;
      const masked = (b1 & 0x80) !== 0;
      let len = b1 & 0x7f;
      let offset = 2;
      if (len === 126) {
        if (this.buf.length < 4) return;
        len = this.buf.readUInt16BE(2);
        offset = 4;
      } else if (len === 127) {
        if (this.buf.length < 10) return;
        len = Number(this.buf.readBigUInt64BE(2));
        offset = 10;
      }
      if (masked) offset += 4;
      if (this.buf.length < offset + len) return;
      const payload = this.buf.slice(offset, offset + len);
      this.buf = this.buf.slice(offset + len);
      if (opcode === 0x8) {
        // close
        try {
          this.sock.end();
        } catch (_) {}
        return;
      }
      if (opcode === 0x1 || opcode === 0x0) {
        try {
          const msg = JSON.parse(payload.toString());
          if (msg.id && this.pending.has(msg.id)) {
            const { resolve, reject } = this.pending.get(msg.id);
            this.pending.delete(msg.id);
            if (msg.error) reject(new Error(JSON.stringify(msg.error)));
            else resolve(msg.result);
          } else if (msg.method) {
            this.events.push(msg);
            this._wake(msg);
            if (msg.method === 'Inspector.targetCrashed') {
              this.fail(new Error('the renderer of the page crashed'));
            }
          }
        } catch (_) {
          // ignore non-JSON
        }
      }
    }
  }

  _sendFrame(text) {
    const payload = Buffer.from(text);
    const len = payload.length;
    let header;
    if (len < 126) {
      header = Buffer.from([0x81, 0x80 | len]);
    } else if (len < 65536) {
      header = Buffer.alloc(4);
      header[0] = 0x81;
      header[1] = 0x80 | 126;
      header.writeUInt16BE(len, 2);
    } else {
      header = Buffer.alloc(10);
      header[0] = 0x81;
      header[1] = 0x80 | 127;
      header.writeBigUInt64BE(BigInt(len), 2);
    }
    const mask = crypto.randomBytes(4);
    const masked = Buffer.alloc(len);
    for (let i = 0; i < len; i++) masked[i] = payload[i] ^ mask[i % 4];
    this.sock.write(Buffer.concat([header, mask, masked]));
  }

  _wake(msg) {
    this.waiters = this.waiters.filter((w) => {
      if (w.method !== msg.method) return true;
      w.resolve(msg);
      return false;
    });
  }

  /** `name` and how long it has been waited for. */
  _since(name, describe = () => '') {
    const from = Date.now();
    return () => `${name} for ${Date.now() - from} ms${describe()}`;
  }

  /**
   * Resolves with the first event named `method` received since `events` was
   * last cleared (at once if it already arrived).
   */
  waitForEvent(method, describe) {
    const seen = this.events.find((e) => e.method === method);
    if (seen) return Promise.resolve(seen);
    if (this.lost) return Promise.reject(this.lost);
    return new Promise((resolve, reject) => {
      this.waiters.push({ method, resolve, reject, what: this._since(method, describe) });
    });
  }

  send(method, params = {}) {
    if (this.lost) return Promise.reject(this.lost);
    const id = this.nextId++;
    const msg = JSON.stringify({ id, method, params });
    return new Promise((resolve, reject) => {
      this.pending.set(id, { resolve, reject, what: this._since(method) });
      this._sendFrame(msg);
    });
  }

  close() {
    // By the harness: what it still waits for, it does not want any more.
    this.lost = new Error('the driver is closed');
    this.pending.clear();
    this.waiters = [];
    try {
      this.sock.end();
    } catch (_) {}
  }
}

// Cold start (spawn -> DevTools listening -> page target -> Page.enable /
// Runtime.enable) waits on Chrome's own signals alone: the
// `DevTools listening on ws://...` stderr line that puppeteer also waits on,
// which Chrome prints from the same ServerStarted callback that writes
// DevToolsActivePort; then the CDP replies. A spawn error or early exit (by code
// or by signal) rejects at once with Chrome's stderr.
const STDERR_TAIL_CHARS = 16384;

/**
 * Keep draining Chrome's stderr for its whole life (an undrained pipe would
 * eventually block Chrome's logging writes) while retaining a bounded tail
 * for failure messages.
 */
function captureStderr(proc) {
  let tail = '';
  proc.stderr.setEncoding('utf8');
  proc.stderr.on('data', (chunk) => {
    tail = (tail + chunk).slice(-STDERR_TAIL_CHARS);
  });
  // A broken pipe after we kill Chrome is expected; never crash the harness.
  proc.stderr.on('error', () => {});
  return { text: () => tail };
}

/**
 * Wait for Chrome to announce its browser DevTools WebSocket on stderr and
 * resolve with the port it bound (`--remote-debugging-port=0` = ephemeral, so
 * concurrent processes never collide). Rejects immediately if Chrome fails to
 * spawn or exits before becoming ready.
 */
function waitForDevToolsPort(proc, stderrLog) {
  const startedAt = Date.now();
  return new Promise((resolve, reject) => {
    let settled = false;
    let scanned = '';
    const describe = () => {
      const tail = stderrLog.text().trim();
      return tail ? '\n--- chrome stderr (tail) ---\n' + tail : ' (chrome wrote no stderr)';
    };
    const finish = (err, port) => {
      if (settled) return;
      settled = true;
      proc.stderr.off('data', onData);
      proc.off('exit', onExit);
      proc.off('error', onError);
      if (err) reject(err);
      else resolve(port);
    };
    const onData = (chunk) => {
      scanned = (scanned + chunk).slice(-STDERR_TAIL_CHARS);
      const m = /DevTools listening on ws:\/\/[^\s/]+:(\d+)\//.exec(scanned);
      if (m) finish(null, Number(m[1]));
    };
    const onExit = (code, signal) => {
      finish(new Error('chrome exited before DevTools was ready (code ' + code +
        ', signal ' + signal + ', after ' + (Date.now() - startedAt) + 'ms)' + describe()));
    };
    const onError = (e) => {
      finish(new Error('chrome failed to spawn: ' + e.message));
    };
    proc.stderr.on('data', onData);
    proc.once('exit', onExit);
    proc.once('error', onError);
    // The process may already be gone before the listeners were attached.
    if (proc.exitCode !== null || proc.signalCode !== null) {
      onExit(proc.exitCode, proc.signalCode);
    }
  });
}

/**
 * Sandbox flags for the pages the driver serves. Without `allow-same-origin`
 * the document gets an opaque origin, as a `data:` document does (storage and
 * cookies throw, `origin` is "null", a sandboxed child iframe stays
 * cross-origin to it); everything else a top-level `data:` page may do stays
 * allowed.
 */
const PAGE_SANDBOX_CSP =
  'sandbox allow-scripts allow-forms allow-modals allow-popups ' +
  'allow-popups-to-escape-sandbox allow-pointer-lock allow-downloads ' +
  'allow-presentation allow-orientation-lock allow-top-navigation';

/**
 * Serves each page the driver loads from a private loopback HTTP server.
 *
 * Why not a `data:` URL: the page travels inside the URL, so Chrome has to
 * carry, parse and percent-decode a URL three times the size of the HTML in
 * the browser process before the renderer even sees it. For the harnesses that
 * inline the production popup / reader scripts (~460 KB) that cost 1.4-2.3 s
 * per load on an idle 2026 desktop versus 0.1-0.2 s served over HTTP, and a
 * harness loads 20+ pages -- on a CPU-starved CI runner the popup sandbox
 * suite went past its 80 s budget from page loads alone. Each page gets a
 * fresh path (no cache) and stays servable while it is one of the last
 * [KEPT_PAGES] (Chrome may fetch a navigation again), with [PAGE_SANDBOX_CSP]
 * so its origin stays opaque like the `data:` page it replaces. Relative
 * subresources 404, which fails them the same way an unresolvable relative
 * URL in `data:` does.
 */
const KEPT_PAGES = 8;

async function startPageServer() {
  const pages = new Map();
  const served = new Set();
  let seq = 0;
  const server = http.createServer((req, res) => {
    const html = pages.get(req.url);
    if (html === undefined) {
      res.statusCode = 404;
      res.end();
      return;
    }
    served.add(req.url);
    res.setHeader('content-type', 'text/html; charset=utf-8');
    res.setHeader('cache-control', 'no-store');
    res.setHeader('content-security-policy', PAGE_SANDBOX_CSP);
    res.end(html);
  });
  await new Promise((resolve, reject) => {
    server.once('error', reject);
    server.listen(0, '127.0.0.1', resolve);
  });
  const port = server.address().port;
  return {
    /** Registers `html` and returns the URL that serves it (once). */
    urlFor(html) {
      const p = `/page/${++seq}`;
      pages.set(p, html);
      for (const old of pages.keys()) {
        if (pages.size <= KEPT_PAGES) break;
        pages.delete(old);
        served.delete(old);
      }
      return `http://127.0.0.1:${port}${p}`;
    },
    /** Whether Chrome has fetched the page behind `url` at least once. */
    wasServed(url) {
      return served.has(new URL(url).pathname);
    },
    close() {
      pages.clear();
      try {
        server.closeAllConnections?.();
      } catch (_) {}
      server.close();
    },
  };
}

/**
 * Launch headless Chrome, open one page, return a driver with `evalOnPage(html, expr)`.
 * The driver loads `html` (served once from a private loopback server, see
 * [startPageServer]), waits for load, then evaluates `expr` (a JS expression
 * string returning a JSON value; `undefined` reads back as null) and returns it.
 * `args` are extra Chrome switches (e.g. an autoplay policy).
 *
 * `budgetMs` is how long this process may run, from its start: whoever starts
 * the harness says so ([HARNESS_BUDGET_VARIABLE]), or the harness does. At its
 * end, unless the driver is closed by then, the process says what it waited for,
 * takes Chrome down and exits with 1, before its owner kills it without a word.
 */
export async function launchChromeDriver({
  args = [],
  budgetMs = Number(process.env[HARNESS_BUDGET_VARIABLE] || HARNESS_BUDGET_MS),
} = {}) {
  const chromePath = resolveChrome();
  if (!chromePath) throw new Error('NO_CHROME');
  const pageServer = await startPageServer();
  const userDir = fs.mkdtempSync(path.join(os.tmpdir(), 'rph-chrome-'));
  const proc = spawn(
    chromePath,
    [
      '--headless=new',
      // On macOS Chrome runs from a copy of itself that only a clean exit
      // removes, and this one is killed (worker_cache.sh chrome_clones).
      '--disable-features=MacAppCodeSignClone',
      // Windows Chrome launched from an elevated (admin, UAC split-token)
      // process relaunches itself de-elevated through the shell and the
      // process we spawned exits 0 at once with no stderr, so the
      // "DevTools listening" line never reaches us and the relaunched
      // browser is orphaned (BUG-5891). This flag is what Chrome appends to
      // its own relaunch to stop the loop; elsewhere it is a no-op.
      '--do-not-de-elevate',
      '--disable-gpu',
      '--no-sandbox',
      '--disable-dev-shm-usage',
      `--user-data-dir=${userDir}`,
      // Ephemeral port: let Chrome pick a free port and report it on stderr
      // ("DevTools listening on ws://..."). A fixed/random port in a shared
      // range races with concurrent processes (collision -> the loser never
      // binds -> ECONNREFUSED). Port 0 + reading the real port removes both
      // the collision and the connect-before-listen race.
      '--remote-debugging-port=0',
      '--remote-allow-origins=*',
      // Hermetic network: every host name except localhost fails to resolve
      // at once, and no system proxy is consulted. The reader CSS points its
      // fonts at the app's virtual host (https://fushi.local/...), which the
      // harnesses do not serve; on Windows a `.local` name goes to
      // mDNS / LLMNR and took ~27 s to fail, holding every such page's load
      // event that long (VN / highlight suites ran 100+ s, or were evaluated
      // half-loaded). The outcome -- the font request fails -- is unchanged,
      // it just fails in milliseconds (BUG-3779). `MAP *` matches IP literals too, so the
      // loopback the harness servers listen on is excluded explicitly.
      '--host-resolver-rules=MAP * ~NOTFOUND, EXCLUDE localhost, EXCLUDE 127.0.0.1',
      '--no-proxy-server',
      '--window-size=1280,800',
      ...args,
      'about:blank',
    ],
    // stderr is piped: it carries the readiness signal and, on failure, the
    // reason Chrome did not come up.
    { stdio: ['ignore', 'ignore', 'pipe'] }
  );
  const stderrLog = captureStderr(proc);

  let sock;
  const budget = setTimeout(() => {
    const waiting = sock ? sock.waitingFor() : ['Chrome to listen'];
    fs.writeSync(2, `HARNESS TIMEOUT: not done ${budgetMs} ms after its start, waiting for ` +
      `${waiting.join(', ') || 'nothing of Chrome'}\n` +
      `--- chrome stderr (tail) ---\n${stderrLog.text().trim()}\n`);
    close();
    process.exit(1);
  }, Math.max(1, budgetMs - process.uptime() * 1000));
  // A harness that ends on an error it does not catch leaves no Chrome behind.
  const killChrome = () => proc.kill('SIGKILL');
  process.once('exit', killChrome);
  // By its exit, or when the connection closes first.
  proc.once('exit', (code, signal) => sock && sock.fail(
    new Error(`chrome exited (code ${code}, signal ${signal})\n${stderrLog.text().trim()}`)));
  try {
    const port = await waitForDevToolsPort(proc, stderrLog);
    const targets = await getJson(`http://127.0.0.1:${port}/json`);
    const page = targets.find((t) => t.type === 'page');
    if (!page) throw new Error('no page target');
    sock = new CdpSocket(page.webSocketDebuggerUrl);
    await sock.connect();
    // Still part of cold start: these wait for the renderer to come up.
    await sock.send('Page.enable');
    await sock.send('Runtime.enable');
    // For Inspector.targetCrashed: Chrome stays, and answers nothing more.
    await sock.send('Inspector.enable');
  } catch (e) {
    close();
    throw e;
  }

  // Navigate to `url` and wait for its load event. The load event is the
  // readiness signal. A page that never finishes loading is what the process
  // says it waited for, with its URL and size -- it used to be evaluated anyway
  // after 8 s, so a slow load surfaced later as an unrelated "X is not defined" /
  // "reading 'length' of undefined" from the harness.
  async function navigate(url, describe = () => '') {
    sock.events.length = 0;
    await sock.send('Page.navigate', { url });
    await sock.waitForEvent('Page.loadEventFired', () => ` (${url}${describe()})`);
  }

  // Load `html` from the private page server (see [startPageServer]).
  async function load(html) {
    const url = pageServer.urlFor(html);
    await navigate(url, () =>
      `, ${html.length} chars, ${pageServer.wasServed(url) ? 'served' : 'never requested'}`);
  }

  // Evaluate `expr` (a JS expression; a Promise result is awaited) on the
  // current page and return its JSON value.
  async function evaluate(expr) {
    const res = await sock.send('Runtime.evaluate', {
      expression: `Promise.resolve((function(){ return (${expr}); })())` +
        '.then((v) => JSON.stringify(v === undefined ? null : v))',
      awaitPromise: true,
      returnByValue: true,
    });
    if (res.exceptionDetails) {
      throw new Error('eval exception: ' + JSON.stringify(res.exceptionDetails));
    }
    return JSON.parse(res.result.value);
  }

  async function evalOnPage(html, expr) {
    await load(html);
    // Give layout one more frame.
    await sock.send('Runtime.evaluate', {
      expression: 'new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))',
      awaitPromise: true,
    });
    // A Promise result is awaited (cases that must wait for a frame / observer);
    // a plain value resolves unchanged.
    return evaluate(expr);
  }

  async function snap(html, preExpr, vw, vh) {
    if (vw && vh) {
      await sock.send('Emulation.setDeviceMetricsOverride', { width: vw, height: vh, deviceScaleFactor: 1, mobile: false });
    }
    await load(html);
    if (preExpr) {
      await sock.send('Runtime.evaluate', { expression: preExpr, returnByValue: true });
    }
    await sock.send('Runtime.evaluate', {
      expression: 'new Promise(r=>requestAnimationFrame(()=>requestAnimationFrame(r)))',
      awaitPromise: true,
    });
    const shot = await sock.send('Page.captureScreenshot', { format: 'png' });
    return shot.data;
  }

  // Evaluate on the page last loaded, without navigating.
  const evalHere = evaluate;

  // PNG (base64) of a rect of the current page given in client (getBoundingClientRect)
  // coordinates, at scale 1. The CDP clip is in document coordinates, which differ from
  // client ones whenever the viewport is scrolled — including a vertical-rl document wider
  // than the viewport, whose initial position is its right edge — so add the visual
  // layout viewport's page offset (client rects are relative to it).
  async function capture(clip) {
    const metrics = await sock.send('Page.getLayoutMetrics', {});
    const lv = metrics.cssLayoutViewport || metrics.layoutViewport || { pageX: 0, pageY: 0 };
    const shot = await sock.send('Page.captureScreenshot', {
      format: 'png',
      clip: { x: clip.x + lv.pageX, y: clip.y + lv.pageY, width: clip.width, height: clip.height, scale: 1 },
    });
    return shot.data;
  }

  function close() {
    clearTimeout(budget);
    process.off('exit', killChrome);
    try {
      sock && sock.close();
    } catch (_) {}
    try {
      proc.kill();
    } catch (_) {}
    try {
      proc.stderr.destroy();
    } catch (_) {}
    try {
      fs.rmSync(userDir, { recursive: true, force: true });
    } catch (_) {}
    pageServer.close();
  }

  // Raw CDP command (trusted Input.dispatch* events, metrics overrides) for harnesses that need
  // real input rather than synthetic DOM events.
  const send = (method, params) => sock.send(method, params);

  // A script that runs at document start of every later navigation, before the page's own
  // scripts (what a WebView's AT_DOCUMENT_START user script does).
  async function addInitScript(source) {
    await send('Page.addScriptToEvaluateOnNewDocument', { source });
  }

  // A real (trusted) left click through Chrome's input pipeline: the events are isTrusted and
  // grant user activation, which a dispatched DOM event never does.
  async function click(x, y) {
    await send('Input.dispatchMouseEvent', { type: 'mouseMoved', x, y });
    await send('Input.dispatchMouseEvent', { type: 'mousePressed', x, y, button: 'left', buttons: 1, clickCount: 1 });
    await send('Input.dispatchMouseEvent', { type: 'mouseReleased', x, y, button: 'left', buttons: 0, clickCount: 1 });
  }

  // A real key press (down + up). With `text` the key down also types it (keypress / input);
  // without, it is a raw key down, as for arrows or modifiers. `repeat` marks the key down as
  // an auto-repeat of a held key.
  async function pressKey({ key, code, keyCode, text, repeat = false }) {
    const fields = { key, code, windowsVirtualKeyCode: keyCode };
    await send('Input.dispatchKeyEvent', {
      ...fields,
      type: text === undefined ? 'rawKeyDown' : 'keyDown',
      text,
      autoRepeat: repeat,
    });
    await send('Input.dispatchKeyEvent', { ...fields, type: 'keyUp' });
  }

  return {
    evalOnPage, evalHere, load, navigate, capture, snap, send, addInitScript, click, pressKey, close,
  };
}
