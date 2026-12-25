// Ekran yansıtma serveri.
// Server görüntünü ÖZÜ ötürmür: yalnız səhifələri verir, PIN-i yoxlayır və
// Mac ilə planşeti tanış edir (signaling). Video birbaşa WebRTC ilə gedir.
import http from 'node:http';
import os from 'node:os';
import crypto from 'node:crypto';
import { readFile } from 'node:fs/promises';
import { pathToFileURL } from 'node:url';

const MAX_VIEWERS = 3;
const MAX_FAILS = 5;            // bir cihazdan ardıcıl səhv PIN sayı
const LOCK_MS = 60_000;         // sonra bu qədər gözləmə
const MAX_TOTAL_FAILS = 50;     // bütün cihazlardan cəmi: sonra PIN girişi bağlanır
const MAX_BODY = 256 * 1024;

const FILES = {
  '/': ['viewer.html', 'text/html'],
  '/viewer.js': ['viewer.js', 'text/javascript'],
  '/send': ['sender.html', 'text/html'],
  '/sender.js': ['sender.js', 'text/javascript'],
  '/style.css': ['style.css', 'text/css'],
};

const cleanIp = (ip = '') => ip.replace(/^::ffff:/, '');
const isLoopback = (ip) => ip === '::1' || ip.startsWith('127.');

export function isPrivate(ip) {
  const [a, b] = ip.split('.').map(Number);
  return isLoopback(ip) || a === 10 || (a === 192 && b === 168) ||
    (a === 172 && b >= 16 && b <= 31) || (a === 169 && b === 254);
}

export function lanIps() {
  return Object.values(os.networkInterfaces()).flat()
    .filter((i) => i.family === 'IPv4' && !i.internal && isPrivate(i.address))
    .map((i) => i.address);
}

// Brauzer yerli IP-ni "xxxx.local" adı ilə gizlədə bilər və o biri cihaz bu adı
// tapmaya bilər. Server real IP-ni bildiyi üçün adı onunla əvəz edir.
export function revealIp(data, ip) {
  return JSON.parse(JSON.stringify(data).replace(/[0-9a-f-]{36}\.local/gi, ip));
}

