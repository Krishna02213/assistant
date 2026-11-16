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

export interface IdentityProvider {
  verify(token: string): Promise<{ userId: string; expiresAt: number } | null>;
}

export interface AccountRepository {
  getAccount(userId: string): Promise<Account | null>;
  getWallet(userId: string): Promise<Wallet | null>;
}

export interface AnswerProvider {
  stream(question: string, signal: AbortSignal): AsyncIterable<string>;
}

export type Dependencies = {
  identity: IdentityProvider;
  accounts: AccountRepository;
  answers: AnswerProvider;
  now: () => number;
};
