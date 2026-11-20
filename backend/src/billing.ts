import { createHash } from 'node:crypto';
import type { Pool, PoolClient } from 'pg';
import type { Wallet } from './contracts.ts';

export class BillingError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string) { super(code); this.status = status; this.code = code; }
}

export type MeteredSession = {
  id: string; user_id: string;
  state: 'preparing' | 'active' | 'paused' | 'stopped' | 'expired' | 'exhausted';
  active_ms: number; charged_seconds: number; reserved_seconds: number;
  command_version: number;
  last_metered_ms: number | null; lease_expires_ms: number | null;
};
export type BillingSnapshot = { session: MeteredSession; wallet: Wallet; server_time_ms: number; simulated_services: true };
export type SessionAction = 'activate' | 'heartbeat' | 'pause' | 'resume' | 'stop';
type Context = { client: PoolClient; now: number; userId: string };
const leaseMs = 15_000;
const open = ['preparing', 'active', 'paused'];

export class PostgresBilling {
  private pool: Pool;
  private clock?: () => number;
  constructor(pool: Pool, testClock?: () => number) { this.pool = pool; this.clock = testClock; }

  private async transaction<T>(userId: string, work: (context: Context) => Promise<T>, reconcile = false, authSessionId?: string): Promise<T> {
    const client = await this.pool.connect();
    try {
      await client.query('BEGIN');
      const account = await client.query('SELECT status FROM assistant.accounts WHERE user_id=$1 FOR UPDATE', [userId]);
      if (!account.rowCount || (!reconcile && account.rows[0].status !== 'active')) throw new BillingError(403, 'account_disabled');
      if (authSessionId && !reconcile) {
        const revoked = await client.query('SELECT 1 FROM assistant.revoked_auth_sessions WHERE user_id=$1 AND session_id=$2', [userId, authSessionId]);
        if (revoked.rowCount) throw new BillingError(401, 'session_revoked');
      }
      const wallet = await client.query('SELECT user_id FROM assistant.wallets WHERE user_id=$1 FOR UPDATE', [userId]);
      if (!wallet.rowCount) throw new BillingError(503, 'wallet_unavailable');
      const now = this.clock ? this.clock() : Number((await client.query(
        'SELECT floor(extract(epoch FROM clock_timestamp())*1000)::bigint AS ms')).rows[0].ms);
      if (!Number.isSafeInteger(now) || now < 0) throw new BillingError(500, 'invalid_server_clock');
      const result = await work({ client, userId, now });
      await client.query('COMMIT');
      return result;
    } catch (error) { await client.query('ROLLBACK'); throw error; }
    finally { client.release(); }
  }

  private async once<T>(context: Context, key: string, payload: unknown, work: () => Promise<T>): Promise<T> {
    if (!/^[A-Za-z0-9._:-]{8,128}$/.test(key)) throw new BillingError(400, 'invalid_idempotency_key');
    const hash = createHash('sha256').update(JSON.stringify(payload)).digest('hex');
    const old = await context.client.query('SELECT payload_hash,response FROM assistant.billing_operations WHERE user_id=$1 AND operation_key=$2', [context.userId, key]);
    if (old.rowCount) {
      if (old.rows[0].payload_hash !== hash) throw new BillingError(409, 'idempotency_conflict');
      return old.rows[0].response as T;
    }
    const result = await work();
    await context.client.query('INSERT INTO assistant.billing_operations(user_id,operation_key,payload_hash,response) VALUES ($1,$2,$3,$4)',
      [context.userId, key, hash, JSON.stringify(result)]);
    return result;
  }

  private async wallet(context: Context): Promise<Wallet> {
    return (await context.client.query<Wallet>('SELECT available_seconds,reserved_seconds FROM assistant.wallets WHERE user_id=$1', [context.userId])).rows[0];
  }

  private async entry(context: Context, sessionId: string | null, kind: string, available: number, reserved: number, consumed = 0, reference: string | null = null) {
    if (!available && !reserved && !consumed) return;
    await context.client.query(`INSERT INTO assistant.credit_ledger
      (user_id,session_id,kind,available_delta,reserved_delta,consumed_seconds,reference) VALUES ($1,$2,$3,$4,$5,$6,$7)`,
      [context.userId, sessionId, kind, available, reserved, consumed, reference]);
  }

  private async session(context: Context, id: string): Promise<MeteredSession> {
    if (!/^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i.test(id)) throw new BillingError(404, 'session_not_found');
    const result = await context.client.query('SELECT * FROM assistant.billing_sessions WHERE id=$1 AND user_id=$2 FOR UPDATE', [id, context.userId]);
    if (!result.rowCount) throw new BillingError(404, 'session_not_found');
    const row = result.rows[0];
    return { ...row, active_ms: Number(row.active_ms),
      lease_expires_ms: row.lease_expires_ms === null ? null : Number(row.lease_expires_ms),
      last_metered_ms: row.last_metered_ms === null ? null : Number(row.last_metered_ms) };
  }

