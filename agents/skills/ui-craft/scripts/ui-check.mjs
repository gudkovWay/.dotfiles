#!/usr/bin/env node
// Deterministic headless Chromium UI gate for ui-craft (zero npm dependencies, Node 22+).
// Usage: ui-check.mjs <url | file.html> [--widths 1280,390] [--theme dark|light] [--check-hex] [--ux] [--json]
import { spawn } from 'node:child_process';
import { createReadStream, existsSync, mkdtempSync, rmSync, statSync } from 'node:fs';
import { createServer } from 'node:http';
import { tmpdir } from 'node:os';
import { dirname, extname, join, relative, resolve, sep } from 'node:path';

const MIME = { '.html': 'text/html; charset=utf-8', '.htm': 'text/html; charset=utf-8', '.css': 'text/css; charset=utf-8', '.js': 'text/javascript; charset=utf-8', '.mjs': 'text/javascript; charset=utf-8', '.json': 'application/json', '.svg': 'image/svg+xml', '.png': 'image/png', '.jpg': 'image/jpeg', '.webp': 'image/webp', '.woff2': 'font/woff2' };
const args = process.argv.slice(2);
const popVal = (k, def) => { const i = args.indexOf('--' + k); if (i === -1) return def; const v = args[i + 1]; args.splice(i, 2); return v; };
const popFlag = (k) => { const i = args.indexOf('--' + k); if (i === -1) return false; args.splice(i, 1); return true; };

if (args.includes('-h') || args.includes('--help')) {
  console.log('usage: ui-check.mjs <url | file.html> [--widths 1280,390] [--theme dark|light] [--check-hex] [--ux] [--json]');
  process.exit(0);
}
const widths = popVal('widths', '1280,390').split(',').map(Number).filter((n) => Number.isFinite(n) && n >= 240);
const theme = popVal('theme', 'dark') === 'light' ? 'light' : 'dark';
const checkHex = popFlag('check-hex');
const checkUx = popFlag('ux');
const asJson = popFlag('json');
const target = args[0];
if (!target || target.startsWith('--') || widths.length < 2) {
  console.error('usage: ui-check.mjs <url | file.html> [--widths 1280,390] [--theme dark|light] [--check-hex] [--ux] [--json] (>= 2 widths required)');
  process.exit(2);
}

const chromeExe = [process.env.CHROME_PATH, '/usr/bin/chromium', '/usr/bin/google-chrome', '/usr/bin/chromium-browser', '/usr/bin/google-chrome-stable'].find((p) => p && existsSync(p));
if (!chromeExe) { console.error('No Chromium/Chrome binary found (set CHROME_PATH)'); process.exit(2); }

async function startServer(filePath) {
  const file = resolve(filePath);
  if (!existsSync(file)) throw new Error(`No such file: ${file}`);
  const root = dirname(file);
  const server = createServer((req, res) => {
    try {
      const f = resolve(join(root, decodeURIComponent(new URL(req.url, 'http://x').pathname)));
      if (f !== root && !f.startsWith(root + sep)) { res.writeHead(403); return res.end(); }
      const st = statSync(f);
      res.writeHead(200, { 'content-type': MIME[extname(f).toLowerCase()] || 'application/octet-stream', 'content-length': st.size, 'cache-control': 'no-store' });
      createReadStream(f).pipe(res);
    } catch { res.writeHead(404); res.end('not found'); }
  });
  await new Promise((r) => server.listen(0, '127.0.0.1', r));
  return { server, url: `http://127.0.0.1:${server.address().port}/${encodeURIComponent(relative(root, file))}` };
}

