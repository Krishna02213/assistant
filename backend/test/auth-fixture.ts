import { createLocalJWKSet, exportJWK, generateKeyPair, SignJWT } from 'jose';
import type { JWTPayload } from 'jose';
import { SupabaseIdentityProvider } from '../src/auth.ts';

export const subject = '11111111-1111-4111-8111-111111111111';
export const sessionId = '22222222-2222-4222-8222-222222222222';
export const projectURL = 'https://assistantfixture.supabase.co';
const { privateKey, publicKey } = await generateKeyPair('ES256');
const publicJWK = { ...await exportJWK(publicKey), kid: 'local-test-key', alg: 'ES256' };
export const jwks = createLocalJWKSet({ keys: [publicJWK] });

export async function token(claims: JWTPayload = {}) {
  const now = Math.floor(Date.now() / 1000);
  return new SignJWT({ iss: projectURL + '/auth/v1', aud: 'authenticated',
    sub: subject, session_id: sessionId, role: 'authenticated', iat: now, exp: now + 300, ...claims })
    .setProtectedHeader({ alg: 'ES256', kid: 'local-test-key' }).sign(privateKey);
}

export function provider(fetcher?: typeof fetch) {
  return new SupabaseIdentityProvider({ projectURL, publishableKey: 'sb_publishable_localfixture', jwks,
    fetcher: fetcher ?? (async () => Response.json({ id: subject, email: 'verified@example.invalid',
      email_confirmed_at: '2020-01-01T00:00:00Z', is_anonymous: false })) });
}
