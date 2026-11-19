import { test } from 'node:test';
import assert from 'node:assert/strict';
import { FakeActionProvider, actionAdapter, actionPurposes } from '../src/ai-actions.ts';

test('fake action adapters label canned output and never echo private input', async () => {
  for (const purpose of actionPurposes) {
    let output = '';
    for await (const chunk of actionAdapter(new FakeActionProvider(), purpose).stream('private text', new AbortController().signal)) output += chunk;
    assert(output.toLowerCase().includes('simulat'));
    assert(!output.includes('private text'));
    if (purpose === 'classify') assert.equal(JSON.parse(output).verdict, 'uncertain');
    if (purpose === 'prewarm') assert.equal(JSON.parse(output).provider_ready, false);
  }
});

test('fake action adapter stops before output when aborted', async () => {
  const controller = new AbortController(); controller.abort();
  await assert.rejects(async () => {
    for await (const _chunk of new FakeActionProvider().stream('draft', 'text', controller.signal)) assert.fail('no output after abort');
  });
});