async function launchCdp() {
  const dir = mkdtempSync(join(tmpdir(), 'ui-check-chrome-'));
  const proc = spawn(chromeExe, [
    '--headless=new', '--remote-debugging-port=0', `--user-data-dir=${dir}`, '--no-first-run',
    '--no-default-browser-check', '--mute-audio', '--hide-scrollbars', '--force-color-profile=srgb',
    '--disable-features=Translate,MediaRouter', '--enable-unsafe-swiftshader', 'about:blank',
  ], { stdio: ['ignore', 'ignore', 'pipe'] });
  const wsUrl = await new Promise((res, rej) => {
    let buf = ''; const t = setTimeout(() => rej(new Error('Chromium launch timeout')), 20000);
    proc.stderr.on('data', (d) => { buf += d.toString(); const m = buf.match(/DevTools listening on (ws:\/\/\S+)/); if (m) { clearTimeout(t); res(m[1]); } });
    proc.on('exit', (c) => { clearTimeout(t); rej(new Error(`Chromium exited ${c}: ${buf.slice(-300)}`)); });
  });
  const ws = new WebSocket(wsUrl);
  await new Promise((res, rej) => { ws.onopen = res; ws.onerror = () => rej(new Error('CDP WebSocket error')); });
  let nextId = 1; const pending = new Map(); const listeners = new Map();
  ws.onmessage = (ev) => {
    const m = JSON.parse(typeof ev.data === 'string' ? ev.data : Buffer.from(ev.data).toString());
    if (m.id && pending.has(m.id)) { const p = pending.get(m.id); clearTimeout(p.t); pending.delete(m.id); m.error ? p.rej(new Error(m.error.message)) : p.res(m.result); }
    else if (m.method) for (const fn of listeners.get((m.sessionId || '') + '|' + m.method) || []) fn(m.params);
  };
  const send = (method, params = {}, sessionId) => new Promise((res, rej) => {
    const id = nextId++; const t = setTimeout(() => { pending.delete(id); rej(new Error(`CDP timeout: ${method}`)); }, 20000);
    pending.set(id, { res, rej, t }); ws.send(JSON.stringify(sessionId ? { id, method, params, sessionId } : { id, method, params }));
  });
  const on = (sid, method, fn) => { const k = sid + '|' + method; if (!listeners.has(k)) listeners.set(k, new Set()); listeners.get(k).add(fn); return () => listeners.get(k)?.delete(fn); };
  const close = async () => {
    try { await send('Browser.close'); } catch {}
    try { ws.close(); } catch {}
    try { proc.kill('SIGKILL'); } catch {}
    try { rmSync(dir, { recursive: true, force: true, maxRetries: 3, retryDelay: 50 }); } catch {}
  };
  return { send, on, close };
}

