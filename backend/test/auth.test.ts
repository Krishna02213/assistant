import { test } from 'node:test';
import assert from 'node:assert/strict';
import { generateKeyPair, SignJWT } from 'jose';
import { AuthUnavailableError, SupabaseIdentityProvider, supabaseProjectURL } from '../src/auth.ts';
import { provider, token, subject, sessionId, projectURL } from './auth-fixture.ts';

test('signed identity is checked against configured issuer and current confirmed provider user', async () => {
  const jwt = await token({ email: 'stale@example.invalid', user_metadata: { role: 'admin' } });
  const identity = await provider(async (url, init) => {
    assert.equal(url, projectURL + '/auth/v1/user');
    assert.equal(new Headers(init?.headers).get('authorization'), `Bearer ${jwt}`);
    assert.equal(new Headers(init?.headers).get('apikey'), 'sb_publishable_localfixture');
    assert.equal(init?.redirect, 'error');
    return Response.json({ id: subject, email: 'current@example.invalid', email_confirmed_at: '2020-01-01T00:00:00Z' });
  }).verify(jwt);
  assert.equal(identity?.userId, subject);
  assert.equal(identity?.sessionId, sessionId);
  assert.equal(identity?.email, 'current@example.invalid');
});

test('invalid claims are rejected before provider user lookup', async () => {
  let calls = 0;
  const identity = provider(async () => { calls++; throw new Error('must not fetch'); });
  const now = Math.floor(Date.now() / 1000);
  for (const claims of [
    { iss: 'https://other.supabase.co/auth/v1' }, { aud: 'other' }, { role: 'service_role' },
    { exp: now - 1 }, { iat: now + 60 }, { nbf: now + 60 }, { session_id: '' },
    { sub: 'invalid-subject' }, { exp: undefined },
  ]) { assert.equal(await identity.verify(await token(claims)), null); }
  for (const value of ['local-alice', 'none.none.none', 'x'.repeat(8193)]) {
    assert.equal(await identity.verify(value), null);
  }
  assert.equal(calls, 0);
});

test('forged signature and unsupported symmetric signing cannot authenticate', async () => {
  const { privateKey } = await generateKeyPair('ES256');
  const claims = { sub: subject, iss: projectURL + '/auth/v1', aud: 'authenticated',
    iat: Math.floor(Date.now() / 1000), exp: Math.floor(Date.now() / 1000) + 300,
    session_id: sessionId, role: 'authenticated' };
  const forged = await new SignJWT(claims).setProtectedHeader({ alg: 'ES256', kid: 'local-test-key' }).sign(privateKey);
  assert.equal(await provider().verify(forged), null);
  const symmetric = await new SignJWT(claims).setProtectedHeader({ alg: 'HS256' }).sign(new Uint8Array(32));
  assert.equal(await provider().verify(symmetric), null);
});

test('unconfirmed, mismatched, anonymous and banned provider users are rejected', async () => {
  const jwt = await token();
  const user = { id: subject, email: 'verified@example.invalid', email_confirmed_at: '2020-01-01T00:00:00Z' };
  for (const override of [
    { email_confirmed_at: null }, { email: 'bad' }, { id: sessionId }, { is_anonymous: true },
    { banned_until: '2999-01-01T00:00:00Z' }, { email_confirmed_at: 'invalid-date' },
  ]) { assert.equal(await provider(async () => Response.json({ ...user, ...override })).verify(jwt), null); }
});

test('provider rejection denies access; outages fail closed with a service error', async () => {
  const jwt = await token();
  assert.equal(await provider(async () => new Response('', { status: 401 })).verify(jwt), null);
  await assert.rejects(provider(async () => new Response('', { status: 503 })).verify(jwt), AuthUnavailableError);
  await assert.rejects(provider(async () => { throw new Error('provider secret'); }).verify(jwt), AuthUnavailableError);
  await assert.rejects(provider(async () => new Response('bad-json')).verify(jwt), AuthUnavailableError);
});

test('project configuration rejects insecure URLs and secret keys', () => {
  for (const url of ['http://localhost', 'https://evil.invalid', projectURL + '/auth/v1', projectURL + '?x=y']) {
    assert.throws(() => supabaseProjectURL(url));
  }
  for (const key of ['', 'sb_secret_fixture', 'legacy.jwt.secret']) {
    assert.throws(() => new SupabaseIdentityProvider({ projectURL, publishableKey: key }));
  }
});