export function createApp({ pin = String(crypto.randomInt(0, 1_000_000)).padStart(6, '0') } = {}) {
  const sessions = new Set();   // düzgün PIN yazmış planşetlərin açarları
  const viewers = new Map();    // id -> { res, ip }
  const fails = new Map();      // ip -> { count, until }
  let totalFails = 0;
  let sender = null;            // Mac səhifəsinin bağlantısı

  const push = (res, msg) => res?.write(`data: ${JSON.stringify(msg)}\n\n`);
  const json = (res, code, body) => {
    res.writeHead(code, { 'Content-Type': 'application/json' });
    res.end(JSON.stringify(body));
  };

  const samePin = (value) => {
    const h = (s) => crypto.createHash('sha256').update(String(s)).digest();
    return crypto.timingSafeEqual(h(value), h(pin));
  };

  const sessionOf = (req) => {
    const token = /(?:^|;\s*)sid=([0-9a-f]{64})/.exec(req.headers.cookie ?? '')?.[1];
    return token && sessions.has(token) ? token : null;
  };

  async function readJson(req) {
    let raw = '';
    for await (const chunk of req) {
      raw += chunk;
      if (raw.length > MAX_BODY) throw new Error('too big');
    }
    const body = JSON.parse(raw);
    if (!body || typeof body !== 'object') throw new Error('bad body');
    return body;
  }

  function openEvents(req, res) {
    res.writeHead(200, { 'Content-Type': 'text/event-stream', Connection: 'keep-alive' });
    res.write('retry: 2000\n\n');
    const beat = setInterval(() => res.write(': ping\n\n'), 15_000);
    res.on('close', () => clearInterval(beat));
  }

  async function handle(req, res) {
    const ip = cleanIp(req.socket.remoteAddress);
    const local = isLoopback(ip);
    const url = new URL(req.url, 'http://x');
    const path = url.pathname;

    res.setHeader('X-Content-Type-Options', 'nosniff');
    res.setHeader('X-Frame-Options', 'DENY');
    res.setHeader('Referrer-Policy', 'no-referrer');
    res.setHeader('Cache-Control', 'no-store');
    res.setHeader('Content-Security-Policy', "default-src 'self'; frame-ancestors 'none'");

    // 1. Yalnız yerli şəbəkə.
    if (!isPrivate(ip)) return json(res, 403, { error: 'lan-only' });

    // 2. Host yoxlaması: başqa saytın DNS hiyləsi ilə bura girməsinin qarşısını alır.
    const host = (req.headers.host ?? '').replace(/:\d+$/, '');
    const localHost = host === 'localhost' || host === '127.0.0.1';
    if (!localHost && !lanIps().includes(host)) return json(res, 403, { error: 'bad-host' });

    // 3. Mac səhifəsi və PIN yalnız Mac-ın özündən açılır.
    const isMac = local && localHost;
    const role = url.searchParams.get('role');
    if ((path === '/send' || path === '/sender.js' || path === '/api/info' || role === 'sender') && !isMac) {
      return json(res, 403, { error: 'mac-only' });
    }

    if (req.method === 'GET' && Object.hasOwn(FILES, path)) {
      const [name, type] = FILES[path];
      const body = await readFile(new URL(`./public/${name}`, import.meta.url));
      res.writeHead(200, { 'Content-Type': `${type}; charset=utf-8` });
      return res.end(body);
    }

    if (req.method === 'GET' && path === '/api/info') {
      return json(res, 200, { pin, ips: lanIps(), port: req.socket.localPort });
    }

    if (req.method === 'GET' && path === '/api/events') {
      if (role === 'sender') {
        if (sender) { push(sender, { type: 'replaced' }); sender.end(); }
        openEvents(req, res);
        sender = res;
        for (const id of viewers.keys()) push(res, { type: 'join', id });
        res.on('close', () => {
          if (sender !== res) return;
          sender = null;
          for (const v of viewers.values()) push(v.res, { type: 'stopped' });
        });
        return;
      }
      if (!sessionOf(req)) return json(res, 401, { error: 'login' });
      if (viewers.size >= MAX_VIEWERS) return json(res, 503, { error: 'full' });
      const id = crypto.randomUUID();
      openEvents(req, res);
      viewers.set(id, { res, ip });
      push(res, { type: 'hello', id });
      push(sender, { type: 'join', id });
      res.on('close', () => { viewers.delete(id); push(sender, { type: 'leave', id }); });
      return;
    }

    if (req.method === 'POST' && path.startsWith('/api/')) {
      // 4. Sorğu yalnız öz səhifəmizdən gəlməlidir (CSRF qorunması).
      if (req.headers.origin !== `http://${req.headers.host}`) return json(res, 403, { error: 'bad-origin' });
      let body;
      try { body = await readJson(req); } catch { return json(res, 400, { error: 'bad-json' }); }

      if (path === '/api/login') {
        const f = fails.get(ip) ?? { count: 0, until: 0 };
        if (totalFails >= MAX_TOTAL_FAILS) return json(res, 429, { error: 'closed' });
        if (f.until > Date.now()) return json(res, 429, { error: 'wait', seconds: Math.ceil((f.until - Date.now()) / 1000) });
        if (!samePin(body.pin)) {
          totalFails++;
          f.count++;
          if (f.count >= MAX_FAILS) { f.count = 0; f.until = Date.now() + LOCK_MS; }
          fails.set(ip, f);
          return json(res, 401, { error: 'pin' });
        }
        fails.delete(ip);
        const token = crypto.randomBytes(32).toString('hex');
        sessions.add(token);
        res.setHeader('Set-Cookie', `sid=${token}; HttpOnly; SameSite=Strict; Path=/`);
        return json(res, 200, { ok: true });
      }

      if (path === '/api/signal') {
        if (body.to === 'sender') {
          const v = viewers.get(body.id);
          if (!sessionOf(req) || !v || v.ip !== ip) return json(res, 401, { error: 'login' });
          push(sender, { type: 'signal', id: body.id, data: revealIp(body.data ?? null, ip) });
          return json(res, 200, { ok: true });
        }
        if (!isMac) return json(res, 403, { error: 'mac-only' });
        const v = viewers.get(body.to);
        if (!v) return json(res, 404, { error: 'gone' });
        // Mac-ın planşetə görünən IP-si: planşetin məhz qoşulduğu ünvan.
        const macIp = cleanIp(v.res.socket?.localAddress) || '127.0.0.1';
        push(v.res, { type: 'signal', data: revealIp(body.data ?? null, macIp) });
        return json(res, 200, { ok: true });
      }
    }
    json(res, 404, { error: 'not-found' });
  }

  const server = http.createServer((req, res) => {
    handle(req, res).catch((err) => {
      console.error(err);
      if (!res.headersSent) json(res, 500, { error: 'server' }); else res.end();
    });
  });
  return { server, pin };
}

if (import.meta.url === pathToFileURL(process.argv[1] ?? '').href) {
  const port = Number(process.env.PORT) || 8090;
  const { server, pin } = createApp();
  server.on('error', (e) => {
    console.error(e.code === 'EADDRINUSE' ? `${port} portu məşğuldur. Başqasını yoxla: PORT=8091 npm start` : e);
    process.exit(1);
  });
  server.listen(port, '0.0.0.0', () => {
    console.log(`\nMac-da (Chrome):   http://localhost:${port}/send`);
    for (const ip of lanIps()) console.log(`Planşetdə:         http://${ip}:${port}`);
    console.log(`PIN:               ${pin}\n\nDayandırmaq: Ctrl+C\n`);
  });
}
