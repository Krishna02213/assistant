import { createLocalServer } from './app.ts';
import { createFakeDependencies } from './fakes.ts';

// Fail closed: these fixtures have no production identity or billing enforcement.
if (process.env.ASSISTANT_BACKEND_MODE !== 'local-fake' ||
    (process.env.NODE_ENV && process.env.NODE_ENV !== 'development' && process.env.NODE_ENV !== 'test')) {
  throw new Error('Set ASSISTANT_BACKEND_MODE=local-fake; this server only supports local development.');
}
const port = Number(process.env.PORT ?? '8787');
if (!Number.isInteger(port) || port < 1024 || port > 65535) throw new Error('PORT must be between 1024 and 65535.');

const server = createLocalServer(createFakeDependencies());
server.on('error', () => {
  console.error('Local backend could not listen. Check that PORT is available.');
  process.exitCode = 1;
});
server.listen(port, '127.0.0.1', () => {
  console.log(`Local fake backend: http://127.0.0.1:${port} (no real login, billing or AI)`);
});
for (const signal of ['SIGINT', 'SIGTERM'] as const) {
  process.once(signal, () => {
    server.close();
    server.closeAllConnections();
  });
}
