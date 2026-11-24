import type { PostgresBilling } from './billing.ts';
import type { PostgresAnswerRequests } from './answer-requests.ts';
import type { ActionProvider } from './ai-actions.ts';
import type { AudioProvider, PostgresAudioRelay } from './audio-relay.ts';
import type { PostgresSubscriptions } from './subscriptions.ts';
import type {ProviderContext} from './request-context.ts';

export type Account = {
  id: string;
  email: string;
  status: 'active' | 'disabled';
  role: 'customer' | 'admin';
};

export type Wallet = {
  available_seconds: number;
  reserved_seconds: number;
};

export type VerifiedIdentity = {
  userId: string;
  expiresAt: number;
  email?: string;
  sessionId?: string;
};

export interface IdentityProvider {
  verify(token: string): Promise<VerifiedIdentity | null>;
}

export interface AccountRepository {
  getAccount(userId: string): Promise<Account | null>;
  getWallet(userId: string): Promise<Wallet | null>;
}

export interface AuthRepository {
  provision(identity: VerifiedIdentity): Promise<Account>;
  isSessionRevoked(userId: string, sessionId: string): Promise<boolean>;
  revokeSession(userId: string, sessionId: string): Promise<void>;
}

export interface AnswerProvider {
  stream(question: string, signal: AbortSignal, context?:ProviderContext): AsyncIterable<string>;
}

export type Dependencies = {
  identity: IdentityProvider;
  accounts: AccountRepository;
  answers: AnswerProvider;
  now: () => number;
  auth?: AuthRepository;
  billing?: PostgresBilling;
  answerRequests?: PostgresAnswerRequests;
  actions?: ActionProvider;
  audioRelay?: PostgresAudioRelay;
  audioProvider?: AudioProvider;
  providerMode?: 'simulated' | 'managed';
  subscriptions?: PostgresSubscriptions;
  mode?: 'local-fake' | 'local-supabase' | 'local-ledger';
};
