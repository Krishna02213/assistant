import { test } from 'node:test';
import assert from 'node:assert/strict';
import { localDatabaseURL } from '../src/database.ts';

test('database tools reject missing, remote, unrelated and query-overridden URLs', () => {
  for (const value of ['', 'invalid',
    'postgresql://user:password@example.invalid/assistant_local',
    'postgresql://user:password@127.0.0.1/customer_data',
    'postgresql://user:password@127.0.0.1/assistant_local?host=example.invalid']) {
    assert.throws(() => localDatabaseURL(value));
  }
  assert.match(localDatabaseURL('postgresql://local:fixture@127.0.0.1:55432/assistant_local'), /127\.0\.0\.1/);
});
