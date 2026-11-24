import {test} from 'node:test';
import assert from 'node:assert/strict';
import {ClaudeAnswerProvider,ClaudeActionProvider,DeepgramAudioProvider,managedProviderConfiguration} from '../src/managed-providers.ts';
import {createLocalServer} from '../src/app.ts';
import {createFakeDependencies} from '../src/fakes.ts';

const key='fixture-provider-key';

test('managed actions use purpose-specific bounded requests and strictly verify structured classifier/readiness output',async()=>{
  const inputs:{purpose:'classify'|'prewarm'|'draft'|'summary'|'screen';output:string;needle:string}[]=[
    {purpose:'classify',output:'{"verdict":"answer"}',needle:'Classify'},
    {purpose:'prewarm',output:'{"ready":true}',needle:'readiness'},
    {purpose:'draft',output:'## Short\nDraft',needle:'Draft'},
    {purpose:'summary',output:'## Summary\nSummary',needle:'Summarize'},
    {purpose:'screen',output:'## Short\nScreen text',needle:'reviewed screen'},
  ];
  for(const input of inputs){
    let calls=0;
    const provider=new ClaudeActionProvider({apiKey:key,model:'fixture',authorized:true,fetcher:async(_url,init)=>{
      calls++;const body=JSON.parse(String(init?.body));assert(body.system.includes(input.needle));assert.equal(body.max_tokens,512);
      assert.equal(body.messages[0].content,'private fixture input');return response(start+delta(input.output)+end());
    }});
    let result='';for await(const part of provider.stream(input.purpose,'private fixture input',signal()))result+=part;
    assert.equal(calls,1);
    if(input.purpose==='classify')assert.deepEqual(JSON.parse(result),{verdict:'answer',simulated:false});
    else if(input.purpose==='prewarm')assert.deepEqual(JSON.parse(result),{status:'ready',provider_ready:true});
    else assert.equal(result,input.output);
  }
});
test('managed action adapters reject malformed structured results and never invoke providers when disabled',async()=>{
  for(const output of ['not json','{"verdict":"invented"}','{"verdict":"answer","extra":true}']){
    const provider=new ClaudeActionProvider({apiKey:key,model:'fixture',authorized:true,fetcher:async()=>response(start+delta(output)+end())});
    await assert.rejects(async()=>{for await(const _ of provider.stream('classify','fixture',signal())){}},/invalid_provider_response/);
  }
  let calls=0;const provider=new ClaudeActionProvider({apiKey:key,model:'fixture',fetcher:async()=>{calls++;throw Error();}});
  await assert.rejects(async()=>{for await(const _ of provider.stream('draft','fixture',signal())){}},/provider_disabled/);assert.equal(calls,0);
});
const signal=()=>new AbortController().signal;
const frame=(name:string,data:unknown)=>`event: ${name}\ndata: ${JSON.stringify({type:name,...data as object})}\n\n`;
const start=frame('message_start',{message:{id:'msg_fixture'}});
const delta=(text:string)=>frame('content_block_delta',{delta:{type:'text_delta',text}});
const end=(reason='end_turn')=>frame('message_delta',{delta:{stop_reason:reason}})+frame('message_stop',{});
function response(wire:string){return new Response(wire,{headers:{'content-type':'text/event-stream'}});}
async function collect(provider:ClaudeAnswerProvider,input='question',abort=signal()){
  let text='';for await(const part of provider.stream(input,abort))text+=part;return text;
}
function claude(fetcher:typeof fetch){return new ClaudeAnswerProvider({apiKey:key,model:'fixture-model',authorized:true,fetcher});}
function deepgram(fetcher:typeof fetch){return new DeepgramAudioProvider({apiKey:key,model:'fixture-transcription-model',authorized:true,fetcher});}
function transcript(text:unknown){return new Response(JSON.stringify({results:{channels:[{alternatives:[{transcript:text}]}]}}),{headers:{'content-type':'application/json'}});}

