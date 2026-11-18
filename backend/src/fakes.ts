import type { Account, AccountRepository, AnswerProvider, Dependencies, IdentityProvider, Wallet } from './contracts.ts';
import { setTimeout } from 'node:timers/promises';

// Public development fixtures, not passwords or production credentials.
export class FakeIdentityProvider implements IdentityProvider {
  async verify(token: string) {
    const userId = new Map([
      ['local-alice', 'alice'],
      ['local-bob', 'bob'],
      ['local-disabled', 'disabled'],
      ['local-expired', 'alice'],
      ['local-orphan', 'missing'],
    ]).get(token);
    if (!userId) return null;
    return { userId, expiresAt: token === 'local-expired' ? 0 : Number.MAX_SAFE_INTEGER };
  }
}

export class MemoryAccounts implements AccountRepository {
  private accounts = new Map<string, Account>([
    ['alice', { id: 'alice', email: 'alice@example.invalid', status: 'active', role: 'customer' }],
    ['bob', { id: 'bob', email: 'bob@example.invalid', status: 'active', role: 'customer' }],
    ['disabled', { id: 'disabled', email: 'disabled@example.invalid', status: 'disabled', role: 'customer' }],
  ]);
  private wallets = new Map<string, Wallet>([
    ['alice', { available_seconds: 600, reserved_seconds: 0 }],
    ['bob', { available_seconds: 0, reserved_seconds: 0 }],
  ]);

  async getAccount(userId: string) {
    const value = this.accounts.get(userId);
    return value ? { ...value } : null;
  }
  async getWallet(userId: string) {
    const value = this.wallets.get(userId);
    return value ? { ...value } : null;
  }
}

export class FakeAnswerProvider implements AnswerProvider {
  private delayMs: number;
  constructor(delayMs = 0) { this.delayMs = delayMs; }
  async *stream(_question: string, signal: AbortSignal) {
    // Intentionally canned. Do not send data to a provider or echo private inputs.
    for (const chunk of [
      '## Short\n- **Local demo:** This is a simulated answer.\n',
      '## Detailed\n### Backend connection\n- **Transport:** The local API streamed this text.\n',
      '## Notes\n- **Simulation:** No Claude call or real payment occurred. A timed test session consumes test minutes.\n',
    ]) {
      if (signal.aborted) return;
      if (!this.delayMs) { yield chunk; continue; }
      for (const part of chunk.match(/[\s\S]{1,24}/g) ?? []) {
        try { await setTimeout(this.delayMs, undefined, { signal }); } catch { return; }
        yield part;
      }
    }
  }
}

export function createFakeDependencies(): Dependencies {
  return {
    identity: new FakeIdentityProvider(), accounts: new MemoryAccounts(),
    answers: new FakeAnswerProvider(), now: Date.now,
  };
}
