import {test} from 'node:test';
import assert from 'node:assert/strict';
import {createHmac} from 'node:crypto';
import {RazorpayTestGateway,razorpayConfiguration,verifyRazorpayEvent,checkoutURL} from '../src/razorpay.ts';
import type {CheckoutRecord} from '../src/razorpay.ts';
import {createLocalServer} from '../src/app.ts';
import {createFakeDependencies} from '../src/fakes.ts';
import type {PostgresSubscriptions} from '../src/subscriptions.ts';

const secret='fixture-webhook-secret';
const order:CheckoutRecord={id:'11111111-1111-4111-8111-111111111111',user_id:'fixture',operation_key:'fixture-key',
  plan_id:'plan_fixture',amount:12345,currency:'INR',included_seconds:600,total_count:12,
  state:'creating',provider_subscription:null,checkout_url:null};
function gateway(fetcher:typeof fetch,authorized=true){return new RazorpayTestGateway({keyID:'rzp_test_fixture1234',secret:'fixture-secret',authorized,fetcher});}

test('Razorpay test configuration defaults off and rejects live keys, sample auth modes and incomplete commercial values',()=>{
  assert.equal(razorpayConfiguration({},'local-supabase'),undefined);
  assert.throws(()=>new RazorpayTestGateway({keyID:'rzp_live_fixture1234',secret:'fixture-secret'}));
  assert.throws(()=>createLocalServer({...createFakeDependencies(),subscriptions:{} as PostgresSubscriptions}),/verified auth/);
  const env={ASSISTANT_RAZORPAY_TEST_ENABLED:'true',ASSISTANT_ALLOW_RAZORPAY_TEST_CALLS:'true',
    RAZORPAY_TEST_KEY_ID:'rzp_test_fixture1234',RAZORPAY_TEST_KEY_SECRET:'fixture-secret',
    RAZORPAY_TEST_WEBHOOK_SECRET:secret,RAZORPAY_TEST_ACCOUNT_ID:'acc_fixture',
    ASSISTANT_SUBSCRIPTION_PLAN_ID:'plan_fixture',ASSISTANT_SUBSCRIPTION_AMOUNT:'12345',ASSISTANT_SUBSCRIPTION_CURRENCY:'INR',
    ASSISTANT_SUBSCRIPTION_SECONDS:'600',ASSISTANT_SUBSCRIPTION_CYCLES:'12',ASSISTANT_SUBSCRIPTION_ROLLOVER:'accumulate'};
  for(const mode of ['local-ledger','local-fake'])assert.throws(()=>razorpayConfiguration(env,mode));
  for(const field of Object.keys(env))assert.throws(()=>razorpayConfiguration({...env,[field]:''},'local-supabase'));
  assert.equal(razorpayConfiguration(env,'local-supabase')?.plan.included_seconds,600); // Construction only.
});
test('Razorpay gateway refuses network without authorization and never creates a mismatched plan',async()=>{
  let calls=0;const fetcher:typeof fetch=async()=>{calls++;return Response.json({id:'plan_fixture',period:'monthly',interval:1,item:{amount:999,currency:'INR'}});};
  await assert.rejects(gateway(fetcher,false).create(order),/payment_calls_disabled|payment_provider_unavailable/);assert.equal(calls,0);
  await assert.rejects(gateway(fetcher).create(order),/payment_plan_mismatch/);assert.equal(calls,1);
});
test('Razorpay creates one server-owned subscription with no add-ons, trials, arbitrary price or customer notification',async()=>{
  const paths:string[]=[];
  const result=await gateway(async(url,init)=>{
    paths.push(String(url));assert.equal(init?.redirect,'error');
    assert.equal(new Headers(init?.headers).get('authorization'),'Basic '+Buffer.from('rzp_test_fixture1234:fixture-secret').toString('base64'));
    if(paths.length===1)return Response.json({id:order.plan_id,period:'monthly',interval:1,item:{amount:order.amount,currency:order.currency}});
    const body=JSON.parse(String(init?.body));assert.deepEqual(body,{plan_id:order.plan_id,total_count:12,quantity:1,customer_notify:false,notes:{assistant_checkout_id:order.id}});
    return Response.json({id:'sub_fixture',plan_id:order.plan_id,quantity:1,total_count:12,status:'created',notes:body.notes,short_url:'https://rzp.io/rzp/fixture'});
  }).create(order);
  assert.deepEqual(paths,['https://api.razorpay.com/v1/plans/plan_fixture','https://api.razorpay.com/v1/subscriptions']);
  assert.deepEqual(result,{id:'sub_fixture',url:'https://rzp.io/rzp/fixture'});
});
test('Razorpay charge verification retrieves fixed subscription/payment/invoice resources without trusting browser callbacks',async()=>{
  const paths:string[]=[];
  const result=await gateway(async(url)=>{
    paths.push(String(url));
    if(String(url).includes('/payments/'))return Response.json({id:'pay_fixture',invoice_id:'inv_fixture'});
    return Response.json({id:String(url).split('/').at(-1)});
  }).charge('sub_fixture','pay_fixture');
  assert.equal(result.invoice.id,'inv_fixture');
  assert.deepEqual(paths.sort(),['https://api.razorpay.com/v1/subscriptions/sub_fixture','https://api.razorpay.com/v1/payments/pay_fixture','https://api.razorpay.com/v1/invoices/inv_fixture'].sort());
});

