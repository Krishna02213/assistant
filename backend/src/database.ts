import { Pool } from 'pg';
import type { Account, AccountRepository, AuthRepository, VerifiedIdentity, Wallet } from './contracts.ts';
import { AccountDisabledError, SessionRevokedError } from './auth.ts';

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
  const pool = new Pool({ connectionString: localDatabaseURL(value), max: 4,
    connectionTimeoutMillis: 3000, idleTimeoutMillis: 1000, statement_timeout: 5000 });
  // Idle sockets can close during local DB restarts. pg discards that client;
  // an error listener prevents an unhandled event from terminating the server.
  pool.on('error', () => console.error('Local database connection lost; subsequent requests will reconnect or fail closed.'));
  return pool;
}

// Every read scopes to the verified identity subject. No email
// matching or caller-provided account ID should be used to authenticate a user.
export class PostgresAccounts implements AccountRepository, AuthRepository {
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

  async provision(identity: VerifiedIdentity): Promise<Account> {
    if (!identity.email || !identity.sessionId || !identity.userId || identity.expiresAt <= Date.now()) {
      throw new Error('A current verified email identity is required.');
    }
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      await client.query(`INSERT INTO assistant.accounts(user_id,email) VALUES ($1,$2)
        ON CONFLICT (user_id) DO NOTHING`, [identity.userId, identity.email]);
      const result = await client.query<Account>(`SELECT user_id AS id,email,status,role
        FROM assistant.accounts WHERE user_id=$1 FOR UPDATE`, [identity.userId]);
      const account = result.rows[0];
      if (!account || account.status !== 'active') throw new AccountDisabledError();
      const revoked = await client.query(`SELECT 1 FROM assistant.revoked_auth_sessions
        WHERE user_id=$1 AND session_id=$2`, [identity.userId, identity.sessionId]);
      if (revoked.rowCount) throw new SessionRevokedError();
      await client.query('UPDATE assistant.accounts SET email=$2 WHERE user_id=$1', [identity.userId, identity.email]);
      await client.query(`INSERT INTO assistant.wallets(user_id) VALUES ($1)
        ON CONFLICT (user_id) DO NOTHING`, [identity.userId]);
      await client.query('COMMIT');
      return { ...account, email: identity.email };
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    } finally { client.release(); }
  }

  async isSessionRevoked(userId: string, sessionId: string): Promise<boolean> {
    const result = await this.pool.query(`SELECT 1 FROM assistant.revoked_auth_sessions
      WHERE user_id=$1 AND session_id=$2`, [userId, sessionId]);
    return result.rowCount !== 0;
  }

  async revokeSession(userId: string, sessionId: string): Promise<void> {
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      // Same account lock as provisioning prevents a concurrent bootstrap from
      // being committed after logout without observing the revocation.
      await client.query('SELECT user_id FROM assistant.accounts WHERE user_id=$1 FOR UPDATE', [userId]);
      await client.query(`INSERT INTO assistant.revoked_auth_sessions(user_id,session_id)
        VALUES ($1,$2) ON CONFLICT (user_id,session_id) DO NOTHING`, [userId, sessionId]);
      await client.query('COMMIT');
    } catch (error) {
      await client.query('ROLLBACK');
      throw error;
    } finally { client.release(); }
  }
}
