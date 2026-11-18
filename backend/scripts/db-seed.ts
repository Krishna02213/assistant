import { createLocalPool, PostgresAccounts } from '../src/database.ts';
import { PostgresBilling } from '../src/billing.ts';

// Explicit local fixtures only. Never called during startup or from an HTTP route.
let pool;
try {
  pool = createLocalPool();
  const accounts = new PostgresAccounts(pool);
  for (const userId of ['alice', 'bob', 'disabled']) {
    if (!await accounts.getAccount(userId)) {
      await accounts.provision({ userId, email: userId + '@example.invalid',
        expiresAt: Date.now() + 60_000, sessionId: '11111111-1111-4111-8111-111111111111' });
    }
  }
  await new PostgresBilling(pool).grantIncludedSeconds('alice', 'local-seed-alice-v1', 600);
  await pool.query("UPDATE assistant.accounts SET status='disabled' WHERE user_id='disabled'");
  console.log('Local sample accounts ready. Alice has a once-only 600-second grant; Bob has zero.');
} catch {
  console.error('Local seed failed. Check migrations and local database readiness.');
  process.exitCode = 1;
} finally { await pool?.end(); }
