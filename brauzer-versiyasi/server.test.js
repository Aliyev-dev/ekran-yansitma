import test from 'node:test';
import assert from 'node:assert/strict';
import http from 'node:http';
import { createApp, isPrivate, lanIps, revealIp } from './server.js';

async function boot(t) {
  const { server } = createApp({ pin: '123456' });
  await new Promise((r) => server.listen(0, '0.0.0.0', r));
  t.after(() => { server.closeAllConnections(); server.close(); });
  const port = server.address().port;
  const call = (path, { method = 'GET', body, headers = {}, host = 'localhost', connect = '127.0.0.1' } = {}) =>
    new Promise((resolve, reject) => {
      const h = { Host: `${host}:${port}`, ...headers };
      if (method === 'POST' && !('Origin' in h)) h.Origin = `http://${host}:${port}`;
      const req = http.request({ host: connect, port, path, method, headers: h }, (res) => {
        if (res.headers['content-type'] === 'text/event-stream') { req.destroy(); return resolve({ status: 200 }); }
        let raw = '';
        res.on('data', (d) => (raw += d));
        res.on('end', () => resolve({ status: res.statusCode, headers: res.headers, raw }));
      });
      req.on('error', reject);
      req.end(body === undefined ? undefined : typeof body === 'string' ? body : JSON.stringify(body));
    });
  const login = (pin, extra) => call('/api/login', { method: 'POST', body: { pin }, ...extra });
  return { call, login };
}

test('PIN olmadan görüntüyə qoşulmaq olmur, düzgün PIN ilə olur', async (t) => {
  const { call, login } = await boot(t);
  assert.equal((await call('/api/events?role=viewer')).status, 401);
  assert.equal((await login('000000')).status, 401);
  const ok = await login('123456');
  assert.equal(ok.status, 200);
  const cookie = ok.headers['set-cookie'][0];
  assert.match(cookie, /HttpOnly; SameSite=Strict/);
  assert.equal((await call('/api/events?role=viewer', { headers: { Cookie: cookie.split(';')[0] } })).status, 200);
});

test('5 səhv PIN-dən sonra düzgün PIN də müvəqqəti bloklanır', async (t) => {
  const { login } = await boot(t);
  for (let i = 0; i < 5; i++) assert.equal((await login('000000')).status, 401);
  assert.equal((await login('123456')).status, 429);
});

test('yad Host və yad Origin rədd edilir', async (t) => {
  const { call, login } = await boot(t);
  assert.equal((await call('/api/info', { host: 'evil.example' })).status, 403);
  assert.equal((await login('123456', { headers: { Origin: 'http://evil.example' } })).status, 403);
});

test('Mac səhifəsi və PIN şəbəkədən açılmır', { skip: !lanIps().length && 'şəbəkə yoxdur' }, async (t) => {
  const { call } = await boot(t);
  const lan = { host: lanIps()[0], connect: lanIps()[0] };
  assert.equal((await call('/', lan)).status, 200);
  for (const p of ['/send', '/sender.js', '/api/info', '/api/events?role=sender']) {
    assert.equal((await call(p, lan)).status, 403, p);
    assert.equal((await call(p, { ...lan, host: 'localhost' })).status, 403, `${p} saxta Host`);
  }
});

test('korlanmış JSON serveri çökdürmür', async (t) => {
  const { call } = await boot(t);
  for (const body of ['{', 'null', '5']) assert.equal((await call('/api/login', { method: 'POST', body })).status, 400);
  assert.equal((await call('/')).status, 200);
});

test('köməkçi funksiyalar', () => {
  assert.ok(isPrivate('192.168.1.5') && isPrivate('172.20.10.2') && isPrivate('10.0.0.1'));
  assert.ok(!isPrivate('8.8.8.8') && !isPrivate('172.32.0.1'));
  const c = { candidate: 'udp 1 0aa1b2c3-0000-4000-8000-123456789abc.local 5000' };
  assert.deepEqual(revealIp(c, '192.168.1.5'), { candidate: 'udp 1 192.168.1.5 5000' });
});