test('provider adapters never call fetch without explicit authorization',async()=>{
  let calls=0;const fetcher:typeof fetch=async()=>{calls++;throw new Error('must not call');};
  await assert.rejects(collect(new ClaudeAnswerProvider({apiKey:key,model:'fixture',fetcher})),/provider_disabled/);
  await assert.rejects(new DeepgramAudioProvider({apiKey:key,model:'fixture',fetcher}).transcribe(Buffer.alloc(32000),'me',signal()),/provider_disabled/);
  assert.equal(calls,0);
});
test('live configuration is off by default and cannot use public fixture identity modes',()=>{
  assert.equal(managedProviderConfiguration({ANTHROPIC_API_KEY:key,DEEPGRAM_API_KEY:key},'local-ledger'),undefined);
  for(const mode of ['local-fake','local-ledger','local-supabase']){
    assert.throws(()=>managedProviderConfiguration({ASSISTANT_MANAGED_PROVIDERS_ENABLED:'true'},mode));
  }
  assert.throws(()=>managedProviderConfiguration({ASSISTANT_MANAGED_PROVIDERS_ENABLED:'yes'},'local-supabase'));
  assert.throws(()=>createLocalServer({...createFakeDependencies(),providerMode:'managed'}),/verified auth/);
  const result=managedProviderConfiguration({ASSISTANT_MANAGED_PROVIDERS_ENABLED:'true',ASSISTANT_ALLOW_CLAUDE_CALLS:'true',
    ASSISTANT_ALLOW_TRANSCRIPTION_CALLS:'true',ANTHROPIC_API_KEY:key,DEEPGRAM_API_KEY:key,
    ASSISTANT_CLAUDE_MODEL:'fixture-model',ASSISTANT_TRANSCRIPTION_MODEL:'fixture-model'},'local-supabase');
  assert.equal(result?.providerMode,'managed'); // Construction only, never invoke global fetch.
});
test('Claude uses fixed endpoint, current pinned version, server model and hard token budget',async()=>{
  let calls=0;
  const provider=claude(async(url,init)=>{
    calls++;assert.equal(String(url),'https://api.anthropic.com/v1/messages');assert.equal(init?.redirect,'error');
    const headers=new Headers(init?.headers);
    assert.equal(headers.get('authorization'),'Bearer '+key);assert.equal(headers.get('anthropic-version'),'2026-10-21');
    const body=JSON.parse(String(init?.body));assert.equal(body.model,'fixture-model');assert.equal(body.max_tokens,512);
    assert.equal(body.stream,true);assert.deepEqual(body.messages,[{role:'user',content:'private question'}]);assert.equal(body.tools,undefined);
    return response(start+delta('## Short\n- **Result:** fixture 🌏')+end());
  });
  assert.match(await collect(provider,'private question'),/fixture 🌏/);assert.equal(calls,1);
});
test('Claude SSE handles split UTF-8/CRLF boundaries without losing text',async()=>{
  const bytes=new TextEncoder().encode((start+delta('hello 🌏')+end()).replaceAll('\n','\r\n'));
  const provider=claude(async()=>new Response(new ReadableStream({start(controller){
    for(const byte of bytes)controller.enqueue(Uint8Array.of(byte));controller.close();
  }}),{headers:{'content-type':'text/event-stream'}}));
  assert.equal(await collect(provider),'hello 🌏');
});
test('Claude rejects incomplete, error, truncated and malformed provider streams',async()=>{
  for(const wire of [start+delta('partial'),start+delta('partial')+end('max_tokens'),
    start+frame('error',{error:{message:'private provider secret'}}),delta('too early')+end(),
    start+'event: content_block_delta\ndata: not-json\n\n']){
    await assert.rejects(collect(claude(async()=>response(wire))),error=>!String(error).includes('private provider secret'));
  }
});
test('Claude output/wire caps and upstream failures are sanitized without retries',async()=>{
  let calls=0;
  const provider=claude(async()=>{calls++;return new Response('private key details',{status:429});});
  await assert.rejects(collect(provider),/provider_unavailable/);assert.equal(calls,1);
  await assert.rejects(collect(claude(async()=>response(start+delta('x'.repeat(32769))+end()))));
  await assert.rejects(collect(claude(async()=>response('x'.repeat(140000)))));
});
test('abort prevents provider invocation and cancels a waiting provider body',async()=>{
  const before=new AbortController();before.abort();let calls=0;
  const provider=claude(async()=>{calls++;return response(start+end());});
  await assert.rejects(collect(provider,'question',before.signal));assert.equal(calls,0);
  const controller=new AbortController();let ready!:()=>void;
  const started=new Promise<void>(resolve=>{ready=resolve;});let upstreamAborted=false;
  const waiting=claude(async(_url,init)=>new Response(new ReadableStream({start(output){
    output.enqueue(new TextEncoder().encode(start));
    init!.signal!.addEventListener('abort',()=>{upstreamAborted=true;output.error(new Error('cancelled'));},{once:true});ready();
  }}),{headers:{'content-type':'text/event-stream'}}));
  const work=collect(waiting,'question',controller.signal);await started;controller.abort();await assert.rejects(work);
  assert(upstreamAborted);
});
test('Deepgram sends only bounded raw mono PCM with fixed endpoint and explicit format',async()=>{
  let calls=0;
  const provider=deepgram(async(url,init)=>{
    calls++;const target=new URL(String(url));assert.equal(target.origin,'https://api.deepgram.com');assert.equal(target.pathname,'/v1/listen');
    assert.equal(target.searchParams.get('encoding'),'linear16');assert.equal(target.searchParams.get('sample_rate'),'16000');
    assert.equal(target.searchParams.get('channels'),'1');assert.equal(target.searchParams.get('mip_opt_out'),'true');
    assert.equal(new Headers(init?.headers).get('authorization'),'Token '+key);assert.equal(init?.redirect,'error');
    assert.equal((init?.body as Uint8Array).byteLength,32000);return transcript('recognized fixture');
  });
  assert.equal(await provider.transcribe(Buffer.alloc(32000),'them',signal()),'recognized fixture');assert.equal(calls,1);
});
test('Deepgram preserves silence and rejects malformed/oversized results or input',async()=>{
  assert.equal(await deepgram(async()=>transcript('')).transcribe(Buffer.alloc(32000),'me',signal()),'');
  for(const value of [42,'x'.repeat(2001)])await assert.rejects(deepgram(async()=>transcript(value)).transcribe(Buffer.alloc(32000),'me',signal()));
  await assert.rejects(deepgram(async()=>new Response('{}',{headers:{'content-type':'application/json'}})).transcribe(Buffer.alloc(32000),'me',signal()));
  let calls=0;const provider=deepgram(async()=>{calls++;return transcript('fixture');});
  for(const size of [0,3,32002])await assert.rejects(provider.transcribe(Buffer.alloc(size),'me',signal()));
  assert.equal(calls,0);
});
test('transcription failures do not expose upstream keys or retry failed requests',async()=>{
  let calls=0;
  const provider=deepgram(async()=>{calls++;throw new Error('private provider key');});
  await assert.rejects(provider.transcribe(Buffer.alloc(32000),'me',signal()),error=>!String(error).includes('private provider key'));
  assert.equal(calls,1);
});
