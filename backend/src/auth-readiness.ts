import { SupabaseIdentityProvider, supabaseProjectURL } from './auth.ts';
import { localDatabaseURL } from './database.ts';

// This setup path cannot enable payments or paid AI, even through inherited env.
export function managedLoginEnvironment(env: NodeJS.ProcessEnv): NodeJS.ProcessEnv {
  if (env.SUPABASE_URL === 'https://yourproject.supabase.co' || env.SUPABASE_PUBLISHABLE_KEY?.includes('replace_me')) {
    throw new Error('Replace example configuration with your project values.');
  }
  new SupabaseIdentityProvider({projectURL: env.SUPABASE_URL ?? '', publishableKey: env.SUPABASE_PUBLISHABLE_KEY ?? ''});
  localDatabaseURL(env.ASSISTANT_DATABASE_URL);
  const port = Number(env.PORT ?? '8788');
  if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new Error('Invalid managed backend port.');
  const forbidden = ['ASSISTANT_MANAGED_PROVIDERS_ENABLED', 'ASSISTANT_ALLOW_CLAUDE_CALLS',
    'ASSISTANT_ALLOW_TRANSCRIPTION_CALLS', 'ASSISTANT_RAZORPAY_TEST_ENABLED', 'ASSISTANT_ALLOW_RAZORPAY_TEST_CALLS'];
  for (const name of forbidden) if (env[name] !== undefined && env[name] !== 'false') {
    throw new Error('Login setup requires AI and payments to remain disabled.');
  }
  return {...env, NODE_ENV: 'development', ASSISTANT_BACKEND_MODE: 'local-supabase', PORT: String(port),
    ...Object.fromEntries(forbidden.map(name => [name, 'false']))};
}

export async function inspectAuthProvider(env: NodeJS.ProcessEnv, fetcher: typeof fetch = fetch) {
  const base = supabaseProjectURL(env.SUPABASE_URL);
  async function get(path: string) {
    const url = new URL(path, base);
    if (path === 'auth/v1/settings') url.searchParams.set('setup_check', crypto.randomUUID());
    const response = await fetcher(url, {redirect: 'error', signal: AbortSignal.timeout(5000),
      headers: {apikey: env.SUPABASE_PUBLISHABLE_KEY ?? '', accept: 'application/json', 'Cache-Control': 'no-cache, no-store'}});
    if (!response.ok || !response.headers.get('content-type')?.startsWith('application/json') || !response.body) {
      await response.body?.cancel(); throw new Error('Provider check failed.');
    }
    const reader = response.body.getReader(); const chunks: Uint8Array[] = []; let length = 0;
    try {
      while (true) {
        const part = await reader.read(); if (part.done) break;
        length += part.value.length; if (length > 65536) throw new Error('Provider response too large.');
        chunks.push(part.value);
      }
      const value: unknown = JSON.parse(new TextDecoder('utf-8', {fatal: true}).decode(Buffer.concat(chunks)));
      if (!value || typeof value !== 'object' || Array.isArray(value)) throw new Error('Invalid provider response.');
      return value as Record<string, unknown>;
    } finally { await reader.cancel().catch(() => {}); reader.releaseLock(); }
  }
  const [settings, jwks] = await Promise.all([get('auth/v1/settings'), get('auth/v1/.well-known/jwks.json')]);
  const external = settings.external && typeof settings.external === 'object' && !Array.isArray(settings.external)
    ? settings.external as Record<string, unknown> : {};
  return {emailEnabled: external.email === true, googleEnabled: external.google === true,
    asymmetricKeysPublished: Array.isArray(jwks.keys) && jwks.keys.some((key: unknown) => {
      if (!key || typeof key !== 'object' || Array.isArray(key)) return false;
      const item = key as Record<string, unknown>;
      return typeof item.kid === 'string' && item.kid.length > 0 && item.use === 'sig' &&
        ((item.alg === 'ES256' && item.kty === 'EC') || (item.alg === 'RS256' && item.kty === 'RSA'));
    })};
}
