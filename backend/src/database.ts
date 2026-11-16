import { Pool } from 'pg';
import type { Account, AccountRepository, Wallet } from './contracts.ts';

export function localDatabaseURL(value = process.env.ASSISTANT_DATABASE_URL): string {
  if (process.env.NODE_ENV && !['development', 'test'].includes(process.env.NODE_ENV)) {
    throw new Error('Database tools only support local development.');
  }
  if (!value) throw new Error('Set ASSISTANT_DATABASE_URL to the explicit local database URL.');
  let url: URL;
  try { url = new URL(value); } catch { throw new Error('Invalid local database configuration.'); }
  if (!['postgres:', 'postgresql:'].includes(url.protocol) || url.hostname !== '127.0.0.1' ||
      !/^\/(assistant_local|assistant_test_[a-f0-9]+)$/.test(url.pathname) || url.search || url.hash) {
    throw new Error('Only the loopback assistant_local or isolated assistant_test database is allowed.');
  }
  return url.toString();
}

export function createLocalPool(value?: string): Pool {
  return new Pool({ connectionString: localDatabaseURL(value), max: 4,
    connectionTimeoutMillis: 3000, idleTimeoutMillis: 1000, statement_timeout: 5000 });
}

// Read-only adapter. Every read scopes to the verified identity subject. No email
// matching or caller-provided account ID should be used to authenticate a user.
export class PostgresAccounts implements AccountRepository {
  private pool: Pool;
  constructor(pool: Pool) { this.pool = pool; }

  async getAccount(userId: string): Promise<Account | null> {
    const result = await this.pool.query<Account>(
      'SELECT user_id AS id, email, status, role FROM assistant.accounts WHERE user_id = $1', [userId]);
    return result.rows[0] ?? null;
  }

  async getWallet(userId: string): Promise<Wallet | null> {
    const result = await this.pool.query<Wallet>(
      'SELECT available_seconds, reserved_seconds FROM assistant.wallets WHERE user_id = $1', [userId]);
    return result.rows[0] ?? null;
  }
}
