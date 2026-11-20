import assert from 'node:assert/strict';
import {randomUUID} from 'node:crypto';

const port=Number(process.env.PORT ?? '8787');
if(!Number.isInteger(port)||port<1024||port>65535)throw new Error('Invalid local port.');
const base=`http://127.0.0.1:${port}`,prefix=randomUUID();
let id:string|undefined;
async function request(path:string,operation?:string,version?:number){
  const response=await fetch(base+path,{method:operation?'POST':'GET',redirect:'error',signal:AbortSignal.timeout(5000),
    headers:{authorization:'Bearer local-alice',...(operation?{'idempotency-key':prefix+'-'+operation}:{}),
      ...(version===undefined?{}:{'x-session-version':String(version)})}});
  assert.equal(response.status,200);return response.json();
}
async function chunk(channel:string,version:number){
  return fetch(`${base}/v1/sessions/${id}/audio/${channel}`,{method:'POST',redirect:'error',signal:AbortSignal.timeout(5000),
    headers:{authorization:'Bearer local-alice','idempotency-key':prefix+'-'+channel,'x-session-version':String(version),
      'content-type':'application/octet-stream','x-audio-format':'pcm_s16le_16000_mono','x-audio-sequence':'0'},
    body:Buffer.alloc(3200)}); // 100ms generated silence; never capture a device.
}
try{
  const health=await request('/health');assert.equal(health.mode,'local-ledger');assert.equal(health.billing_enabled,false);
  const prepared=await request('/v1/sessions','prepare');id=prepared.session.id;
  const active=await request(`/v1/sessions/${id}/activate`,'activate',prepared.session.command_version);
  const responses=await Promise.all([chunk('me',active.session.command_version),chunk('them',active.session.command_version)]);
  for(const [index,response] of responses.entries()){
    assert.equal(response.status,200);const result=await response.json();
    assert.equal(result.simulated,true);assert.equal(result.channel,index===0?'me':'them');assert.equal(result.final,true);
  }
  assert.equal((await chunk('me',active.session.command_version)).status,409);
  const state=await request(`/v1/sessions/${id}/audio`);
  assert(state.channels.every((channel:{next_sequence:number;running:boolean})=>channel.next_sequence===1&&!channel.running));
  await request(`/v1/sessions/${id}/pause`,'pause',active.session.command_version);
  assert.equal((await chunk('them',active.session.command_version)).status,409);
  const stopped=await request(`/v1/sessions/${id}/stop`,'stop');assert.equal(stopped.session.state,'stopped');
  assert.equal(stopped.wallet.reserved_seconds,0);
  console.log(`Audio relay smoke passed: dual generated-silence channels, duplicate rejection, recovery, pause cutoff and settlement (${stopped.session.charged_seconds}s test time). No capture or provider calls.`);
}catch{
  console.error('Audio fixture smoke failed. Use migrated local-ledger with sample credits and no other open session.');process.exitCode=1;
}finally{
  if(id){try{await request(`/v1/sessions/${id}/stop`,'cleanup');}catch{console.error('Local fixture stop unconfirmed; active lease is bounded.');}}
}
