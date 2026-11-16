import { createServer } from 'node:http';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { randomUUID } from 'node:crypto';
import type { Dependencies } from './contracts.ts';

class ApiError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

async function readQuestion(req: IncomingMessage): Promise<string> {
  if (req.headers['content-type']?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    throw new ApiError(415, 'unsupported_media_type');
  }
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > 16_384) throw new ApiError(413, 'payload_too_large');
    chunks.push(chunk);
  }
  let body: unknown;
  try { body = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { throw new ApiError(400, 'invalid_json'); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new ApiError(400, 'invalid_question');
  const fields = body as Record<string, unknown>;
  if (Object.keys(fields).some(key => key !== 'question')) throw new ApiError(400, 'unknown_field');
  if (typeof fields.question !== 'string' || !fields.question.trim() || fields.question.length > 4000) {
    throw new ApiError(400, 'invalid_question');
  }
  return fields.question.trim();
}

function json(res: ServerResponse, status: number, body: unknown) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(body));
}

export function createLocalServer(deps: Dependencies) {
  const server = createServer(async (req, res) => {
    const requestId = randomUUID();
    const abort = new AbortController();
    res.on('close', () => abort.abort());
    res.setHeader('x-request-id', requestId);
    res.setHeader('cache-control', 'no-store');
    res.setHeader('x-content-type-options', 'nosniff');
    try {
      // Local fixtures must not become reachable through an accidental LAN bind,
      // proxy host or browser page. No CORS access is granted.
      if (req.socket.remoteAddress !== '127.0.0.1') throw new ApiError(403, 'local_only');
      if (!/^127\.0\.0\.1:\d+$/.test(req.headers.host ?? '') || req.headers.origin) {
        throw new ApiError(403, 'local_only');
      }
      if (req.url === '/health' && req.method === 'GET') {
        json(res, 200, { status: 'ok', mode: 'local-fake', persistence: 'memory', billing_enabled: false });
        return;
      }
      const routes = new Map([
        ['/v1/me', 'GET'], ['/v1/wallet', 'GET'], ['/dev/answers', 'POST'],
      ]);
      const method = routes.get(req.url ?? '');
      if (!method) throw new ApiError(404, 'not_found');
      if (req.method !== method) {
        res.setHeader('allow', method);
        throw new ApiError(405, 'method_not_allowed');
      }
      const match = /^Bearer ([A-Za-z0-9_-]{1,256})$/.exec(req.headers.authorization ?? '');
      const identity = match ? await deps.identity.verify(match[1]) : null;
      if (!identity || identity.expiresAt <= deps.now()) throw new ApiError(401, 'unauthenticated');
      const account = await deps.accounts.getAccount(identity.userId);
      if (!account || account.status !== 'active') throw new ApiError(403, 'account_disabled');
      if (req.url === '/v1/me') {
        json(res, 200, { account, mode: 'local-fake', capabilities: { paid_sessions: false, demo_answers: true } });
      } else if (req.url === '/v1/wallet') {
        const wallet = await deps.accounts.getWallet(account.id);
        if (!wallet) throw new ApiError(503, 'wallet_unavailable');
        json(res, 200, { ...wallet, simulated: true, server_time: new Date(deps.now()).toISOString() });
      } else {
        const question = await readQuestion(req);
        res.writeHead(200, { 'content-type': 'text/event-stream; charset=utf-8' });
        const event = (name: string, data: unknown) => {
          if (!res.destroyed) res.write(`event: ${name}\ndata: ${JSON.stringify(data)}\n\n`);
        };
        event('started', { request_id: requestId, simulated: true });
        for await (const text of deps.answers.stream(question, abort.signal)) {
          if (abort.signal.aborted) break;
          event('delta', { text });
        }
        if (!abort.signal.aborted) event('completed', { simulated: true, charged_seconds: 0 });
        res.end();
      }
    } catch (error) {
      if (res.destroyed) return;
      const code = error instanceof ApiError ? error.code : 'internal_error';
      if (res.headersSent) {
        res.end(`event: failed\ndata: ${JSON.stringify({ code, request_id: requestId })}\n\n`);
      } else {
        json(res, error instanceof ApiError ? error.status : 500, { error: { code, request_id: requestId } });
      }
    }
  });
  server.requestTimeout = 10_000;
  server.headersTimeout = 5_000;
  server.timeout = 15_000;
  return server;
}
