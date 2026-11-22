import { createHash } from 'node:crypto';
import type { IncomingMessage } from 'node:http';
import type { Pool } from 'pg';
import { BillingError, PostgresBilling } from './billing.ts';

export type AudioChannel = 'me' | 'them';
export const audioLimits = { bytes: 32_000, durationMs: 2000, outputBytes: 2000,
  perSession: 240, perMinute: 120, checkIntervalMs: 100 };
export interface AudioProvider {
  transcribe(pcm: Buffer, channel: AudioChannel, signal: AbortSignal): Promise<string>;
}
export class FakeAudioProvider implements AudioProvider {
  async transcribe(_pcm: Buffer, channel: AudioChannel, signal: AbortSignal) {
    signal.throwIfAborted();
    return `Simulated ${channel === 'me' ? 'microphone' : 'call'} transcript. No speech recognition occurred.`;
  }
}

export async function readAudioChunk(req: IncomingMessage): Promise<{ pcm: Buffer; sequence: number }> {
  if (req.headers['content-type'] !== 'application/octet-stream' ||
      req.headers['x-audio-format'] !== 'pcm_s16le_16000_mono') throw new BillingError(415, 'unsupported_audio_format');
  const sequence = req.headers['x-audio-sequence'];
  if (typeof sequence !== 'string' || !/^(0|[1-9]\d{0,6})$/.test(sequence)) throw new BillingError(400, 'invalid_audio_sequence');
  let size = 0;
  const chunks: Buffer[] = [];
  for await (const chunk of req) {
    size += chunk.length;
    if (size > audioLimits.bytes) throw new BillingError(413, 'audio_input_limit');
    chunks.push(chunk);
  }
  if (size < 2 || size % 2 !== 0) throw new BillingError(400, 'invalid_audio_chunk');
  return { pcm: Buffer.concat(chunks), sequence: Number(sequence) };
}

export class PostgresAudioRelay {
  private pool: Pool;
  private billing: PostgresBilling;
  constructor(pool: Pool, billing: PostgresBilling) { this.pool = pool; this.billing = billing; }

  async status(userId: string, sessionId: string, authSessionId?: string) {
    return this.billing.withActiveSession(userId,sessionId,async(client,now)=>{
      await client.query(`UPDATE assistant.audio_requests SET state='cancelled',failure_code='audio_expired'
        WHERE session_id=$1 AND state='running' AND expires_ms<=$2`,[sessionId,now]);
      const rows=await client.query(`SELECT channel,max(sequence)+1 AS next_sequence,bool_or(state='running') AS running
        FROM assistant.audio_requests WHERE session_id=$1 GROUP BY channel`,[sessionId]);
      return {simulated:true,format:'pcm_s16le_16000_mono',channels:(['me','them'] as const).map(channel=>{
        const value=rows.rows.find(row=>row.channel===channel);
        return {channel,next_sequence:value?.next_sequence ?? 0,running:value?.running ?? false};
      })};
    },authSessionId);
  }

  async claim(userId: string, sessionId: string, channel: AudioChannel, sequence: number,
    key: string, pcm: Buffer, version: number, authSessionId?: string): Promise<string> {
    if (!['me','them'].includes(channel) || !Number.isInteger(sequence) || sequence < 0 || sequence > 9_999_999 ||
        pcm.length < 2 || pcm.length > audioLimits.bytes || pcm.length % 2) throw new BillingError(400, 'invalid_audio_chunk');
    if (!/^[A-Za-z0-9._:-]{8,128}$/.test(key)) throw new BillingError(400, 'invalid_idempotency_key');
    const fingerprint = createHash('sha256').update(JSON.stringify({ sessionId, channel, sequence })).update(pcm).digest('hex');
    return this.billing.withActiveSession(userId, sessionId, async (client, now) => {
      const old = await client.query('SELECT fingerprint FROM assistant.audio_requests WHERE user_id=$1 AND operation_key=$2', [userId,key]);
      if (old.rowCount) throw new BillingError(409, old.rows[0].fingerprint === fingerprint ? 'audio_already_processed' : 'idempotency_conflict');
      await client.query(`UPDATE assistant.audio_requests SET state='cancelled',failure_code='audio_expired'
        WHERE user_id=$1 AND state='running' AND expires_ms<=$2`, [userId,now]);
      const running = await client.query("SELECT 1 FROM assistant.audio_requests WHERE user_id=$1 AND channel=$2 AND state='running'", [userId,channel]);
      if (running.rowCount) throw new BillingError(409, 'audio_channel_busy');
      const previous = await client.query(`SELECT coalesce(max(sequence),-1)::integer AS last,
        coalesce(sum(byte_count),0)::integer AS bytes FROM assistant.audio_requests WHERE session_id=$1 AND channel=$2`, [sessionId,channel]);
      if (sequence !== previous.rows[0].last + 1) throw new BillingError(409, 'audio_sequence_conflict');
      const meter = await client.query('SELECT active_ms FROM assistant.billing_sessions WHERE id=$1', [sessionId]);
      // PCM is 32 bytes/ms. At most one second of source audio may lead active time.
      if (previous.rows[0].bytes + pcm.length > (Number(meter.rows[0].active_ms) + 1000) * 32) throw new BillingError(429, 'audio_pacing_limit');
      const count = await client.query(`SELECT count(*) FILTER (WHERE session_id=$2)::integer AS session_count,
        count(*) FILTER (WHERE created_ms>$3)::integer AS recent FROM assistant.audio_requests WHERE user_id=$1`, [userId,sessionId,now-60_000]);
      if (count.rows[0].session_count >= audioLimits.perSession || count.rows[0].recent >= audioLimits.perMinute) throw new BillingError(429, 'audio_budget_exhausted');
      const result = await client.query(`INSERT INTO assistant.audio_requests(user_id,session_id,channel,sequence,operation_key,fingerprint,byte_count,state,created_ms,expires_ms)
        VALUES ($1,$2,$3,$4,$5,$6,$7,'running',$8,$9) RETURNING id`, [userId,sessionId,channel,sequence,key,fingerprint,pcm.length,now,now+audioLimits.durationMs]);
      return result.rows[0].id;
    }, authSessionId, version);
  }