  private async save(context: Context, value: MeteredSession) {
    await context.client.query(`UPDATE assistant.billing_sessions SET state=$3,active_ms=$4,charged_seconds=$5,
      reserved_seconds=$6,last_metered_ms=$7,lease_expires_ms=$8,command_version=$9 WHERE id=$1 AND user_id=$2`,
      [value.id, context.userId, value.state, value.active_ms, value.charged_seconds,
        value.reserved_seconds, value.last_metered_ms, value.lease_expires_ms, value.command_version]);
    if (value.state !== 'active') {
      await context.client.query(`UPDATE assistant.answer_requests SET state='cancelled',failure_code='session_inactive'
        WHERE session_id=$1 AND state='running'`, [value.id]);
      await context.client.query(`UPDATE assistant.audio_requests SET state='cancelled',failure_code='session_inactive'
        WHERE session_id=$1 AND state='running'`, [value.id]);
    }
  }

  private async consume(context: Context, value: MeteredSession, final: boolean) {
    const desired = final ? Math.ceil(value.active_ms / 1000) : Math.floor(value.active_ms / 1000);
    const delta = desired - value.charged_seconds;
    if (delta < 0 || delta > value.reserved_seconds) throw new BillingError(500, 'reservation_invariant');
    await this.entry(context, value.id, 'consume', 0, -delta, delta);
    value.charged_seconds = desired;
    value.reserved_seconds -= delta;
  }

  private async release(context: Context, value: MeteredSession, keep = 0) {
    const delta = value.reserved_seconds - keep;
    if (delta < 0) throw new BillingError(500, 'reservation_invariant');
    await this.entry(context, value.id, 'release', delta, -delta);
    value.reserved_seconds = keep;
  }

  private async settle(context: Context, value: MeteredSession) {
    if (value.state === 'active') {
      const end = Math.min(Math.max(context.now, value.last_metered_ms!), value.lease_expires_ms!);
      value.active_ms += end - value.last_metered_ms!;
      value.last_metered_ms = end;
      await this.consume(context, value, false);
    }
    if (['active', 'preparing'].includes(value.state) && context.now >= value.lease_expires_ms!) {
      await this.consume(context, value, true);
      await this.release(context, value);
      value.state = (await this.wallet(context)).available_seconds === 0 ? 'exhausted' : 'expired';
      value.lease_expires_ms = null;
      value.last_metered_ms = null;
    }
    await this.save(context, value);
  }

  private async reserve(context: Context, value: MeteredSession, preparing = false) {
    const fraction = value.active_ms % 1000;
    const target = Math.ceil((leaseMs + fraction) / 1000);
    const wallet = await this.wallet(context);
    const extra = Math.min(target - value.reserved_seconds, wallet.available_seconds);
    await this.entry(context, value.id, 'reserve', -extra, extra);
    value.reserved_seconds += extra;
    const duration = Math.min(leaseMs, value.reserved_seconds * 1000 - fraction);
    if (duration <= 0) throw new BillingError(402, 'insufficient_credit');
    const now = Math.max(context.now, value.last_metered_ms ?? 0);
    value.lease_expires_ms = now + (preparing ? leaseMs : duration);
    value.last_metered_ms = preparing ? null : now;
  }

  private async snapshot(context: Context, session: MeteredSession): Promise<BillingSnapshot> {
    return { session, wallet: await this.wallet(context), server_time_ms: context.now, simulated_services: true };
  }

  // Trusted server integration only: a future verified invoice webhook maps its
  // server-owned plan to seconds. This method has NO customer-facing grant route.
  async grantIncludedSeconds(userId: string, sourceId: string, seconds: number): Promise<Wallet> {
    if (!sourceId || sourceId.length > 200 || !Number.isSafeInteger(seconds) || seconds <= 0 || seconds > 86_400_000) {
      throw new BillingError(400, 'invalid_grant');
    }
    return this.transaction(userId, context => this.once(context,
      'grant:' + createHash('sha256').update(sourceId).digest('hex'), { sourceId, seconds }, async () => {
        await this.entry(context, null, 'grant', seconds, 0, 0, 'included/' + sourceId);
        return this.wallet(context);
      }));
  }

  async prepare(userId: string, key: string, authSessionId?: string): Promise<BillingSnapshot> {
    return this.transaction(userId, context => this.once(context, key, { action: 'prepare' }, async () => {
      const existing = await context.client.query('SELECT id FROM assistant.billing_sessions WHERE user_id=$1 AND state=ANY($2::text[])', [userId, open]);
      for (const row of existing.rows) {
        const previous = await this.session(context, row.id);
        await this.settle(context, previous);
        if (open.includes(previous.state)) throw new BillingError(409, 'session_conflict');
      }
      if ((await this.wallet(context)).available_seconds <= 0) throw new BillingError(402, 'insufficient_credit');
      const created = await context.client.query("INSERT INTO assistant.billing_sessions(user_id,state) VALUES ($1,'preparing') RETURNING id", [userId]);
      const value = await this.session(context, created.rows[0].id);
      await this.reserve(context, value, true);
      await this.save(context, value);
      return this.snapshot(context, value);
    }), false, authSessionId);
  }

