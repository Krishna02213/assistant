import { readdir, readFile } from 'node:fs/promises';
import { createHash } from 'node:crypto';
import { fileURLToPath } from 'node:url';
import { join } from 'node:path';
import type { Pool } from 'pg';

const defaultDirectory = fileURLToPath(new URL('../migrations/', import.meta.url));

export async function migrate(pool: Pool, directory = defaultDirectory): Promise<string[]> {
  const files = (await readdir(directory)).filter(name => name.endsWith('.sql')).sort();
  if (!files.length || files.some(name => !/^\d{3}_[a-z0-9_]+\.sql$/.test(name)) ||
      new Set(files.map(name => name.slice(0, 3))).size !== files.length) {
    throw new Error('Expected uniquely numbered NNN_name.sql migrations.');
  }
  const sources = await Promise.all(files.map(async name => {
    const sql = await readFile(join(directory, name), 'utf8');
    return { name, sql, checksum: createHash('sha256').update(sql).digest('hex') };
  }));
  const client = await pool.connect();
  const applied: string[] = [];
  try {
    await client.query('BEGIN');
    // Serialize concurrent migration processes on this database for this transaction.
    await client.query('SELECT pg_advisory_xact_lock(167731, 1)');
    await client.query('CREATE SCHEMA IF NOT EXISTS assistant_meta');
    await client.query(`CREATE TABLE IF NOT EXISTS assistant_meta.migrations (
      name text PRIMARY KEY, checksum text NOT NULL, applied_at timestamptz NOT NULL DEFAULT now())`);
    const history = await client.query<{ name: string; checksum: string }>(
      'SELECT name, checksum FROM assistant_meta.migrations ORDER BY name');
    // History must be an unchanged prefix: no deleted, reordered or edited migrations.
    for (const [index, previous] of history.rows.entries()) {
      if (sources[index]?.name !== previous.name || sources[index]?.checksum !== previous.checksum) {
        throw new Error('Migration history differs from disk. Add a new migration; do not edit applied SQL.');
      }
    }
    for (const source of sources.slice(history.rows.length)) {
      await client.query(source.sql);
      await client.query('INSERT INTO assistant_meta.migrations(name, checksum) VALUES ($1, $2)',
        [source.name, source.checksum]);
      applied.push(source.name);
    }
    await client.query('COMMIT');
    return applied;
  } catch (error) {
    await client.query('ROLLBACK');
    throw error;
  } finally {
    client.release();
  }
}
