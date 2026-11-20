import {test} from 'node:test';
import assert from 'node:assert/strict';
import {FakeAudioProvider} from '../src/audio-relay.ts';

test('fake audio normalizes two labels without decoding/echoing PCM or calling a provider',async()=>{
  const provider=new FakeAudioProvider();
  assert.match(await provider.transcribe(Buffer.from('private raw audio'),'me',new AbortController().signal),/Simulated microphone transcript/);
  assert.match(await provider.transcribe(Buffer.alloc(320),'them',new AbortController().signal),/Simulated call transcript/);
});
test('fake audio refuses work after cancellation',async()=>{
  const controller=new AbortController();controller.abort();
  await assert.rejects(new FakeAudioProvider().transcribe(Buffer.alloc(320),'me',controller.signal));
});
