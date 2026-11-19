import { test } from 'node:test';
import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { request as httpRequest } from 'node:http';
import { createLocalServer } from '../src/app.ts';
import { createFakeDependencies } from '../src/fakes.ts';
import type { Dependencies } from '../src/contracts.ts';
import { AuthUnavailableError } from '../src/auth.ts';

async function fixture(t: { after: (fn: () => Promise<void>) => void }, overrides: Partial<Dependencies> = {}) {
  const server = createLocalServer({ ...createFakeDependencies(), ...overrides });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise<void>((resolve, reject) => {
    server.close(error => error ? reject(error) : resolve());
    server.closeAllConnections();
  }));
  const address = server.address();
  assert(address && typeof address !== 'string');
  const base = `http://127.0.0.1:${address.port}`;
  const request = (path: string, token = 'local-alice', options: RequestInit = {}) => fetch(base + path, {
    ...options, headers: { authorization: `Bearer ${token}`, ...options.headers },
  });
  return Object.assign(request, { base });
}

test('health explicitly reports a nonbilling in-memory simulation', async t => {
  const request = await fixture(t);
  const response = await request('/health', '');
  assert.equal(response.status, 200);
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.deepEqual(await response.json(), { status: 'ok', mode: 'local-fake', persistence: 'memory', billing_enabled: false });
});

test('unknown and expired identities cannot read accounts or request answers', async t => {
  const request = await fixture(t);
  for (const token of ['', 'unknown', 'local-expired']) {
    assert.equal((await request('/v1/me', token)).status, 401);
    assert.equal((await request('/dev/answers', token, { method: 'POST' })).status, 401);
  }
});

test('disabled and unprovisioned accounts are denied', async t => {
  const request = await fixture(t);
  for (const token of ['local-disabled', 'local-orphan']) {
    assert.equal((await request('/v1/wallet', token)).status, 403);
  }
});

test('account and wallet come from identity, and cross-account query overrides fail', async t => {
  const request = await fixture(t);
  assert.equal((await (await request('/v1/me', 'local-bob')).json()).account.id, 'bob');
  assert.equal((await (await request('/v1/wallet')).json()).available_seconds, 600);
  assert.equal((await (await request('/v1/wallet', 'local-bob')).json()).available_seconds, 0);
  assert.equal((await request('/v1/wallet?user_id=alice', 'local-bob')).status, 404);
});

test('answer transport emits canned SSE without changing fake balances', async t => {
  const request = await fixture(t);
  const response = await request('/dev/answers', 'local-alice', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: JSON.stringify({ question: 'Private input' }),
  });
  assert.equal(response.status, 200);
  assert.match(response.headers.get('content-type')!, /text\/event-stream/);
  const text = await response.text();
  assert.match(text, /event: started/);
  assert.equal((text.match(/event: delta/g) ?? []).length, 3);
  assert.match(text, /event: completed/);
  assert.match(text, /"charged_seconds":0/);
  assert(!text.includes('Private input'));
  assert.equal((await (await request('/v1/wallet')).json()).available_seconds, 600);
});

test('invalid, oversized and extra request fields are rejected before provider invocation', async t => {
  let calls = 0;
  const request = await fixture(t, { answers: { async *stream() { calls++; yield 'unexpected'; } } });
  const bodies = ['{', 'null', '[]', '{}', '{"question":" "}', '{"question":4}',
    JSON.stringify({ question: 'x'.repeat(4001) }),
    JSON.stringify({ question: 'hello', user_id: 'bob' })];
  for (const body of bodies) {
    assert.equal((await request('/dev/answers', 'local-alice', {
      method: 'POST', headers: { 'content-type': 'application/json' }, body,
    })).status, 400);
  }
  assert.equal((await request('/dev/answers', 'local-alice', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: ' '.repeat(17000),
  })).status, 413);
  assert.equal(calls, 0);
});

