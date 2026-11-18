import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { setTimeout } from 'node:timers/promises';

const port = Number(process.env.PORT ?? '8787');
if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new Error('Invalid local port.');
const base = `http://127.0.0.1:${port}`;
const prefix = randomUUID();
let sessionId: string | undefined;

async function request(path: string, operation?: string, version?: number) {
  const response = await fetch(base + path, { method: operation ? 'POST' : 'GET',
    headers: { authorization: 'Bearer local-alice', ...(operation ? { 'idempotency-key': prefix + '-' + operation } : {}),
      ...(version === undefined ? {} : { 'x-session-version': String(version) }) },
    signal: AbortSignal.timeout(5000), redirect: 'error' });
  if (!response.ok) throw new Error('Local session request failed: ' + response.status);
  return response.json();
}

try {
  const health = await request('/health');
  assert.equal(health.mode, 'local-ledger');
  assert.equal(health.billing_enabled, false);
  const prepared = await request('/v1/sessions', 'prepare');
  sessionId = prepared.session.id;
  assert.equal(prepared.session.charged_seconds, 0);
  const active = await request(`/v1/sessions/${sessionId}/activate`, 'activate', prepared.session.command_version);
  await setTimeout(100);
  const paused = await request(`/v1/sessions/${sessionId}/pause`, 'pause', active.session.command_version);
  assert.equal(paused.session.state, 'paused');
  await request(`/v1/sessions/${sessionId}/resume`, 'resume', paused.session.command_version);
  await setTimeout(100);
  const stopped = await request(`/v1/sessions/${sessionId}/stop`, 'stop');
  assert.equal(stopped.session.state, 'stopped');
  assert(stopped.session.charged_seconds > 0 && stopped.session.charged_seconds <= 30);
  assert.equal(stopped.wallet.reserved_seconds, 0);
  assert.deepEqual(await request(`/v1/sessions/${sessionId}/stop`, 'stop'), stopped);
  console.log(`Local meter smoke passed: ${stopped.session.charged_seconds} simulated second(s) consumed; no provider calls.`);
} catch {
  console.error('Local session smoke failed. Start local-ledger mode with migrated/seeded test data and no other open session.');
  process.exitCode = 1;
} finally {
  if (sessionId) {
    try { await request(`/v1/sessions/${sessionId}/stop`, 'cleanup'); }
    catch { console.error('Could not close sample session; its active lease will expire.'); }
  }
}
