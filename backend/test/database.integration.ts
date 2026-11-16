import { test } from 'node:test';
import type { TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID } from 'node:crypto';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createLocalPool, localDatabaseURL, PostgresAccounts } from '../src/database.ts';
import { migrate } from '../src/migrations.ts';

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
  assert.equal(results.flat().length, 1);
  assert.deepEqual(await migrate(pool), []);
  const history = await pool.query('SELECT name FROM assistant_meta.migrations');
  assert.deepEqual(history.rows, [{ name: '001_accounts_wallets.sql' }]);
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
  await writeFile(join(directory, '001_accounts_wallets.sql'), first + '\n-- edited');
  await assert.rejects(migrate(pool, directory), /history differs/);
  await writeFile(join(directory, '001_accounts_wallets.sql'), first);
  await writeFile(join(directory, '002_failure.sql'),
    'CREATE TABLE assistant.must_rollback(id integer); SELECT * FROM assistant.no_such_table;');
  await assert.rejects(migrate(pool, directory));
  assert.equal((await pool.query("SELECT to_regclass('assistant.must_rollback') AS table_name")).rows[0].table_name, null);
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant_meta.migrations')).rows[0].count, 1);
  assert.deepEqual(await migrate(pool), []);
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
    await assert.rejects(client.query('UPDATE assistant.wallets SET available_seconds = 9999'));
  } finally {
    await client.query('ROLLBACK'); // Also removes the test role and grants.
    client.release();
  }
});
