import { createServer } from 'node:http';
import type { IncomingMessage, ServerResponse } from 'node:http';
import { randomUUID } from 'node:crypto';
import type { Dependencies } from './contracts.ts';
import { AccountDisabledError, AuthUnavailableError, SessionRevokedError } from './auth.ts';
import { BillingError } from './billing.ts';
import type { SessionAction } from './billing.ts';
import { streamMeteredAnswer } from './answer-stream.ts';
import { actionAdapter } from './ai-actions.ts';
import type { ActionPurpose } from './ai-actions.ts';
import { readAudioChunk, relayAudio } from './audio-relay.ts';
import type { AudioChannel } from './audio-relay.ts';
import { PaymentError } from './razorpay.ts';
import {validateContext} from './request-context.ts';

class ApiError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string) {
    super(code);
    this.status = status;
    this.code = code;
  }
}

async function readInput(req: IncomingMessage, field = 'question',withContext=false) {
  if (req.headers['content-type']?.split(';')[0].trim().toLowerCase() !== 'application/json') {
    throw new ApiError(415, 'unsupported_media_type');
  }
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > (withContext?750_000:16_384)) throw new ApiError(413, 'payload_too_large');
    chunks.push(chunk);
  }
  let body: unknown;
  try { body = JSON.parse(Buffer.concat(chunks).toString('utf8')); }
  catch { throw new ApiError(400, 'invalid_json'); }
  if (!body || typeof body !== 'object' || Array.isArray(body)) throw new ApiError(400, 'invalid_question');
  const fields = body as Record<string, unknown>;
  if (Object.keys(fields).some(key => key !== field && (!withContext || key!=='context'))) throw new ApiError(400, 'unknown_field');
  const input = fields[field];
  if (typeof input !== 'string' || !input.trim() || input.length > 4000) {
    throw new ApiError(400, 'invalid_question');
  }
  return {input:input.trim(),context:withContext?validateContext(fields.context):undefined};
}
async function readQuestion(req:IncomingMessage){return (await readInput(req)).input;}

function json(res: ServerResponse, status: number, body: unknown) {
  res.writeHead(status, { 'content-type': 'application/json; charset=utf-8' });
  res.end(JSON.stringify(body));
}

