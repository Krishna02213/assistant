import { createLocalPool } from '../src/database.ts';
import { migrate } from '../src/migrations.ts';

let pool;
try {
  pool = createLocalPool();
  const names = await migrate(pool);
  console.log(names.length ? `Applied ${names.join(', ')}` : 'Database is already up to date.');
} catch {
  // Database errors can contain connection credentials or SQL data. Keep CLI terse.
  console.error('Local migration failed. Check local DB readiness and unchanged migration history.');
  process.exitCode = 1;
} finally {
  await pool?.end();
}
