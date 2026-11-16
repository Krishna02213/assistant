import { test } from 'node:test';
import type { TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createLocalPool, localDatabaseURL, PostgresAccounts } from '../src/database.ts';
import { migrate } from '../src/migrations.ts';
import { createLocalServer } from '../src/app.ts';
import { provider, token, subject, sessionId } from './auth-fixture.ts';

// Each test gets its own generated DB. Never truncate the development database.
async function database(t: TestContext) {
  const base = localDatabaseURL();
  const admin = createLocalPool(base);
  const name = `assistant_test_${randomUUID().replaceAll('-', '')}`;
  let pool: ReturnType<typeof createLocalPool> | undefined;
  t.after(async () => {
    await pool?.end();
    try { await admin.query(`DROP DATABASE IF EXISTS "${name}" WITH (FORCE)`); }
    finally { await admin.end(); }
  });
  await admin.query(`CREATE DATABASE "${name}"`);
  const url = new URL(base);
  url.pathname = '/' + name;
  pool = createLocalPool(url.toString());
  return pool;
}

test('fresh migrations apply once, remain stable, and serialize concurrent runners', async t => {
  const pool = await database(t);
  const results = await Promise.all([migrate(pool), migrate(pool)]);
  assert.equal(results.flat().length, 2);
  assert.deepEqual(await migrate(pool), []);
  const history = await pool.query('SELECT name FROM assistant_meta.migrations');
  assert.deepEqual(history.rows, [{ name: '001_accounts_wallets.sql' }, { name: '002_auth_sessions.sql' }]);
});

test('account and wallet storage persists across pools and scopes lookups to subject', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query(`INSERT INTO assistant.accounts(user_id, email) VALUES
    ('alice', 'alice@example.invalid'), ('bob', 'bob@example.invalid')`);
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice'), ('bob')");
  const repository = new PostgresAccounts(pool);
  assert.equal((await repository.getAccount('alice'))?.email, 'alice@example.invalid');
  assert.deepEqual(await repository.getWallet('bob'), { available_seconds: 0, reserved_seconds: 0 });
  assert.equal(await repository.getAccount("alice' OR '1'='1"), null);
  assert.equal(await repository.getWallet('missing'), null);
  const connection = pool.options.connectionString;
  assert.equal(typeof connection, 'string');
  const reopened = createLocalPool(connection);
  try { assert.equal((await new PostgresAccounts(reopened).getAccount('alice'))?.id, 'alice'); }
  finally { await reopened.end(); }
});

test('schema rejects invalid balances, roles, duplicate wallets and orphan records', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query("INSERT INTO assistant.accounts(user_id,email) VALUES ('alice','alice@example.invalid')");
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice')");
  for (const sql of [
    "UPDATE assistant.wallets SET available_seconds = -1 WHERE user_id='alice'",
    "UPDATE assistant.wallets SET reserved_seconds = -1 WHERE user_id='alice'",
    "UPDATE assistant.accounts SET role='owner' WHERE user_id='alice'",
    "INSERT INTO assistant.wallets(user_id) VALUES ('alice')",
    "INSERT INTO assistant.wallets(user_id) VALUES ('missing')",
    "DELETE FROM assistant.accounts WHERE user_id='alice'",
  ]) { await assert.rejects(pool.query(sql)); }
  const protectedTables = await pool.query(`SELECT relname, relrowsecurity FROM pg_class
    WHERE relnamespace = 'assistant'::regnamespace ORDER BY relname`);
  for (const row of protectedTables.rows.filter(row => ['accounts', 'wallets'].includes(row.relname))) {
    assert.equal(row.relrowsecurity, true);
  }
});

