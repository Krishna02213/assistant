import { createRemoteJWKSet, errors, jwtVerify } from 'jose';
import type { JWTVerifyGetKey } from 'jose';
import type { IdentityProvider, VerifiedIdentity } from './contracts.ts';

export class AuthUnavailableError extends Error {
  constructor() { super('Authentication provider unavailable'); }
}
export class AccountDisabledError extends Error {
  constructor() { super('Account disabled'); }
}
export class SessionRevokedError extends Error {
  constructor() { super('Session revoked'); }
}

export function supabaseProjectURL(value: string | undefined): URL {
  let url: URL;
  try { url = new URL(value ?? ''); } catch { throw new Error('Set SUPABASE_URL to the public project URL.'); }
  if (url.protocol !== 'https:' || !/^[a-z0-9]+\.supabase\.co$/.test(url.hostname) ||
      url.port || url.username || url.password || url.search || url.hash || url.pathname !== '/') {
    throw new Error('Expected a standard HTTPS Supabase project URL without paths or credentials.');
  }
  return url;
}

const uuid = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

export class SupabaseIdentityProvider implements IdentityProvider {
  private issuer: string;
  private publicKey: string;
  private jwks: JWTVerifyGetKey;
  private fetcher: typeof fetch;
  private now: () => number;

  constructor(options: {
    projectURL: string; publishableKey: string; jwks?: JWTVerifyGetKey;
    fetcher?: typeof fetch; now?: () => number;
  }) {
    const url = supabaseProjectURL(options.projectURL);
    // Only public publishable keys belong here, never service-role/secret keys.
    if (!/^sb_publishable_[A-Za-z0-9_-]+$/.test(options.publishableKey)) {
      throw new Error('Use a public Supabase publishable key, not a secret or legacy service key.');
    }
    this.issuer = new URL('auth/v1', url).toString();
    this.publicKey = options.publishableKey;
    this.jwks = options.jwks ?? createRemoteJWKSet(new URL(this.issuer + '/.well-known/jwks.json'),
      { timeoutDuration: 3000, cooldownDuration: 30_000, cacheMaxAge: 600_000 });
    this.fetcher = options.fetcher ?? fetch;
    this.now = options.now ?? Date.now;
  }

  async verify(token: string): Promise<VerifiedIdentity | null> {
    if (token.length > 8192 || token.split('.').length !== 3) return null;
    let payload;
    try {
      ({ payload } = await jwtVerify(token, this.jwks, {
        issuer: this.issuer, audience: 'authenticated', algorithms: ['ES256', 'RS256'],
        requiredClaims: ['sub', 'exp', 'iat', 'session_id', 'role'],
        currentDate: new Date(this.now()),
      }));
    } catch (error) {
      if (error instanceof errors.JWTExpired || error instanceof errors.JWTClaimValidationFailed ||
          error instanceof errors.JWTInvalid || error instanceof errors.JWSInvalid ||
          error instanceof errors.JWSSignatureVerificationFailed || error instanceof errors.JWKSNoMatchingKey ||
          error instanceof errors.JOSENotSupported || error instanceof errors.JOSEAlgNotAllowed) return null;
      throw new AuthUnavailableError();
    }
    if (!payload.sub || !uuid.test(payload.sub) || typeof payload.session_id !== 'string' ||
        !uuid.test(payload.session_id) || payload.role !== 'authenticated' ||
        typeof payload.exp !== 'number' || !Number.isFinite(payload.exp) ||
        typeof payload.iat !== 'number' || payload.iat * 1000 > this.now()) return null;

    // Verify current confirmed email and user status with the provider rather than
    // accepting user_metadata, client input or an old email copied from a JWT.
    let response: Response;
    try {
      response = await this.fetcher(this.issuer + '/user', {
        headers: { authorization: `Bearer ${token}`, apikey: this.publicKey },
        signal: AbortSignal.timeout(3000), redirect: 'error',
      });
    } catch { throw new AuthUnavailableError(); }
    if (!response.ok) {
      await response.body?.cancel();
      if ([400, 401, 403].includes(response.status)) return null;
      throw new AuthUnavailableError();
    }
    let user: Record<string, unknown>;
    try { user = await response.json() as Record<string, unknown>; }
    catch { throw new AuthUnavailableError(); }
    if (!user || user.id !== payload.sub || typeof user.email !== 'string' ||
        user.email.length > 320 || !/^[^\s@]+@[^\s@]+$/.test(user.email) ||
        typeof user.email_confirmed_at !== 'string' ||
        !Number.isFinite(Date.parse(user.email_confirmed_at)) ||
        Date.parse(user.email_confirmed_at) > this.now() || user.is_anonymous === true ||
        (typeof user.banned_until === 'string' && Date.parse(user.banned_until) > this.now())) return null;
    return { userId: payload.sub, expiresAt: payload.exp * 1000,
      email: user.email, sessionId: payload.session_id };
  }
}
