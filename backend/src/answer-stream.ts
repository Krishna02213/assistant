import { once } from 'node:events';
import type { ServerResponse } from 'node:http';
import type { AnswerProvider } from './contracts.ts';
import { BillingError } from './billing.ts';
import { answerLimits, PostgresAnswerRequests } from './answer-requests.ts';
import type { AIPurpose } from './ai-actions.ts';
import type {ProviderContext} from './request-context.ts';

async function nextOrAbort<T>(iterator: AsyncIterator<T>, signal: AbortSignal): Promise<IteratorResult<T>> {
  signal.throwIfAborted();
  let onAbort: () => void = () => {};
  const cancelled = new Promise<never>((_, reject) => {
    onAbort = () => reject(signal.reason);
    signal.addEventListener('abort', onAbort, { once: true });
  });
  try { return await Promise.race([iterator.next(), cancelled]); }
  finally { signal.removeEventListener('abort', onAbort); }
}

export async function streamMeteredAnswer(options: {
  store: PostgresAnswerRequests; provider: AnswerProvider; userId: string; sessionId: string;
  requestId: string; authSessionId?: string; tokenExpiresAt: number; now: () => number;
  question: string; response: ServerResponse; clientSignal: AbortSignal;
  purpose?: AIPurpose;
  simulated?: boolean;
  context?:ProviderContext;
}) {
  const { response, store, userId, sessionId, requestId, authSessionId } = options;
  const abort = new AbortController();
  const clientClosed = () => abort.abort(new BillingError(499, 'client_disconnected'));
  options.clientSignal.addEventListener('abort', clientClosed, { once: true });
  if (options.clientSignal.aborted) clientClosed();
  const timeout = setTimeout(() => abort.abort(new BillingError(408, 'answer_timeout')), answerLimits.durationMs);
  let checking = false;
  let finalizing = false;
  const check = async () => {
    if (options.tokenExpiresAt <= options.now()) throw new BillingError(401, 'unauthenticated');
    await store.check(userId, sessionId, requestId, authSessionId);
    abort.signal.throwIfAborted();
  };
  const watcher = setInterval(async () => {
    if (checking || abort.signal.aborted) return;
    checking = true;
    try { await check(); }
    catch (error) { if (!finalizing) abort.abort(error instanceof BillingError ? error : new BillingError(503, 'session_check_unavailable')); }
    finally { checking = false; }
  }, answerLimits.checkIntervalMs);
  watcher.unref();
  let iterator: AsyncIterator<string> | undefined;
  const event = async (name: string, data: unknown) => {
    abort.signal.throwIfAborted();
    if (!response.write(`event: ${name}\ndata: ${JSON.stringify(data)}\n\n`)) {
      await once(response, 'drain', { signal: abort.signal });
    }
  };
  try {
    await check(); // Recheck after admission, before starting the provider adapter.
    response.writeHead(200, { 'content-type': 'text/event-stream; charset=utf-8' });
    await event('started', { request_id: requestId, simulated: options.simulated ?? true, purpose: options.purpose ?? 'answer' });
    iterator = options.provider.stream(options.question, abort.signal,options.context)[Symbol.asyncIterator]();
    let bytes = 0;
    let chunks = 0;
    while (true) {
      const next = await nextOrAbort(iterator, abort.signal);
      if (next.done) break;
      await check(); // No stale output after a paused/stopped/revoked session.
      bytes += Buffer.byteLength(next.value);
      chunks += 1;
      if (bytes > answerLimits.outputBytes || chunks > answerLimits.chunks) throw new BillingError(413, 'answer_output_limit');
      await event('delta', { text: next.value });
    }
    await check();
    finalizing = true;
    clearInterval(watcher);
    if (!await store.finish(requestId, 'completed')) throw new BillingError(409, 'answer_interrupted');
    await event('completed', { simulated: options.simulated ?? true, billing: 'active_session_time', purpose: options.purpose ?? 'answer' });
    response.end();
  } catch (error) {
    const code = error instanceof BillingError ? error.code : abort.signal.reason instanceof BillingError ? abort.signal.reason.code : 'provider_failed';
    abort.abort(new BillingError(409, code));
    await store.finish(requestId, code === 'provider_failed' ? 'failed' : 'cancelled', code);
    if (!response.destroyed) {
      if (response.headersSent) response.end(`event: failed\ndata: ${JSON.stringify({ code, request_id: requestId })}\n\n`);
      else throw error instanceof BillingError ? error : new BillingError(503, code);
    }
  } finally {
    clearTimeout(timeout); clearInterval(watcher);
    options.clientSignal.removeEventListener('abort', clientClosed);
    abort.abort();
    if (iterator?.return) void Promise.resolve().then(() => iterator!.return!()).catch(() => {});
  }
}