test('edited migrations fail and a later failed migration rolls back all its changes', async t => {
  const pool = await database(t);
  await migrate(pool);
  const directory = await mkdtemp(join(tmpdir(), 'assistant-migration-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const first = await readFile(new URL('../migrations/001_accounts_wallets.sql', import.meta.url), 'utf8');
  const second = await readFile(new URL('../migrations/002_auth_sessions.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '002_auth_sessions.sql'), second);
  await writeFile(join(directory, '001_accounts_wallets.sql'), first + '\n-- edited');
  await assert.rejects(migrate(pool, directory), /history differs/);
  await writeFile(join(directory, '001_accounts_wallets.sql'), first);
  await writeFile(join(directory, '003_failure.sql'),
    'CREATE TABLE assistant.must_rollback(id integer); SELECT * FROM assistant.no_such_table;');
  await assert.rejects(migrate(pool, directory));
  assert.equal((await pool.query("SELECT to_regclass('assistant.must_rollback') AS table_name")).rows[0].table_name, null);
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant_meta.migrations')).rows[0].count, 2);
  assert.deepEqual(await migrate(pool), []);
});

test('concurrent provisioning creates one account/wallet and preserves balances and admin roles', async t => {
  const pool = await database(t);
  await migrate(pool);
  const repository = new PostgresAccounts(pool);
  const identity = await provider().verify(await token());
  assert(identity);
  await Promise.all(Array.from({ length: 6 }, () => repository.provision(identity)));
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant.accounts')).rows[0].count, 1);
  assert.deepEqual(await repository.getWallet(subject), { available_seconds: 0, reserved_seconds: 0 });
  // Direct fixture setup, not a production balance/role mutation API.
  await pool.query('UPDATE assistant.wallets SET available_seconds=120 WHERE user_id=$1', [subject]);
  await pool.query("UPDATE assistant.accounts SET role='admin' WHERE user_id=$1", [subject]);
  const account = await repository.provision({ ...identity, email: 'updated@example.invalid' });
  assert.equal(account.email, 'updated@example.invalid');
  assert.equal(account.role, 'admin');
  assert.equal((await repository.getWallet(subject))?.available_seconds, 120);
  await pool.query("UPDATE assistant.accounts SET status='disabled' WHERE user_id=$1", [subject]);
  await assert.rejects(repository.provision(identity), /Account disabled/);
  assert.equal((await repository.getAccount(subject))?.status, 'disabled');
});

test('failed wallet creation rolls back new account provisioning', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query(`CREATE FUNCTION assistant.reject_wallet() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'test wallet failure'; END $$;
    CREATE TRIGGER reject_wallet BEFORE INSERT ON assistant.wallets
    FOR EACH ROW EXECUTE FUNCTION assistant.reject_wallet()`);
  const identity = await provider().verify(await token());
  assert(identity);
  const repository = new PostgresAccounts(pool);
  await assert.rejects(repository.provision(identity));
  assert.equal(await repository.getAccount(subject), null);
  assert.equal(await repository.getWallet(subject), null);
});

test('HTTP bootstrap uses signed identity, then logout blocks the same and refreshed session tokens', async t => {
  const pool = await database(t);
  await migrate(pool);
  const accounts = new PostgresAccounts(pool);
  const server = createLocalServer({ identity: provider(), accounts, auth: accounts, now: Date.now,
    answers: { async *stream() { throw new Error('must never call an AI'); } } });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise<void>(resolve => {
    server.close(() => resolve()); server.closeAllConnections();
  }));
  const address = server.address();
  assert(address && typeof address !== 'string');
  const jwt = await token({ user_metadata: { role: 'admin' } });
  const request = (path: string, options: RequestInit = {}, accessToken = jwt) =>
    fetch(`http://127.0.0.1:${address.port}${path}`, {
      ...options, headers: { authorization: `Bearer ${accessToken}`, ...options.headers },
    });
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST' }, 'local-alice')).status, 401);
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST', body: '{"role":"admin"}' })).status, 400);
  assert.equal(await accounts.getAccount(subject), null);
  const response = await request('/v1/auth/bootstrap', { method: 'POST' });
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.account.id, subject);
  assert.equal(result.account.role, 'customer');
  assert.equal(result.wallet.available_seconds, 0);
  assert.equal((await request('/v1/me')).status, 200);
  assert.equal((await request('/v1/wallet')).status, 200);
  assert.equal((await request('/dev/answers', { method: 'POST' })).status, 404);
  assert.equal((await request('/v1/auth/logout', { method: 'POST' })).status, 200);
  assert.equal((await request('/v1/auth/logout', { method: 'POST' })).status, 200);
  assert.equal((await request('/v1/me')).status, 401);
  const refreshed = await token({ jti: 'refreshed-access-token' });
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST' }, refreshed)).status, 401);
  assert.equal((await request('/v1/me', {}, await token({ session_id: '33333333-3333-4333-8333-333333333333' }))).status, 200);
});

test('revocation and provisioning serialize; a revoked session cannot provision again', async t => {
  const pool = await database(t);
  await migrate(pool);
  const accounts = new PostgresAccounts(pool);
  const identity = await provider().verify(await token());
  assert(identity);
  await accounts.provision(identity);
  const results = await Promise.allSettled([
    accounts.provision(identity), accounts.revokeSession(subject, sessionId),
  ]);
  assert.equal(results[1].status, 'fulfilled');
  assert.equal(await accounts.isSessionRevoked(subject, sessionId), true);
  await assert.rejects(accounts.provision(identity), /revoked/);
  await accounts.revokeSession(subject, sessionId);
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant.revoked_auth_sessions')).rows[0].count, 1);
});

test('unprivileged database roles cannot read account rows or modify wallet balances', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query("INSERT INTO assistant.accounts(user_id,email) VALUES ('alice','alice@example.invalid')");
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice')");
  const client = await pool.connect();
  const role = `assistant_check_${randomUUID().replaceAll('-', '')}`;
  try {
    await client.query('BEGIN');
    await client.query(`CREATE ROLE "${role}" NOLOGIN`);
    await client.query(`GRANT USAGE ON SCHEMA assistant TO "${role}"`);
    await client.query(`GRANT SELECT ON ALL TABLES IN SCHEMA assistant TO "${role}"`);
    await client.query(`SET LOCAL ROLE "${role}"`);
    assert.deepEqual((await client.query('SELECT * FROM assistant.accounts')).rows, []);
    assert.deepEqual((await client.query('SELECT * FROM assistant.wallets')).rows, []);
    assert.deepEqual((await client.query('SELECT * FROM assistant.revoked_auth_sessions')).rows, []);
    await assert.rejects(client.query('UPDATE assistant.wallets SET available_seconds = 9999'));
  } finally {
    await client.query('ROLLBACK'); // Also removes the test role and grants.
    client.release();
  }
});