test('wrong content type, wrong method and unimplemented production routes fail clearly', async t => {
  const request = await fixture(t);
  assert.equal((await request('/dev/answers', 'local-alice', { method: 'POST', body: '{}' })).status, 415);
  const response = await request('/v1/me', 'local-alice', { method: 'POST' });
  assert.equal(response.status, 405);
  assert.equal(response.headers.get('allow'), 'GET');
  for (const path of ['/v1/sessions', '/v1/checkouts', '/v1/sessions/anything/answers']) {
    assert.equal((await request(path, 'local-alice', { method: 'POST' })).status, 404);
  }
});

test('browser origins and unexpected host headers cannot use local fixtures', async t => {
  const request = await fixture(t);
  assert.equal((await request('/health', '', { headers: { origin: 'https://example.invalid' } })).status, 403);
  const status = await new Promise<number | undefined>((resolve, reject) => {
    const raw = httpRequest(request.base + '/health', { headers: { host: 'example.invalid' } }, response => {
      response.resume();
      response.on('end', () => resolve(response.statusCode));
    });
    raw.on('error', reject);
    raw.end();
  });
  assert.equal(status, 403);
});

test('internal failures do not expose provider secrets', async t => {
  const request = await fixture(t, { identity: { async verify() { throw new Error('sensitive-provider-secret'); } } });
  const response = await request('/v1/me');
  assert.equal(response.status, 500);
  const text = await response.text();
  assert(text.includes('internal_error'));
  assert(!text.includes('sensitive-provider-secret'));
});

test('authentication outage is reported as unavailable, with no fallback to fake identities', async t => {
  const request = await fixture(t, { identity: { async verify() { throw new AuthUnavailableError(); } } });
  const response = await request('/v1/me');
  assert.equal(response.status, 503);
  assert.equal((await response.json()).error.code, 'auth_unavailable');
});

test('provider stream failures have a terminal sanitized SSE error', async t => {
  const request = await fixture(t, { answers: { async *stream() { yield 'partial'; throw new Error('secret'); } } });
  const response = await request('/dev/answers', 'local-alice', {
    method: 'POST', headers: { 'content-type': 'application/json' }, body: '{"question":"test"}',
  });
  const text = await response.text();
  assert.match(text, /event: failed/);
  assert(!text.includes('event: completed'));
  assert(!text.includes('secret'));
});

test('server refuses missing local mode and production environment', () => {
  for (const env of [
    { ...process.env, ASSISTANT_BACKEND_MODE: '' },
    { ...process.env, ASSISTANT_BACKEND_MODE: 'local-fake', NODE_ENV: 'production' },
  ]) {
    const result = spawnSync(process.execPath, ['src/server.ts'], { cwd: new URL('..', import.meta.url), env, encoding: 'utf8', timeout: 5000 });
    assert.notEqual(result.status, 0);
    assert.match(result.stderr, /only supports local development/);
  }
});

test('managed mode refuses incomplete configuration instead of starting a fake server', () => {
  const result = spawnSync(process.execPath, ['src/server.ts'], { cwd: new URL('..', import.meta.url),
    env: { ...process.env, NODE_ENV: 'test', ASSISTANT_BACKEND_MODE: 'local-supabase', SUPABASE_URL: '', SUPABASE_PUBLISHABLE_KEY: '' },
    encoding: 'utf8', timeout: 5000 });
  assert.notEqual(result.status, 0);
  assert.match(result.stderr, /Set SUPABASE_URL/);
  assert(!result.stdout.includes('Local fake'));
});

test('AI action routes stay absent without explicit metered action wiring', async t => {
  const request = await fixture(t);
  for (const purpose of ['classify', 'draft', 'prewarm', 'summary', 'screen']) {
    const response = await request(`/v1/sessions/11111111-1111-4111-8111-111111111111/actions/${purpose}`,
      'local-alice', { method: 'POST', body: JSON.stringify({ input: 'text' }) });
    assert.equal(response.status, 404);
  }
});