function pageAudit(cfg) {
  const sel = (el) => el.id ? `#${el.id}` : el.tagName.toLowerCase() + (typeof el.className === 'string' && el.className.trim() ? '.' + el.className.trim().split(/\s+/).slice(0, 2).join('.') : '');
  const parseRgba = (s) => { const m = s && s.match(/rgba?\(\s*([\d.]+)[,\s]+([\d.]+)[,\s]+([\d.]+)(?:[\s,/]+([\d.]+))?/); return m ? [+m[1], +m[2], +m[3], m[4] === undefined ? 1 : +m[4]] : [0, 0, 0, 0]; };
  const blend = (fg, bg) => { const a = fg[3]; return [fg[0] * a + bg[0] * (1 - a), fg[1] * a + bg[1] * (1 - a), fg[2] * a + bg[2] * (1 - a), 1]; };
  const lum = ([r, g, b]) => [r, g, b].map((c) => { const v = c / 255; return v <= 0.03928 ? v / 12.92 : ((v + 0.055) / 1.055) ** 2.4; }).reduce((s, v, i) => s + v * [0.2126, 0.7152, 0.0722][i], 0);
  const ratio = (c1, c2) => { const [l1, l2] = [lum(c1), lum(c2)]; return (Math.max(l1, l2) + 0.05) / (Math.min(l1, l2) + 0.05); };
  const hiddenByStyle = (el) => { for (let p = el; p && p.nodeType === 1; p = p.parentElement) { if (p.hidden || p.getAttribute('aria-hidden') === 'true') return true; const cs = getComputedStyle(p); if (cs.display === 'none' || cs.visibility === 'hidden' || parseFloat(cs.opacity) === 0) return true; } return false; };
  const effBg = (el) => { const chain = []; for (let p = el; p && p.nodeType === 1; p = p.parentElement) chain.push(parseRgba(getComputedStyle(p).backgroundColor)); let acc = cfg.theme === 'dark' ? [0, 0, 0, 1] : [255, 255, 255, 1]; for (let i = chain.length - 1; i >= 0; i--) acc = blend(chain[i], acc); return acc; };
  const violations = [];
  const uxAdvisory = [];

  // 1. Horizontal overflow
  const sw = document.documentElement.scrollWidth, cw = document.documentElement.clientWidth;
  if (sw > cw + 1) {
    let culprit = 'documentElement';
    for (const el of document.querySelectorAll('body *')) { const r = el.getBoundingClientRect(); if (r.right > cw + 1) { culprit = sel(el); break; } }
    violations.push({ rule: 'horizontal-overflow', width: cfg.width, scrollWidth: sw, clientWidth: cw, overflowPx: Math.round(sw - cw), culprit });
  }

  // 2. WCAG text contrast
  const seenText = new Set();
  const tw = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  for (let n = tw.nextNode(); n; n = tw.nextNode()) {
    const txt = n.nodeValue.trim(); const el = n.parentElement;
    if (!txt || !el || el.closest('script,style,noscript,svg') || hiddenByStyle(el) || seenText.has(el)) continue;
    const r = el.getBoundingClientRect(); if (r.width < 1 || r.height < 1) continue;
    seenText.add(el);
    const cs = getComputedStyle(el); const bg = effBg(el); const fg = blend(parseRgba(cs.color), bg);
    const fs = parseFloat(cs.fontSize) || 16; const fw = parseInt(cs.fontWeight, 10) || 400;
    const req = (fs >= 24 || (fs >= 18.66 && fw >= 700)) ? 3.0 : 4.5;
    const cr = ratio(fg, bg);
    if (cr < req) violations.push({ rule: 'contrast', width: cfg.width, selector: sel(el), text: txt.slice(0, 40), ratio: +cr.toFixed(2), required: req, fg: cs.color, bg: `rgb(${bg.slice(0, 3).map(Math.round).join(', ')})` });
  }

  // 3. Clipped or zero-rect interactive elements
  const iSel = 'a[href],button,input:not([type="hidden"]),select,textarea,[role="button"],[role="link"],[tabindex]:not([tabindex="-1"])';
  for (const el of document.querySelectorAll(iSel)) {
    if (hiddenByStyle(el)) continue;
    const r = el.getBoundingClientRect();
    const label = (el.innerText || el.getAttribute('aria-label') || el.value || '').trim().slice(0, 40);
    if (r.width <= 0 || r.height <= 0) { violations.push({ rule: 'zero-rect-interactive', width: cfg.width, selector: sel(el), text: label, rect: { w: r.width, h: r.height } }); continue; }
    const cs = getComputedStyle(el);
    let reason = '';
    if ((['hidden', 'clip'].includes(cs.overflowX) && el.scrollWidth > el.clientWidth + 2) || (['hidden', 'clip'].includes(cs.overflowY) && el.scrollHeight > el.clientHeight + 2)) reason = 'self-clipped';
    else if (r.right > window.innerWidth + 2 || r.left < -2) reason = 'viewport-edge-clipped';
    else for (let p = el.parentElement; p && p !== document.documentElement; p = p.parentElement) {
      const pcs = getComputedStyle(p); const pr = p.getBoundingClientRect();
      if ((['hidden', 'clip'].includes(pcs.overflowX) && (r.right > pr.right + 2 || r.left < pr.left - 2)) || (['hidden', 'clip'].includes(pcs.overflowY) && (r.bottom > pr.bottom + 2 || r.top < pr.top - 2))) { reason = `clipped-by(${sel(p)})`; break; }
    }
    if (reason) violations.push({ rule: 'clipped-interactive', width: cfg.width, selector: sel(el), text: label, reason });
  }

  // 4. Optional hardcoded hex outside CSS custom properties
  if (cfg.checkHex) {
    const hexRe = /#(?:[0-9a-f]{3,4}|[0-9a-f]{6}|[0-9a-f]{8})\b/i;
    const scanDecls = (cssText, source) => {
      const clean = cssText.replace(/\/\*[\s\S]*?\*\//g, '');
      for (const m of clean.matchAll(/([a-zA-Z0-9_-]+)\s*:\s*([^;{}]+)/g)) {
        const prop = m[1].trim(), val = m[2].trim();
        if (!prop.startsWith('--') && hexRe.test(val)) violations.push({ rule: 'hardcoded-hex', source, property: prop, value: val.slice(0, 60) });
      }
    };
    document.querySelectorAll('style').forEach((s, i) => scanDecls(s.textContent || '', `style[${i}]`));
    document.querySelectorAll('[style]').forEach((el) => scanDecls(el.getAttribute('style') || '', `inline:${sel(el)}`));
  }
  // 5. Optional advisory UX DOM heuristics (--ux, never alters exit code)
  if (cfg.checkUx) {
    // 5a. squished-flex-child
    for (const el of document.querySelectorAll('body *')) {
      if (hiddenByStyle(el)) continue;
      const cs = getComputedStyle(el);
      if (!['flex', 'inline-flex'].includes(cs.display)) continue;
      if (!['row', 'row-reverse'].includes(cs.flexDirection)) continue;
      if (['auto', 'scroll'].includes(cs.overflowX)) continue;
      const pr = el.getBoundingClientRect();
      if (pr.width < 1 || pr.height < 1) continue;
      const squished = [];
      for (const child of el.children) {
        if (hiddenByStyle(child)) continue;
        const cr = child.getBoundingClientRect();
        if (cr.width <= 0 || cr.height <= 0) continue;
        const clipped = child.scrollWidth > child.clientWidth + 2 || cr.right > pr.right + 2;
        const compressed = cr.width < 24 && (child.scrollWidth > cr.width + 1 || (child.innerText || '').trim().length > 0 || child.matches('button,a,input,select,textarea,[role="button"]'));
        if (clipped || compressed) squished.push(`${sel(child)}(${Math.round(cr.width)}px)`);
      }
      if (squished.length > 0) {
        uxAdvisory.push({ rule: 'squished-flex-child', viewport: cfg.width, count: squished.length, selector: sel(el), snippet: squished.slice(0, 4).join(', ') });
      }
    }

    // 5b. competing-text-inputs
    const textInputTypes = new Set(['', 'text', 'search', 'email', 'url', 'tel', 'password', 'number']);
    const visibleInputs = [];
    for (const el of document.querySelectorAll('textarea,input,[contenteditable="true"],[role="textbox"]')) {
      if (hiddenByStyle(el)) continue;
      if (el.tagName === 'INPUT' && !textInputTypes.has((el.getAttribute('type') || '').toLowerCase())) continue;
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) continue;
      if (r.bottom > 0 && r.top < window.innerHeight && r.right > 0 && r.left < window.innerWidth) visibleInputs.push(el);
    }
    if (visibleInputs.length >= 2) {
      uxAdvisory.push({
        rule: 'competing-text-inputs',
        viewport: cfg.width,
        count: visibleInputs.length,
        selector: visibleInputs.slice(0, 4).map(sel).join(', '),
        snippet: visibleInputs.slice(0, 4).map((el) => (el.getAttribute('placeholder') || el.getAttribute('aria-label') || el.getAttribute('name') || sel(el)).slice(0, 30)).join(' | '),
      });
    }

    // 5c. nested-scroll-container
    const isScrollableY = (el) => {
      if (!el || el === document.documentElement || el === document.body || hiddenByStyle(el)) return false;
      const cs = getComputedStyle(el);
      return ['auto', 'scroll'].includes(cs.overflowY) && el.scrollHeight > el.clientHeight + 4;
    };
    for (const el of document.querySelectorAll('body *')) {
      if (!isScrollableY(el)) continue;
      for (let p = el.parentElement; p && p !== document.body && p !== document.documentElement; p = p.parentElement) {
        if (isScrollableY(p)) {
          uxAdvisory.push({
            rule: 'nested-scroll-container',
            viewport: cfg.width,
            count: 1,
            selector: `${sel(p)} > ${sel(el)}`,
            snippet: `${sel(el)}(${el.scrollHeight}/${el.clientHeight}px) inside ${sel(p)}(${p.scrollHeight}/${p.clientHeight}px)`,
          });
          break;
        }
      }
    }

    // 5d. unlabeled-icon-button
    for (const el of document.querySelectorAll('button,[role="button"]')) {
      if (hiddenByStyle(el)) continue;
      const r = el.getBoundingClientRect();
      if (r.width <= 0 || r.height <= 0) continue;
      const text = (el.innerText || '').trim();
      const ariaLabel = (el.getAttribute('aria-label') || '').trim();
      const title = (el.getAttribute('title') || '').trim();
      const labelledBy = (el.getAttribute('aria-labelledby') || '').trim().split(/\s+/).filter(Boolean).map((id) => (document.getElementById(id)?.textContent || '').trim()).join(' ').trim();
      if (!text && !ariaLabel && !labelledBy && !title) {
        uxAdvisory.push({
          rule: 'unlabeled-icon-button',
          viewport: cfg.width,
          count: 1,
          selector: sel(el),
          snippet: (el.outerHTML || '').replace(/\s+/g, ' ').slice(0, 80),
        });
      }
    }
  }
  return { violations, uxAdvisory };
}

let srv = null, cdp = null;
try {
  const url = /^https?:\/\//.test(target) ? target : ((srv = await startServer(target)).url);
  cdp = await launchCdp();
  const violations = []; const uxAdvisory = []; const hexSeen = new Set();
  for (const width of widths) {
    const height = width < 600 ? 844 : 800;
    const { targetId } = await cdp.send('Target.createTarget', { url: 'about:blank' });
    const { sessionId } = await cdp.send('Target.attachToTarget', { targetId, flatten: true });
    await cdp.send('Page.enable', {}, sessionId);
    await cdp.send('Runtime.enable', {}, sessionId);
    await cdp.send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: width < 600 }, sessionId);
    await cdp.send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-color-scheme', value: theme }] }, sessionId);
    let loadTimer;
    const loaded = new Promise((r) => {
      const off = cdp.on(sessionId, 'Page.loadEventFired', () => { clearTimeout(loadTimer); off(); r(); });
      loadTimer = setTimeout(() => { off(); r(); }, 15000);
    });
    await cdp.send('Page.navigate', { url }, sessionId);
    await loaded;
    await new Promise((r) => setTimeout(r, 150));
    const ev = await cdp.send('Runtime.evaluate', { expression: `(${pageAudit.toString()})(${JSON.stringify({ width, theme, checkHex, checkUx })})`, returnByValue: true }, sessionId);
    if (ev.exceptionDetails) throw new Error(ev.exceptionDetails.text || 'page eval error');
    const res = ev.result?.value || { violations: [], uxAdvisory: [] };
    for (const v of res.violations || []) {
      if (v.rule === 'hardcoded-hex') { const k = `${v.source}|${v.property}|${v.value}`; if (hexSeen.has(k)) continue; hexSeen.add(k); }
      violations.push(v);
    }
    if (checkUx) for (const a of res.uxAdvisory || []) uxAdvisory.push(a);
    await cdp.send('Target.closeTarget', { targetId }).catch(() => {});
  }
  const report = { target, theme, widths, checkHex, ok: violations.length === 0, violationCount: violations.length, violations };
  if (checkUx) {
    report.ux = true;
    report.uxAdvisoryCount = uxAdvisory.length;
    report.ux_advisory = uxAdvisory;
  }
  if (asJson) console.log(JSON.stringify(report, null, 2));
  else if (report.ok) {
    console.log(`ui-check PASS: ${target} (${theme}, widths=${widths.join(',')}, 0 violations${checkUx ? `, ${uxAdvisory.length} ux_advisory` : ''})`);
    if (checkUx) for (const a of uxAdvisory) console.log(`  [ux:${a.rule}] ${JSON.stringify(a)}`);
  } else {
    console.error(`ui-check FAIL: ${violations.length} violation(s) on ${target}`);
    for (const v of violations) console.error(`  [${v.rule}] ${JSON.stringify(v)}`);
    if (checkUx && uxAdvisory.length) for (const a of uxAdvisory) console.error(`  [ux:${a.rule}] ${JSON.stringify(a)}`);
  }
  process.exitCode = report.ok ? 0 : 1;
} catch (err) {
  console.error(`ui-check ERROR: ${err.message}`);
  process.exitCode = 2;
} finally {
  if (cdp) await cdp.close();
  if (srv) { srv.server.closeAllConnections?.(); srv.server.close(); }
}