test('payment management uses fixed recovery/cancel/refund endpoints and validates request ownership metadata',async()=>{
  const calls:string[]=[];
  const adapter=gateway(async(url,init)=>{
    const path=String(url);calls.push(path);assert.equal(init?.redirect,'error');
    if(path.endsWith('/cancel')){assert.deepEqual(JSON.parse(String(init?.body)),{cancel_at_cycle_end:false});return Response.json({id:'sub_fixture',status:'cancelled'});}
    if(path.endsWith('/refund')){const body=JSON.parse(String(init?.body));assert.equal(body.amount,12345);assert.equal(body.notes.assistant_refund_id,order.id);return Response.json({id:'rfnd_fixture'});}
    if(path.includes('/refunds?'))return Response.json({items:[{id:'rfnd_fixture',receipt:order.id,notes:{assistant_refund_id:order.id}}]});
    return Response.json({items:[{id:'sub_fixture',notes:{assistant_checkout_id:order.id}}]});
  });
  assert.equal((await adapter.recover(order))?.id,'sub_fixture');await adapter.cancel('sub_fixture');
  await adapter.refund('pay_fixture',12345,order.id);assert.equal((await adapter.refundStatus('pay_fixture',order.id))?.id,'rfnd_fixture');
  assert(calls.every(value=>value.startsWith('https://api.razorpay.com/v1/')));
});
test('Razorpay adapter bounds responses and sanitizes errors without retrying a create request',async()=>{
  for(const mode of ['failure','oversized','malformed']){
    let calls=0;
    const adapter=gateway(async()=>{calls++;
      if(mode==='failure')throw new Error('private-provider-secret');
      return new Response(mode==='oversized'?'x'.repeat(65_537):'{',{headers:{'content-type':'application/json'}});
    });
    await assert.rejects(adapter.create(order),error=>error instanceof Error&&error.message==='payment_provider_unavailable');
    assert.equal(calls,1);
  }
});
test('subscription checkout links cannot redirect to another host, insecure origin or arbitrary path',()=>{
  for(const value of ['https://rzp.io.evil.test/rzp/x','http://rzp.io/rzp/x','https://u:p@rzp.io/rzp/x','https://rzp.io/rzp/x?redirect=evil','https://rzp.io/i/x','https://rzp.io:999/rzp/x'])assert.throws(()=>checkoutURL(value));
  assert.equal(checkoutURL('https://rzp.io/rzp/Fixture123'),'https://rzp.io/rzp/Fixture123');
});
test('webhook signatures cover exact raw bytes and merchant account; stale retries remain deduplicatable',()=>{
  const value={entity:'event',account_id:'acc_fixture',event:'subscription.charged',created_at:1,payload:{}};
  const raw=Buffer.from(JSON.stringify(value));const signature=createHmac('sha256',secret).update(raw).digest('hex');
  assert.equal(verifyRazorpayEvent(raw,signature,'event_fixture',secret,'acc_fixture').type,'subscription.charged');
  for(const args of [
    [Buffer.concat([raw,Buffer.from(' ')]),signature,'event_fixture',secret,'acc_fixture'],
    [raw,'0'.repeat(64),'event_fixture',secret,'acc_fixture'],[raw,signature,'event_fixture',secret,'acc_other'],
    [raw,signature,'bad event',secret,'acc_fixture'],[raw,signature,'event_fixture','wrong-secret','acc_fixture'],
  ] as const)assert.throws(()=>verifyRazorpayEvent(args[0],args[1],args[2],args[3],args[4]));
  const future=Buffer.from(JSON.stringify({...value,created_at:Math.floor(Date.now()/1000)+3600}));
  assert.throws(()=>verifyRazorpayEvent(future,createHmac('sha256',secret).update(future).digest('hex'),'event_future',secret,'acc_fixture'));
});