export function createLocalServer(deps: Dependencies) {
  const mode = deps.mode ?? (deps.auth ? 'local-supabase' : 'local-fake');
  if (deps.providerMode === 'managed' && (mode !== 'local-supabase' || !deps.auth || !deps.billing || !deps.answerRequests || !deps.audioRelay || !deps.audioProvider)) {
    throw new Error('Managed provider access requires verified auth and metered stores.');
  }
  if(deps.subscriptions&&(mode!=='local-supabase'||!deps.auth||!deps.billing))throw new Error('Subscription checkout requires verified auth and a persistent ledger.');
  const meterResponse = <T extends {simulated_services:boolean}>(value:T) =>
    ({...value, simulated_services:deps.providerMode !== 'managed'});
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
        json(res, 200, { status: 'ok', mode, persistence: deps.auth || deps.billing ? 'postgres' : 'memory', billing_enabled: false });
        return;
      }
      if(req.url==='/v1/payments/webhook'&&deps.subscriptions){
        if(req.method!=='POST')throw new ApiError(405,'method_not_allowed');
        if(req.headers['content-type']?.split(';')[0].trim().toLowerCase()!=='application/json')throw new ApiError(415,'unsupported_media_type');
        const chunks:Buffer[]=[];let size=0;
        for await(const chunk of req){size+=chunk.length;if(size>262_144)throw new ApiError(413,'payload_too_large');chunks.push(chunk);}
        json(res,200,await deps.subscriptions.webhook(Buffer.concat(chunks),req.headers['x-razorpay-signature'],req.headers['x-razorpay-event-id']));
        return;
      }
      const routes = new Map([
        ['/v1/me', 'GET'], ['/v1/wallet', 'GET'],
      ]);
      if (deps.auth) {
        routes.set('/v1/auth/bootstrap', 'POST');
        routes.set('/v1/auth/logout', 'POST');
      } else if (!deps.billing) { routes.set('/dev/answers', 'POST'); }
      if(deps.subscriptions){routes.set('/v1/subscription','GET');routes.set('/v1/subscription/checkout','POST');}
      const paymentCommand=/^\/v1\/subscription\/(recover|cancel|refund\/(inv_[A-Za-z0-9]{1,80}))$/.exec(req.url??'');
      if(paymentCommand&&deps.subscriptions)routes.set(req.url!,'POST');
      const sessionMatch = /^\/v1\/sessions\/([0-9a-f-]{36})(?:\/(activate|heartbeat|pause|resume|stop))?$/.exec(req.url ?? '');
      const answerMatch = /^\/v1\/sessions\/([0-9a-f-]{36})\/answers$/.exec(req.url ?? '');
      const actionMatch = /^\/v1\/sessions\/([0-9a-f-]{36})\/actions\/(classify|draft|prewarm|summary|screen)$/.exec(req.url ?? '');
      const audioMatch = /^\/v1\/sessions\/([0-9a-f-]{36})\/audio\/(me|them)$/.exec(req.url ?? '');
      const audioStatusMatch = /^\/v1\/sessions\/([0-9a-f-]{36})\/audio$/.exec(req.url ?? '');
      if (answerMatch && deps.answerRequests && deps.billing) routes.set(req.url!, 'POST');
      if (actionMatch && deps.actions && deps.answerRequests && deps.billing) routes.set(req.url!, 'POST');
      if (audioMatch && deps.audioRelay && deps.audioProvider && deps.billing) routes.set(req.url!, 'POST');
      if (audioStatusMatch && deps.audioRelay && deps.audioProvider && deps.billing) routes.set(req.url!, 'GET');
      if (deps.billing) {
        routes.set('/v1/sessions', 'POST');
        routes.set('/v1/sessions/current', 'GET');
        if (sessionMatch) routes.set(req.url!, sessionMatch[2] ? 'POST' : 'GET');
      }
      const method = routes.get(req.url ?? '');
      if (!method) throw new ApiError(404, 'not_found');
      if (req.method !== method) {
        res.setHeader('allow', method);
        throw new ApiError(405, 'method_not_allowed');
      }
      const match = /^Bearer ([A-Za-z0-9_.-]{1,8192})$/.exec(req.headers.authorization ?? '');
      const identity = match ? await deps.identity.verify(match[1]) : null;
      if (!identity || identity.expiresAt <= deps.now()) throw new ApiError(401, 'unauthenticated');
      if (deps.auth) {
        if (!identity.email || !identity.sessionId) throw new ApiError(401, 'unauthenticated');
        if (req.url?.startsWith('/v1/auth/') &&
            (req.headers['transfer-encoding'] || Number(req.headers['content-length'] ?? 0) > 0)) {
          throw new ApiError(400, 'body_not_allowed');
        }
        if (await deps.auth.isSessionRevoked(identity.userId, identity.sessionId)) {
          if (req.url === '/v1/auth/logout') {
            await deps.billing?.stopCurrent(identity.userId);
            json(res, 200, { signed_out: true, scope: 'backend_session' });
            return;
          }
          throw new ApiError(401, 'session_revoked');
        }
        if (req.url === '/v1/auth/bootstrap') {
          const account = await deps.auth.provision(identity);
          json(res, 200, { account, wallet: await deps.accounts.getWallet(account.id), mode });
          return;
        }
      }
      const account = await deps.accounts.getAccount(identity.userId);
      if (!account || account.status !== 'active') throw new ApiError(403, 'account_disabled');
      if (req.url === '/v1/auth/logout' && deps.auth && identity.sessionId) {
        await deps.auth.revokeSession(identity.userId, identity.sessionId);
        await deps.billing?.stopCurrent(identity.userId);
        json(res, 200, { signed_out: true, scope: 'backend_session' });
      } else if(paymentCommand&&deps.subscriptions){
        if(req.headers['transfer-encoding']||Number(req.headers['content-length']??0)>0)throw new ApiError(400,'body_not_allowed');
        const result=paymentCommand[1]==='recover'?await deps.subscriptions.recover(account.id,identity.sessionId):
          paymentCommand[1]==='cancel'?await deps.subscriptions.cancel(account.id,identity.sessionId):
          await deps.subscriptions.refund(account.id,paymentCommand[2],identity.sessionId);
        json(res,200,result);
      } else if(req.url==='/v1/subscription'&&deps.subscriptions){
        json(res,200,await deps.subscriptions.current(account.id));
      } else if(req.url==='/v1/subscription/checkout'&&deps.subscriptions){
        if(req.headers['transfer-encoding']||Number(req.headers['content-length']??0)>0)throw new ApiError(400,'body_not_allowed');
        const key=req.headers['idempotency-key'];
        json(res,200,await deps.subscriptions.checkout(account.id,typeof key==='string'?key:'',identity.sessionId));
      } else if (audioStatusMatch && deps.audioRelay && deps.billing) {
        json(res,200,{...await deps.audioRelay.status(account.id,audioStatusMatch[1],identity.sessionId),simulated:deps.providerMode !== 'managed'});
      } else if (audioMatch && deps.audioRelay && deps.audioProvider && deps.billing) {
        const {pcm,sequence} = await readAudioChunk(req);
        const key = req.headers['idempotency-key'];
        const version = req.headers['x-session-version'];
        if (version === undefined) throw new ApiError(428, 'session_version_required');
        if (typeof version !== 'string' || !/^\d{1,10}$/.test(version) || Number(version) > 2_147_483_647) throw new ApiError(400,'invalid_session_version');
        const channel = audioMatch[2] as AudioChannel;
        const claimed = await deps.audioRelay.claim(account.id,audioMatch[1],channel,sequence,
          typeof key === 'string' ? key : '',pcm,Number(version),identity.sessionId);
        json(res,200,await relayAudio({store:deps.audioRelay,provider:deps.audioProvider,userId:account.id,
          sessionId:audioMatch[1],requestId:claimed,channel,sequence,pcm,authSessionId:identity.sessionId,
          tokenExpiresAt:identity.expiresAt,now:deps.now,clientSignal:abort.signal,simulated:deps.providerMode !== 'managed'}));
      } else if ((answerMatch || actionMatch) && deps.answerRequests && deps.billing) {
        const purpose = actionMatch?.[2] as ActionPurpose | undefined;
        const targetSession = (answerMatch ?? actionMatch)![1];
        const {input:question,context}=await readInput(req,purpose?'input':'question',true);
        if(context&&purpose&&!['draft','screen'].includes(purpose))throw new ApiError(400,'context_not_allowed');
        if(context?.image_jpeg&&purpose!=='screen')throw new ApiError(400,'image_not_allowed');
        const key = req.headers['idempotency-key'];
        const version = req.headers['x-session-version'];
        if (version === undefined) throw new ApiError(428, 'session_version_required');
        if (typeof version !== 'string' || !/^\d{1,10}$/.test(version) || Number(version) > 2_147_483_647) throw new ApiError(400, 'invalid_session_version');
        const claimed = await deps.answerRequests.claim(account.id, targetSession, typeof key === 'string' ? key : '', question, Number(version), identity.sessionId, purpose,context);
        await streamMeteredAnswer({ store: deps.answerRequests,
          provider: purpose ? actionAdapter(deps.actions!, purpose) : deps.answers, purpose, context, simulated:deps.providerMode !== 'managed', userId: account.id,
          sessionId: targetSession, requestId: claimed, authSessionId: identity.sessionId,
          tokenExpiresAt: identity.expiresAt, now: deps.now, question, response: res, clientSignal: abort.signal });
      } else if (deps.billing && req.url?.startsWith('/v1/sessions')) {
        if (req.method === 'POST' && (req.headers['transfer-encoding'] || Number(req.headers['content-length'] ?? 0) > 0)) {
          throw new ApiError(400, 'body_not_allowed');
        }
        const rawKey = req.headers['idempotency-key'];
        const key = typeof rawKey === 'string' ? rawKey : '';
        if (req.url === '/v1/sessions') {
          json(res, 200, meterResponse(await deps.billing.prepare(account.id, key, identity.sessionId)));
        } else if (req.url === '/v1/sessions/current') {
          const current=await deps.billing.current(account.id, identity.sessionId);
          json(res, 200, { current: current ? meterResponse(current) : null });
        } else if (sessionMatch?.[2]) {
          const rawVersion = req.headers['x-session-version'];
          if (sessionMatch[2] !== 'stop' && rawVersion === undefined) throw new ApiError(428, 'session_version_required');
          if (rawVersion !== undefined && (typeof rawVersion !== 'string' || !/^\d{1,10}$/.test(rawVersion) || Number(rawVersion) > 2_147_483_647)) {
            throw new ApiError(400, 'invalid_session_version');
          }
          json(res, 200, meterResponse(await deps.billing.act(account.id, sessionMatch[1], sessionMatch[2] as SessionAction, key, identity.sessionId,
            rawVersion === undefined ? undefined : Number(rawVersion))));
        } else if (sessionMatch) {
          json(res, 200, meterResponse(await deps.billing.get(account.id, sessionMatch[1], identity.sessionId)));
        }
      } else if (req.url === '/v1/me') {
        json(res, 200, { account, mode, capabilities: { paid_sessions: false, demo_answers: !deps.auth && !deps.billing,
          ...(deps.providerMode === 'managed' ? {managed_ai:true,metered_sessions:true,managed_actions:!!deps.actions} : {}),
          ...(deps.subscriptions?{subscription_checkout:'razorpay_test'}:{}) } });
      } else if (req.url === '/v1/wallet') {
        await deps.billing?.current(account.id, identity.sessionId);
        const wallet = await deps.accounts.getWallet(account.id);
        if (!wallet) throw new ApiError(503, 'wallet_unavailable');
        json(res, 200, { ...wallet, simulated: !deps.auth, server_time: new Date(deps.now()).toISOString() });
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
      const failure = error instanceof ApiError || error instanceof BillingError || error instanceof PaymentError ? error : error instanceof AuthUnavailableError ?
        new ApiError(503, 'auth_unavailable') : error instanceof AccountDisabledError ?
          new ApiError(403, 'account_disabled') : error instanceof SessionRevokedError ?
            new ApiError(401, 'session_revoked') : new ApiError(500, 'internal_error');
      const code = failure.code;
      if (res.headersSent) {
        res.end(`event: failed\ndata: ${JSON.stringify({ code, request_id: requestId })}\n\n`);
      } else {
        json(res, failure.status, { error: { code, request_id: requestId } });
      }
    }
  });
  server.requestTimeout = 10_000;
  server.headersTimeout = 5_000;
  server.timeout = 15_000;
  return server;
}
