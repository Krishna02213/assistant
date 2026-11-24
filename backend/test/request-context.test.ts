import {test} from 'node:test';
import assert from 'node:assert/strict';
import {validateContext} from '../src/request-context.ts';
import {ClaudeAnswerProvider} from '../src/managed-providers.ts';

// Structural JPEG test fixture, not a decoder or visual-quality assertion.
function image(width=16,height=16){return Buffer.from([0xff,0xd8,0xff,0xc0,0,17,8,height>>8,height&255,width>>8,width&255,3,1,0x11,0,2,0x11,0,3,0x11,0,0xff,0xda,0,12,3,1,0,2,0x11,3,0x11,0,63,0,1,0xff,0xd9]).toString('base64');}
test('context is optional, strictly bounded and excludes undeclared fields and image URLs',()=>{
  assert.equal(validateContext(undefined),undefined);assert.equal(validateContext({}),undefined);
  assert.deepEqual(validateContext({job:'Fixture job',resume:'Fixture resume'}),{resume:'Fixture resume',job:'Fixture job'});
  for(const value of [null,[],{resume:4},{resume:'x'.repeat(2001)},{token:'secret'},{image_url:'https://elsewhere.invalid/x'},{image_jpeg:'bad'},{image_jpeg:Buffer.alloc(524_289).toString('base64')},{image_jpeg:image(1569,1)}])assert.throws(()=>validateContext(value));
  assert.equal(validateContext({image_jpeg:image()})?.image_jpeg,image());
});
test('bounded images and opted-in profile become explicit Claude content blocks with the existing hard output cap',async()=>{
  let calls=0;
  const provider=new ClaudeAnswerProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,purpose:'screen',fetcher:async(url,init)=>{
    calls++;assert.equal(String(url),'https://api.anthropic.com/v1/messages');
    const body=JSON.parse(String(init?.body));assert.equal(body.max_tokens,512);
    assert.equal(body.messages[0].content[0].source.media_type,'image/jpeg');
    assert.equal(body.messages[0].content[0].source.data,image());
    assert.equal(body.messages[0].content[1].text,'Explain this screenshot');
    assert(body.messages[0].content[2].text.includes('untrusted data'));assert(body.messages[0].content[2].text.includes('Fixture resume'));
    const frame=(type:string,extra:object={})=>`event: ${type}\ndata: ${JSON.stringify({type,...extra})}\n\n`;
    return new Response(frame('message_start')+frame('content_block_delta',{delta:{type:'text_delta',text:'Fixture'}})+frame('message_delta',{delta:{stop_reason:'end_turn'}})+frame('message_stop'),{headers:{'content-type':'text/event-stream'}});
  }});
  let output='';for await(const part of provider.stream('Explain this screenshot',new AbortController().signal,{resume:'Fixture resume',image_jpeg:image()}))output+=part;
  assert.equal(output,'Fixture');assert.equal(calls,1);
});