  async act(userId: string, id: string, action: SessionAction, key: string, authSessionId?: string, expectedVersion?: number): Promise<BillingSnapshot> {
    // Preserve pre-version payload hashes for unversioned safety-stop retries.
    const payload = expectedVersion === undefined ? { id, action } : { id, action, expectedVersion };
    return this.transaction(userId, context => this.once(context, key, payload, async () => {
      const value = await this.session(context, id);
      if (expectedVersion !== undefined && expectedVersion !== value.command_version) throw new BillingError(409, 'session_version_conflict');
      await this.settle(context, value);
      if (!open.includes(value.state)) return this.snapshot(context, value);
      if (action === 'activate' || action === 'resume') {
        if (value.state !== (action === 'activate' ? 'preparing' : 'paused')) throw new BillingError(409, 'invalid_state');
        await this.reserve(context, value);
        value.state = 'active';
      } else if (action === 'heartbeat') {
        if (value.state !== 'active') throw new BillingError(409, 'invalid_state');
        await this.reserve(context, value);
      } else if (action === 'pause') {
        if (!['active', 'preparing', 'paused'].includes(value.state)) throw new BillingError(409, 'invalid_state');
        // Hold one fractional second until final settlement so repeated pauses
        // cannot overcharge by rounding up each interval.
        await this.release(context, value, value.active_ms % 1000 ? 1 : 0);
        value.state = 'paused'; value.lease_expires_ms = null; value.last_metered_ms = null;
      } else {
        await this.consume(context, value, true);
        await this.release(context, value);
        value.state = 'stopped'; value.lease_expires_ms = null; value.last_metered_ms = null;
      }
      value.command_version += 1;
      await this.save(context, value);
      return this.snapshot(context, value);
    }), false, authSessionId);
  }

  async get(userId: string, id: string, authSessionId?: string): Promise<BillingSnapshot> {
    return this.transaction(userId, async context => {
      const value = await this.session(context, id);
      await this.settle(context, value);
      return this.snapshot(context, value);
    }, false, authSessionId);
  }

  // Admission/check callback must only do local DB work, never a provider call
  // under these locks. Streaming happens after the transaction and revalidates.
  async withActiveSession<T>(userId: string, id: string, work: (client: PoolClient, now: number) => Promise<T>, authSessionId?: string, expectedVersion?: number): Promise<T> {
    return this.transaction(userId, async context => {
      const value = await this.session(context, id);
      await this.settle(context, value);
      if (value.state !== 'active') throw new BillingError(409, 'session_not_active');
      if (expectedVersion !== undefined && expectedVersion !== value.command_version) throw new BillingError(409, 'session_version_conflict');
      return work(context.client, context.now);
    }, false, authSessionId);
  }

  async current(userId: string, authSessionId?: string): Promise<BillingSnapshot | null> {
    return this.transaction(userId, async context => {
      const result = await context.client.query('SELECT id FROM assistant.billing_sessions WHERE user_id=$1 AND state=ANY($2::text[])', [userId, open]);
      if (!result.rowCount) return null;
      const value = await this.session(context, result.rows[0].id);
      await this.settle(context, value);
      return this.snapshot(context, value);
    }, false, authSessionId);
  }

  async stopCurrent(userId: string): Promise<void> {
    await this.transaction(userId, async context => {
      const rows = await context.client.query('SELECT id FROM assistant.billing_sessions WHERE user_id=$1 AND state=ANY($2::text[])', [userId, open]);
      for (const row of rows.rows) {
        const value = await this.session(context, row.id);
        await this.settle(context, value);
        if (!open.includes(value.state)) continue;
        await this.consume(context, value, true);
        await this.release(context, value);
        value.state = 'stopped'; value.lease_expires_ms = null; value.last_metered_ms = null;
        value.command_version += 1;
        await this.save(context, value);
      }
    }, true);
  }

  async reconcileExpired(): Promise<number> {
    const now = this.clock ? this.clock() : Number((await this.pool.query(
      'SELECT floor(extract(epoch FROM clock_timestamp())*1000)::bigint AS ms')).rows[0].ms);
    const candidates = await this.pool.query(`SELECT id,user_id FROM assistant.billing_sessions
      WHERE state IN ('preparing','active') AND lease_expires_ms<=$1 ORDER BY lease_expires_ms LIMIT 100`, [now]);
    for (const row of candidates.rows) {
      await this.transaction(row.user_id, async context => { await this.settle(context, await this.session(context, row.id)); }, true);
    }
    return candidates.rowCount ?? 0;
  }
}
