import { createLocalServer } from './app.ts';
import { createFakeDependencies, FakeAnswerProvider } from './fakes.ts';
import { SupabaseIdentityProvider } from './auth.ts';
import { createLocalPool, PostgresAccounts } from './database.ts';
import type { Dependencies } from './contracts.ts';
import { PostgresBilling } from './billing.ts';
import { PostgresAnswerRequests } from './answer-requests.ts';
import { FakeActionProvider } from './ai-actions.ts';
import { FakeAudioProvider, PostgresAudioRelay } from './audio-relay.ts';
import { managedProviderConfiguration } from './managed-providers.ts';
import { razorpayConfiguration } from './razorpay.ts';
import { PostgresSubscriptions } from './subscriptions.ts';

// Fail closed: these fixtures have no production identity or billing enforcement.
const mode = process.env.ASSISTANT_BACKEND_MODE;
if (!['local-fake', 'local-supabase', 'local-ledger'].includes(mode ?? '') ||
    (process.env.NODE_ENV && process.env.NODE_ENV !== 'development' && process.env.NODE_ENV !== 'test')) {
  throw new Error('Set ASSISTANT_BACKEND_MODE; this server only supports local development.');
}
const port = Number(process.env.PORT ?? '8787');
if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new Error('PORT must be between 1024 and 65535.');
const managedProviders=managedProviderConfiguration(process.env,mode??'');
const subscriptionConfig=razorpayConfiguration(process.env,mode??'');

let pool: ReturnType<typeof createLocalPool> | undefined;
let dependencies: Dependencies;
if (mode === 'local-supabase') {
  // Configure identity first so incomplete configuration cannot open DB connections.
  const identity = new SupabaseIdentityProvider({ projectURL: process.env.SUPABASE_URL ?? '',
    publishableKey: process.env.SUPABASE_PUBLISHABLE_KEY ?? '' });
  pool = createLocalPool();
  const accounts = new PostgresAccounts(pool);
  const billing=new PostgresBilling(pool);
  dependencies = { identity, accounts, auth: accounts, billing, now: Date.now,
    answers: { async *stream() { throw new Error('Paid providers are disabled.'); } } };
  if(managedProviders) dependencies={...dependencies,...managedProviders,
    answerRequests:new PostgresAnswerRequests(pool,billing),audioRelay:new PostgresAudioRelay(pool,billing)};
  if(subscriptionConfig)dependencies.subscriptions=new PostgresSubscriptions(pool,subscriptionConfig);
} else if (mode === 'local-ledger') {
  pool = createLocalPool();
  const billing = new PostgresBilling(pool);
  dependencies = { ...createFakeDependencies(), accounts: new PostgresAccounts(pool),
    billing, answerRequests: new PostgresAnswerRequests(pool, billing), answers: new FakeAnswerProvider(120),
    actions: new FakeActionProvider(120), audioRelay: new PostgresAudioRelay(pool,billing),
    audioProvider: new FakeAudioProvider(), mode: 'local-ledger' };
} else { dependencies = createFakeDependencies(); }
const server = createLocalServer(dependencies);
let reconciling = false;
const reconciler = dependencies.billing ? setInterval(async () => {
  if (reconciling) return;
  reconciling = true;
  try { await dependencies.billing!.reconcileExpired(); }
  catch { console.error('Local session reconciliation failed; it will retry.'); }
  finally { reconciling = false; }
}, 5000) : undefined;
reconciler?.unref();
server.on('error', () => {
  console.error('Local backend could not listen. Check that PORT is available.');
  process.exitCode = 1;
  clearInterval(reconciler);
  void pool?.end();
});
server.listen(port, '127.0.0.1', () => {
  console.log(`Backend (${mode}): http://127.0.0.1:${port} (local development; providers ${managedProviders?'explicitly enabled':'disabled/simulated'}; payments ${subscriptionConfig?'Razorpay test only':'disabled'})`);
});
for (const signal of ['SIGINT', 'SIGTERM'] as const) {
  process.once(signal, () => {
    clearInterval(reconciler);
    server.close(() => { void pool?.end(); });
    server.closeAllConnections();
  });
}
