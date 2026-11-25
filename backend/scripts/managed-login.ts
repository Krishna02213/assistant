import { loadEnvFile } from 'node:process';
import { spawn } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { managedLoginEnvironment, inspectAuthProvider } from '../src/auth-readiness.ts';

const command = process.argv[2] ?? 'check';
try {
  if (!['check', 'probe', 'start'].includes(command) || process.argv.length > 4) throw new Error('Invalid command.');
  if (process.argv[3]) loadEnvFile(process.argv[3]); // Node's parser, never shell/source/eval.
  const env = managedLoginEnvironment(process.env);
  console.log('Managed login configuration valid. AI and payments disabled.');
  if (command === 'probe') {
    const result = await inspectAuthProvider(env);
    console.log(`Email provider: ${result.emailEnabled ? 'enabled' : 'NOT ENABLED'}`);
    console.log(`Google provider: ${result.googleEnabled ? 'enabled' : 'NOT ENABLED'}`);
    console.log(`Supported public signing keys: ${result.asymmetricKeysPublished ? 'published' : 'NOT FOUND'}`);
    console.log('Still verify OTP templates, SMTP delivery and Google callback in the dashboard. No email or sign-in was initiated.');
    if (!result.emailEnabled || !result.googleEnabled || !result.asymmetricKeysPublished) process.exitCode = 1;
  }
  if (command === 'start') {
    const cwd = fileURLToPath(new URL('..', import.meta.url));
    async function run(script: string) {
      return await new Promise<number>((resolve, reject) => {
        const child = spawn(process.execPath, [script], {cwd, env, stdio: 'inherit'});
        const forward = (signal: NodeJS.Signals) => child.kill(signal);
        const interrupt = () => forward('SIGINT'), terminate = () => forward('SIGTERM');
        process.once('SIGINT', interrupt); process.once('SIGTERM', terminate);
        child.once('error', reject);
        child.once('exit', code => {process.off('SIGINT', interrupt); process.off('SIGTERM', terminate); resolve(code ?? 1);});
      });
    }
    const migration = await run('scripts/db-migrate.ts');
    process.exitCode = migration || await run('src/server.ts');
  }
} catch {
  console.error('Managed login setup could not complete. Check the local env file, public Supabase settings, database and network. Secrets were not printed. See docs/launch/REAL_LOGIN_SETUP.md.');
  process.exitCode = 1;
}