  async check(userId: string, sessionId: string, id: string, authSessionId?: string) {
    await this.billing.withActiveSession(userId,sessionId,async (client,now) => {
      const row = await client.query('SELECT state,expires_ms FROM assistant.audio_requests WHERE id=$1 AND user_id=$2 AND session_id=$3', [id,userId,sessionId]);
      if (!row.rowCount || row.rows[0].state !== 'running') throw new BillingError(409, 'audio_interrupted');
      if (Number(row.rows[0].expires_ms) <= now) throw new BillingError(408, 'audio_timeout');
    }, authSessionId);
  }
  async finish(id: string, state: 'completed'|'failed'|'cancelled', code: string | null = null) {
    return (await this.pool.query(`UPDATE assistant.audio_requests SET state=$2,failure_code=$3 WHERE id=$1 AND state='running' RETURNING id`, [id,state,code])).rowCount === 1;
  }
}

export async function relayAudio(options: {
  store: PostgresAudioRelay; provider: AudioProvider; userId: string; sessionId: string; requestId: string;
  channel: AudioChannel; sequence: number; pcm: Buffer; authSessionId?: string;
  tokenExpiresAt: number; now: () => number; clientSignal: AbortSignal;
  simulated?: boolean;
}) {
  const {store,userId,sessionId,requestId,authSessionId} = options;
  const controller = new AbortController();
  const disconnect = () => controller.abort(new BillingError(499, 'client_disconnected'));
  options.clientSignal.addEventListener('abort',disconnect,{once:true});
  if (options.clientSignal.aborted) disconnect();
  const timeout = setTimeout(() => controller.abort(new BillingError(408,'audio_timeout')),audioLimits.durationMs);
  let checking = false, finalizing = false;
  const check = async () => {
    if (options.now() >= options.tokenExpiresAt) throw new BillingError(401,'unauthenticated');
    await store.check(userId,sessionId,requestId,authSessionId); controller.signal.throwIfAborted();
  };
  const watcher = setInterval(async () => {
    if (checking || finalizing || controller.signal.aborted) return;
    checking = true;
    try { await check(); }
    catch(error) { if (!finalizing) controller.abort(error instanceof BillingError ? error : new BillingError(503,'audio_check_unavailable')); }
    finally { checking = false; }
  },audioLimits.checkIntervalMs);
  let onAbort: () => void = () => {};
  try {
    await check();
    const aborted = new Promise<never>((_,reject) => {
      onAbort = () => reject(controller.signal.reason);
      controller.signal.addEventListener('abort',onAbort,{once:true});
      if (controller.signal.aborted) onAbort();
    });
    const upstream = Promise.resolve().then(() => {
      controller.signal.throwIfAborted();
      return options.provider.transcribe(options.pcm,options.channel,controller.signal);
    });
    const text = await Promise.race([upstream,aborted]);
    await check();
    if (typeof text !== 'string' || Buffer.byteLength(text) > audioLimits.outputBytes) throw new BillingError(413,'audio_output_limit');
    finalizing = true;
    if (!await store.finish(requestId,'completed')) throw new BillingError(409,'audio_interrupted');
    return { request_id: requestId, channel: options.channel, sequence: options.sequence, text, final: true,
      simulated: options.simulated ?? true, format: 'pcm_s16le_16000_mono', billing: 'active_session_time' };
  } catch(error) {
    const failure = error instanceof BillingError ? error : controller.signal.reason instanceof BillingError ? controller.signal.reason : new BillingError(503,'transcription_failed');
    controller.abort(failure);
    await store.finish(requestId,failure.code === 'transcription_failed' ? 'failed' : 'cancelled',failure.code);
    throw failure;
  } finally {
    clearTimeout(timeout);clearInterval(watcher);
    options.clientSignal.removeEventListener('abort',disconnect);
    controller.signal.removeEventListener('abort',onAbort);
    controller.abort();
  }
}
