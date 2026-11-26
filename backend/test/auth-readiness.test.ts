import test from 'node:test';
import assert from 'node:assert/strict';
import {inspectAuthProvider, managedLoginEnvironment} from '../src/auth-readiness.ts';

const env = {SUPABASE_URL: 'https://fixture.supabase.co', SUPABASE_PUBLISHABLE_KEY: 'sb_publishable_fixture',
  ASSISTANT_DATABASE_URL: 'postgresql://assistant_local:fixture@127.0.0.1:55432/assistant_local'};

test('login setup isolates managed mode and cannot enable paid services', () => {
  const value = managedLoginEnvironment(env);
  assert.equal(value.PORT, '8788'); assert.equal(value.ASSISTANT_BACKEND_MODE, 'local-supabase');
  for (const flag of ['ASSISTANT_ALLOW_CLAUDE_CALLS', 'ASSISTANT_MANAGED_PROVIDERS_ENABLED',
    'ASSISTANT_ALLOW_TRANSCRIPTION_CALLS', 'ASSISTANT_RAZORPAY_TEST_ENABLED', 'ASSISTANT_ALLOW_RAZORPAY_TEST_CALLS']) {
    assert.equal(value[flag], 'false'); assert.throws(() => managedLoginEnvironment({...env, [flag]: 'true'}));
  }
  assert.throws(() => managedLoginEnvironment({...env, SUPABASE_PUBLISHABLE_KEY: 'sb_secret_forbidden'}));
  assert.throws(() => managedLoginEnvironment({...env, PORT: '80'}));
  assert.throws(() => managedLoginEnvironment({...env, SUPABASE_URL: 'https://yourproject.supabase.co'}));
});

test('readiness probe uses only fixed read endpoints and does not send a login or OTP', async () => {
  const paths: string[] = [];
  const fetcher: typeof fetch = async (input, init) => {
    const url = new URL(String(input)); paths.push(url.pathname);
    assert.equal(url.origin, 'https://fixture.supabase.co'); assert.equal(init?.redirect, 'error');
    assert.equal(init?.method, undefined); assert.equal(init?.body, undefined);
    assert.equal(new Headers(init?.headers).get('Cache-Control'), 'no-cache, no-store');
    if (url.pathname.endsWith('/settings')) assert.ok(url.searchParams.get('setup_check'));
    return Response.json(url.pathname.endsWith('/settings') ? {external: {email: true, google: true}}
      : {keys: [{kid: 'fixture', kty: 'EC', use: 'sig', alg: 'ES256'}]});
  };
  assert.deepEqual(await inspectAuthProvider(env, fetcher), {emailEnabled: true, googleEnabled: true, asymmetricKeysPublished: true});
  assert.deepEqual(paths.sort(), ['/auth/v1/.well-known/jwks.json', '/auth/v1/settings']);
});

test('readiness flags disabled providers and legacy signing, rejects errors and oversized responses', async () => {
  assert.deepEqual(await inspectAuthProvider(env, async () => Response.json({external: {email: false}, keys: [{alg: 'HS256'}]})),
    {emailEnabled: false, googleEnabled: false, asymmetricKeysPublished: false});
  for (const response of [() => new Response('bad', {status: 401}), () => Response.json([]),
    () => new Response('x'.repeat(65537), {headers: {'content-type': 'application/json'}})]) {
    await assert.rejects(inspectAuthProvider(env, async () => response()));
  }
});
