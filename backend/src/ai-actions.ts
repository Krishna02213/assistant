import type { AnswerProvider } from './contracts.ts';
import { setTimeout } from 'node:timers/promises';
import type {ProviderContext} from './request-context.ts';

export const actionPurposes = ['classify', 'draft', 'prewarm', 'summary', 'screen'] as const;
export type ActionPurpose = typeof actionPurposes[number];
export type AIPurpose = 'answer' | ActionPurpose;
export interface ActionProvider {
  stream(purpose: ActionPurpose, input: string, signal: AbortSignal, context?:ProviderContext): AsyncIterable<string>;
}

// This adapter is only wired in local-ledger. It does not import an AI SDK,
// access environment keys, echo inputs or perform a network request.
export class FakeActionProvider implements ActionProvider {
  private delayMs: number;
  constructor(delayMs = 0) { this.delayMs = delayMs; }
  async *stream(purpose: ActionPurpose, _input: string, signal: AbortSignal) {
    const outputs: Record<ActionPurpose, string> = {
      classify: JSON.stringify({ verdict: 'uncertain', simulated: true }),
      draft: '## Short\n- **Simulation:** This is a local draft fixture, not an AI answer.\n',
      prewarm: JSON.stringify({ status: 'simulated_only', provider_ready: false }),
      summary: '## Summary\n- **Simulation:** This is a local summary fixture; no conversation was analyzed.\n',
      screen: '## Short\n- **Simulation:** Screen-text adapter verified; no image or screen was analyzed.\n',
    };
    for (const chunk of outputs[purpose].match(/[\s\S]{1,24}/g) ?? []) {
      signal.throwIfAborted();
      if (this.delayMs) await setTimeout(this.delayMs, undefined, { signal });
      signal.throwIfAborted();
      yield chunk;
    }
  }
}

export function actionAdapter(provider: ActionProvider, purpose: ActionPurpose): AnswerProvider {
  return { stream: (input, signal, context) => provider.stream(purpose, input, signal,context) };
}
