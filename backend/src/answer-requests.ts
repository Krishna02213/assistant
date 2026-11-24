import { createHash } from 'node:crypto';
import type { Pool } from 'pg';
import { BillingError, PostgresBilling } from './billing.ts';
import { actionPurposes } from './ai-actions.ts';
import type { AIPurpose } from './ai-actions.ts';
import type {ProviderContext} from './request-context.ts';

export const answerLimits = { durationMs: 8000, outputBytes: 32_768, chunks: 256, perSession: 30, perUserMinute: 20, checkIntervalMs: 100 };

export class PostgresAnswerRequests {
  private pool: Pool;
  private billing: PostgresBilling;
  constructor(pool: Pool, billing: PostgresBilling) { this.pool = pool; this.billing = billing; }

  async claim(userId: string, sessionId: string, key: string, question: string, version: number, authSessionId?: string, purpose: AIPurpose = 'answer',context?:ProviderContext): Promise<string> {
    if (purpose !== 'answer' && !actionPurposes.some(value => value === purpose)) throw new BillingError(400, 'invalid_ai_purpose');
    if (!/^[A-Za-z0-9._:-]{8,128}$/.test(key)) throw new BillingError(400, 'invalid_idempotency_key');
    // Preserve fingerprints for pre-migration answer retries.
    const payload = purpose === 'answer' ? { sessionId, question } : { sessionId, question, purpose };
    const fingerprint = createHash('sha256').update(JSON.stringify(context?{...payload,context}:payload)).digest('hex');
    return this.billing.withActiveSession(userId, sessionId, async (client, now) => {
      const old = await client.query('SELECT fingerprint,state FROM assistant.answer_requests WHERE user_id=$1 AND operation_key=$2', [userId, key]);
      if (old.rowCount) {
        if (old.rows[0].fingerprint !== fingerprint) throw new BillingError(409, 'idempotency_conflict');
        throw new BillingError(409, old.rows[0].state === 'running' ? 'answer_in_progress' : 'answer_already_processed');
      }
      await client.query(`UPDATE assistant.answer_requests SET state='cancelled',failure_code='request_expired'
        WHERE user_id=$1 AND state='running' AND (expires_ms<=$2 OR NOT EXISTS
          (SELECT 1 FROM assistant.billing_sessions s WHERE s.id=answer_requests.session_id AND s.state='active'))`, [userId, now]);
      const running = await client.query("SELECT 1 FROM assistant.answer_requests WHERE user_id=$1 AND state='running'", [userId]);
      if (running.rowCount) throw new BillingError(409, 'answer_in_progress');
      const count = await client.query('SELECT count(*)::integer AS count FROM assistant.answer_requests WHERE session_id=$1', [sessionId]);
      if (count.rows[0].count >= answerLimits.perSession) throw new BillingError(429, 'answer_budget_exhausted');
      const recent = await client.query('SELECT count(*)::integer AS count FROM assistant.answer_requests WHERE user_id=$1 AND created_ms>$2', [userId, now - 60_000]);
      if (recent.rows[0].count >= answerLimits.perUserMinute) throw new BillingError(429, 'answer_rate_limited');
      const created = await client.query(`INSERT INTO assistant.answer_requests(user_id,session_id,operation_key,fingerprint,state,expires_ms,created_ms,purpose)
        VALUES ($1,$2,$3,$4,'running',$5,$6,$7) RETURNING id`, [userId, sessionId, key, fingerprint, now + answerLimits.durationMs, now, purpose]);
      return created.rows[0].id;
    }, authSessionId, version);
  }

  async check(userId: string, sessionId: string, requestId: string, authSessionId?: string): Promise<void> {
    await this.billing.withActiveSession(userId, sessionId, async (client, now) => {
      const result = await client.query(`SELECT state,expires_ms FROM assistant.answer_requests
        WHERE id=$1 AND user_id=$2 AND session_id=$3`, [requestId, userId, sessionId]);
      if (!result.rowCount || result.rows[0].state !== 'running') throw new BillingError(409, 'answer_interrupted');
      if (Number(result.rows[0].expires_ms) <= now) throw new BillingError(408, 'answer_timeout');
    }, authSessionId);
  }

  async finish(requestId: string, state: 'completed' | 'failed' | 'cancelled', code: string | null = null): Promise<boolean> {
    const result = await this.pool.query(`UPDATE assistant.answer_requests SET state=$2,failure_code=$3
      WHERE id=$1 AND state='running' RETURNING id`, [requestId, state, code]);
    return result.rowCount === 1;
  }
}
