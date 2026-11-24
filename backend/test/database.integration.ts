import { test } from 'node:test';
import type { TestContext } from 'node:test';
import assert from 'node:assert/strict';
import { randomUUID, createHmac } from 'node:crypto';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { createLocalPool, localDatabaseURL, PostgresAccounts } from '../src/database.ts';
import { migrate } from '../src/migrations.ts';
import { createLocalServer } from '../src/app.ts';
import { provider, token, subject, sessionId } from './auth-fixture.ts';
import { PostgresBilling } from '../src/billing.ts';
import { createFakeDependencies } from '../src/fakes.ts';
import { FakeAnswerProvider } from '../src/fakes.ts';
import { PostgresAnswerRequests } from '../src/answer-requests.ts';
import type { AnswerProvider } from '../src/contracts.ts';
import { setTimeout } from 'node:timers/promises';
import { FakeActionProvider, actionPurposes } from '../src/ai-actions.ts';
import type { ActionProvider } from '../src/ai-actions.ts';
import { FakeAudioProvider, PostgresAudioRelay } from '../src/audio-relay.ts';
import type { AudioProvider } from '../src/audio-relay.ts';
import { ClaudeAnswerProvider, ClaudeActionProvider, DeepgramAudioProvider } from '../src/managed-providers.ts';
import { PostgresSubscriptions } from '../src/subscriptions.ts';
import type { CheckoutRecord } from '../src/razorpay.ts';

const migrationNames = ['001_accounts_wallets.sql','002_auth_sessions.sql','003_credit_sessions.sql',
  '004_wallet_projection_guard.sql','005_session_command_version.sql','006_answer_requests.sql','007_ai_action_purposes.sql','008_audio_requests.sql','009_subscription_payments.sql','010_payment_management.sql'];

async function subscriptionFixture(t:TestContext,managed=false){
  const pool=await database(t);await migrate(pool);
  const accounts=new PostgresAccounts(pool),billing=new PostgresBilling(pool);
  const identity=await provider().verify(await token());assert(identity);await accounts.provision(identity);
  let order:CheckoutRecord|undefined,creates=0,lookups=0,failCreate=false,cancels=0,refundCalls=0;
  let refundResult:Record<string,unknown>|null=null,failRefund=false,refundState='processed';
  const secret='fixture-webhook-secret';
  const start=1_700_000_000,period=30*86400;
  const resources=(cycle=0)=>{
    assert(order);
    return {subscription:{entity:'subscription',id:'sub_fixture',plan_id:'plan_fixture',quantity:1,total_count:12,customer_id:'cust_fixture',notes:{assistant_checkout_id:order.id}},
      payment:{entity:'payment',id:'pay_cycle'+cycle,invoice_id:'inv_cycle'+cycle,order_id:'order_cycle'+cycle,customer_id:'cust_fixture',amount:12345,currency:'INR',status:'captured',captured:true,amount_refunded:0,refund_status:null},
      invoice:{entity:'invoice',id:'inv_cycle'+cycle,subscription_id:'sub_fixture',payment_id:'pay_cycle'+cycle,order_id:'order_cycle'+cycle,customer_id:'cust_fixture',status:'paid',amount:12345,amount_paid:12345,amount_due:0,currency:'INR',tax_amount:0,
        billing_start:start+cycle*period,billing_end:start+(cycle+1)*period,line_items:[{type:'plan',quantity:1,amount:12345,currency:'INR'}]}};
  };
  let mutate:(data:ReturnType<typeof resources>)=>void=()=>{};
  const subscriptions=new PostgresSubscriptions(pool,{plan:{plan_id:'plan_fixture',amount:12345,currency:'INR',included_seconds:600,total_count:12},
    webhookSecret:secret,accountID:'acc_fixture',refundsEnabled:true,gateway:{async create(value){creates++;order=value;
      if(failCreate)throw new Error('private-provider-secret');return {id:'sub_fixture',url:'https://rzp.io/rzp/fixture'};},
    async charge(_subscription,payment){lookups++;const result=resources(Number(payment.replace('pay_cycle','')));mutate(result);return result;},
    async recover(){if(!order)return null;return {...resources().subscription,status:cancels?'cancelled':'active',short_url:'https://rzp.io/rzp/fixture'};},
    async cancel(id){cancels++;return {id,status:'cancelled'};},
    async refund(payment,amount,id){refundCalls++;refundResult={id:'rfnd_fixture',entity:'refund',payment_id:payment,amount,currency:'INR',receipt:id,notes:{assistant_refund_id:id},status:refundState};
      if(failRefund)throw new Error('unknown-create');return refundResult;},
    async refundStatus(){return refundResult?{...refundResult,status:refundState}:null;}}});
  const inputs:unknown[]=[];
  const fetcher:typeof fetch=async(_url,init)=>{
    inputs.push(JSON.parse(String(init?.body)));
    const event=(type:string,extra:object={})=>`event: ${type}\ndata: ${JSON.stringify({type,...extra})}\n\n`;
    return new Response(event('message_start')+event('content_block_delta',{delta:{type:'text_delta',text:'## Short\n- Workflow fixture answer'}})+
      event('message_delta',{delta:{stop_reason:'end_turn'}})+event('message_stop'),{headers:{'content-type':'text/event-stream'}});
  };
  const managedDeps=managed?{providerMode:'managed' as const,
    answers:new ClaudeAnswerProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher}),
    actions:new ClaudeActionProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher}),
    answerRequests:new PostgresAnswerRequests(pool,billing),audioRelay:new PostgresAudioRelay(pool,billing),
    audioProvider:new DeepgramAudioProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher:async(_url,init)=>{
      const bytes=init?.body as Uint8Array;
      return Response.json({results:{channels:[{alternatives:[{transcript:bytes[0]===1?'How does a cache work?':''}]}]}});
    }})}:{};
  const server=createLocalServer({identity:provider(),accounts,auth:accounts,billing,subscriptions,now:Date.now,
    answers:{async *stream(){throw new Error('must never call AI');}},...managedDeps});
  await new Promise<void>(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>new Promise<void>(resolve=>{server.close(()=>resolve());server.closeAllConnections();}));
  const address=server.address();assert(address&&typeof address!=='string');
  const jwt=await token();
  const request=(path:string,options:RequestInit={})=>fetch(`http://127.0.0.1:${address.port}${path}`,{
    ...options,headers:{authorization:'Bearer '+jwt,...options.headers}});
  const checkout=(key='subscription-checkout')=>request('/v1/subscription/checkout',{method:'POST',headers:{'idempotency-key':key}});
  const event=(cycle=0,type='subscription.charged',id='event_'+randomUUID())=>{
    const raw=Buffer.from(JSON.stringify({entity:'event',account_id:'acc_fixture',event:type,created_at:Math.floor(Date.now()/1000),payload:{
      subscription:{entity:{id:'sub_fixture'}},payment:{entity:{id:'pay_cycle'+cycle}}}}));
    return {raw,id,signature:createHmac('sha256',secret).update(raw).digest('hex')};
  };
  const webhook=(value:ReturnType<typeof event>)=>request('/v1/payments/webhook',{method:'POST',headers:{'content-type':'application/json',
    'x-razorpay-event-id':value.id,'x-razorpay-signature':value.signature,authorization:''},body:value.raw});
  return {pool,billing,accounts,subscriptions,request,checkout,event,webhook,jwt,inputs,base:`http://127.0.0.1:${address.port}`,creates:()=>creates,lookups:()=>lookups,
    failCreate:()=>{failCreate=true;},mutate:(value:typeof mutate)=>{mutate=value;},cancels:()=>cancels,refundCalls:()=>refundCalls,
    failRefund:()=>{failRefund=true;},refundState:(value:string)=>{refundState=value;}};
}

test('Day 2 compiled Mac journey joins signed checkout, credit grant, dual audio, automatic/profile/image answers and revoked logout',async t=>{
  if(!process.env.ASSISTANT_NATIVE_SMOKE_BINARY){t.skip('Build and provide ASSISTANT_NATIVE_SMOKE_BINARY for the native journey.');return;}
  const f=await subscriptionFixture(t,true);
  const child=promisify(execFile)(process.env.ASSISTANT_NATIVE_SMOKE_BINARY,['--workflow-smoke'],{
    timeout:15_000,maxBuffer:16_384,env:{PATH:process.env.PATH,ASSISTANT_MANAGED_FIXTURE:'true',
      ASSISTANT_MANAGED_FIXTURE_TOKEN:f.jwt,ASSISTANT_PREVIEW_BACKEND_URL:f.base},
  }).then(result=>({result,error:undefined}),error=>({result:undefined,error}));
  for(let attempt=0;attempt<250;attempt++){
    if((await f.pool.query('SELECT 1 FROM assistant.subscription_checkouts WHERE provider_subscription IS NOT NULL')).rowCount)break;
    await setTimeout(20);
  }
  const grant=await f.webhook(f.event());assert.equal(grant.status,200);
  const outcome=await child;
  if(outcome.error)throw outcome.error;
  assert.match(outcome.result!.stdout,/Day 2 native HTTP journey passed/);t.diagnostic(outcome.result!.stdout.trim());
  assert.equal(f.creates(),1);assert.equal(f.cancels(),1);assert.equal(await f.billing.current(subject),null);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_invoices')).rowCount,1);
  assert.equal((await f.pool.query('SELECT * FROM assistant.revoked_auth_sessions')).rowCount,1);
  assert.equal(f.inputs.length,2);
  const wire=JSON.stringify(f.inputs);assert(wire.includes('Workflow fixture resume'));assert(wire.includes('image/jpeg'));
  const metadata=JSON.stringify((await f.pool.query('SELECT * FROM assistant.answer_requests')).rows);
  assert(!metadata.includes('Workflow fixture resume'));assert(!metadata.includes('image_jpeg'));assert(!metadata.includes('base64'));
  await assertLedger(f.pool,subject);
});

test('payment recovery discovers a lost checkout without creating again, and cancellation is durable and scoped',async t=>{
  const f=await subscriptionFixture(t);f.failCreate();assert.equal((await f.checkout()).status,503);
  const recovered=await f.request('/v1/subscription/recover',{method:'POST'});assert.equal(recovered.status,200);
  assert.equal((await recovered.json()).checkout.url,'https://rzp.io/rzp/fixture');assert.equal(f.creates(),1);
  const cancel=()=>f.request('/v1/subscription/cancel',{method:'POST'});
  for(const response of await Promise.all([cancel(),cancel()]))assert.equal(response.status,200);
  assert.equal(f.cancels(),1);assert.equal((await f.subscriptions.current(subject)).management.cancel_state,'confirmed');
  await assert.rejects(f.subscriptions.cancel('other-account'),/account_disabled/);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
});

test('full unused test refund removes invoice minutes once, never changes reserved time and cannot be replayed',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();await f.webhook(f.event());
  const refund=()=>f.request('/v1/subscription/refund/inv_cycle0',{method:'POST'});
  for(const response of await Promise.all([refund(),refund()]))assert.equal(response.status,200);
  assert.equal(f.refundCalls(),1);assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.subscriptions.current(subject)).management.invoices[0].refund_state,'processed');
  assert.equal((await refund()).status,200);assert.equal(f.refundCalls(),1);
  await assertLedger(f.pool,subject);
});

test('uncertain refund keeps minutes removed; explicit recovery settles success or reverses a definitive failure once',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();await f.webhook(f.event());f.failRefund();
  const response=await f.request('/v1/subscription/refund/inv_cycle0',{method:'POST'});assert.equal(response.status,503);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.request('/v1/subscription/refund/inv_cycle0',{method:'POST'})).status,200);assert.equal(f.refundCalls(),1);
  f.refundState('failed');
  for(let i=0;i<2;i++)assert.equal((await f.request('/v1/subscription/recover',{method:'POST'})).status,200);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,600);assert.equal(f.refundCalls(),1);
  assert.equal((await f.pool.query("SELECT * FROM assistant.credit_ledger WHERE kind='refund_reversal'")).rowCount,1);
  await assertLedger(f.pool,subject);
});

test('refund requires ownership, the full unused allowance and no preparing/active/paused session',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();await f.webhook(f.event());
  assert.equal((await f.request('/v1/subscription/refund/inv_other',{method:'POST'})).status,404);
  const prepared=await f.billing.prepare(subject,'refund-prepare',sessionId);
  assert.equal((await f.request('/v1/subscription/refund/inv_cycle0',{method:'POST'})).status,409);
  await f.billing.act(subject,prepared.session.id,'stop','refund-stop',sessionId);
  await f.pool.query(`INSERT INTO assistant.credit_ledger(user_id,kind,available_delta,reserved_delta,reference) VALUES($1,'refund',-1,0,'refund-fixture-spent')`,[subject]);
  assert.equal((await f.request('/v1/subscription/refund/inv_cycle0',{method:'POST'})).status,409);assert.equal(f.refundCalls(),0);
  await assertLedger(f.pool,subject);
});

test('subscription checkout requires signed ownership, server prices and a stable key; creation alone grants nothing',async t=>{
  const f=await subscriptionFixture(t);
  const denied=await f.request('/v1/subscription/checkout',{method:'POST',headers:{authorization:'Bearer local-alice','idempotency-key':'subscription-checkout'}});
  assert.equal(denied.status,401);
  assert.equal((await f.request('/v1/subscription/checkout',{method:'POST',headers:{'idempotency-key':'subscription-checkout','content-type':'application/json'},body:'{"amount":1,"included_seconds":999999}'})).status,400);
  assert.equal(f.creates(),0);
  const first=await f.checkout();assert.equal(first.status,200);const value=await first.json();
  assert.equal(value.test_mode,true);assert.equal(value.plan.amount,12345);assert.equal(value.plan.included_seconds,600);
  assert.equal(value.checkout.url,'https://rzp.io/rzp/fixture');assert.equal(value.checkout.state,'checkout_open');
  assert.equal((await f.checkout()).status,200);assert.equal(f.creates(),1);
  assert.equal((await f.checkout('different-checkout')).status,409);assert.equal(f.creates(),1);
  assert.equal((await f.subscriptions.current('other-account')).checkout,null);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  if(process.env.ASSISTANT_NATIVE_SMOKE_BINARY){
    const result=await promisify(execFile)(process.env.ASSISTANT_NATIVE_SMOKE_BINARY,['--subscription-smoke'],{
      timeout:15_000,maxBuffer:16_384,env:{PATH:process.env.PATH,ASSISTANT_MANAGED_FIXTURE:'true',
        ASSISTANT_MANAGED_FIXTURE_TOKEN:f.jwt,ASSISTANT_PREVIEW_BACKEND_URL:f.base},
    });
    assert.match(result.stdout,/Native subscription HTTP smoke passed/);assert.equal(f.creates(),1);
    t.diagnostic(result.stdout.trim());
  }
  await assertLedger(f.pool,subject);
});

test('subscription authorization/failure/cancellation events and forged notifications grant no minutes',async t=>{
  const f=await subscriptionFixture(t);assert.equal((await f.checkout()).status,200);
  const invalid=f.event();invalid.signature='0'.repeat(64);
  assert.equal((await f.webhook(invalid)).status,400);
  for(const type of ['subscription.authenticated','subscription.activated','subscription.pending','subscription.halted','subscription.cancelled','payment.failed']){
    assert.equal((await f.webhook(f.event(0,type))).status,200);
  }
  assert.equal(f.lookups(),0);assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_invoices')).rowCount,0);
});

test('concurrent checkout requests create at most one provider subscription and revoked accounts cannot start checkout',async t=>{
  const f=await subscriptionFixture(t);
  const responses=await Promise.all([f.checkout(),f.checkout(),f.checkout('other-checkout-key')]);
  assert(responses.some(value=>value.status===200));
  assert(responses.every(value=>[200,409].includes(value.status)));assert.equal(f.creates(),1);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_checkouts')).rowCount,1);
  await f.accounts.revokeSession(subject,sessionId);
  assert.equal((await f.checkout()).status,401);assert.equal(f.creates(),1);
  await assert.rejects(f.subscriptions.checkout(subject,'direct-revoked-key',sessionId),/session_revoked/);
});

test('a paid renewal and stopping an active meter serialize without losing granted or reserved seconds',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();
  await f.billing.grantIncludedSeconds(subject,'active-meter-fixture',60);
  const prepared=await f.billing.prepare(subject,'payment-meter-prepare',sessionId);
  const active=await f.billing.act(subject,prepared.session.id,'activate','payment-meter-activate',sessionId);
  const [response,stopped]=await Promise.all([f.webhook(f.event()),f.billing.act(subject,active.session.id,'stop','payment-meter-stop',sessionId)]);
  assert.equal(response.status,200);
  const wallet=await f.accounts.getWallet(subject);assert(wallet);
  assert.equal(wallet.available_seconds,660-stopped.session.charged_seconds);assert.equal(wallet.reserved_seconds,0);
  await assertLedger(f.pool,subject);
});

test('concurrent duplicate events and different event IDs for the same invoice grant exactly once',async t=>{
  const f=await subscriptionFixture(t);assert.equal((await f.checkout()).status,200);
  const event=f.event();
  const results=await Promise.all([f.webhook(event),f.webhook(event),f.webhook(f.event())]);
  for(const response of results)assert.equal(response.status,200);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,600);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_invoices')).rowCount,1);
  assert.equal((await f.pool.query("SELECT * FROM assistant.credit_ledger WHERE kind='grant'")).rowCount,1);
  const conflict={...event,raw:Buffer.concat([event.raw,Buffer.from(' ')])};
  conflict.signature=createHmac('sha256','fixture-webhook-secret').update(conflict.raw).digest('hex');
  assert.equal((await f.webhook(conflict)).status,409);
  await assertLedger(f.pool,subject);
});

test('paid renewals grant once per nonoverlapping invoice period even when notifications arrive out of order',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();
  for(const cycle of [2,0,1])assert.equal((await f.webhook(f.event(cycle))).status,200);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,1800);
  f.mutate(value=>{value.invoice.billing_start-=86400;});
  assert.equal((await f.webhook(f.event(3))).status,409);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,1800);
  await assertLedger(f.pool,subject);
});

test('charge verification rejects wrong amount/currency/customer/plan, refunds, unpaid invoices and authorization-only payments',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();
  const mutations:Array<Parameters<typeof f.mutate>[0]>=[
    value=>{value.payment.amount=1;},value=>{value.invoice.amount_paid=1;},value=>{value.invoice.currency='USD';},
    value=>{value.subscription.plan_id='plan_other';},value=>{value.subscription.customer_id='cust_other';},
    value=>{value.payment.amount_refunded=1;},value=>{value.payment.status='authorized';value.payment.captured=false;},
    value=>{value.invoice.status='issued';},value=>{value.invoice.subscription_id='sub_other';},
    value=>{value.invoice.payment_id='pay_other';},value=>{value.invoice.line_items[0].type='addon';},
    value=>{value.invoice.billing_end=value.invoice.billing_start;},value=>{value.invoice.line_items[0].quantity=2;},
    value=>{value.subscription.notes.assistant_checkout_id='11111111-1111-4111-8111-111111111111';},
  ];
  for(const mutate of mutations){f.mutate(mutate);assert.equal((await f.webhook(f.event())).status,422);}
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.pool.query('SELECT * FROM assistant.payment_events')).rowCount,0);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_invoices')).rowCount,0);
});

test('invoice admission, minute grant and webhook receipt roll back together and recover on redelivery',async t=>{
  const f=await subscriptionFixture(t);await f.checkout();
  await f.pool.query(`CREATE FUNCTION assistant.fail_payment_fixture() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'fixture failure'; END $$;
    CREATE TRIGGER fail_payment_fixture BEFORE INSERT ON assistant.payment_events FOR EACH ROW EXECUTE FUNCTION assistant.fail_payment_fixture()`);
  const event=f.event();assert.equal((await f.webhook(event)).status,500);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.pool.query('SELECT * FROM assistant.subscription_invoices')).rowCount,0);
  assert.equal((await f.pool.query('SELECT * FROM assistant.payment_events')).rowCount,0);
  await f.pool.query('DROP TRIGGER fail_payment_fixture ON assistant.payment_events');
  assert.equal((await f.webhook(event)).status,200);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,600);
  await assertLedger(f.pool,subject);
});

test('uncertain Razorpay create cannot be blindly retried, but a verified charge can recover its durable checkout',async t=>{
  const f=await subscriptionFixture(t);f.failCreate();
  const first=await f.checkout();assert.equal(first.status,503);assert(!JSON.stringify(await first.json()).includes('private-provider-secret'));
  assert.equal((await f.checkout()).status,409);assert.equal((await f.checkout('different-checkout')).status,409);
  assert.equal(f.creates(),1);assert.equal((await f.accounts.getWallet(subject))?.available_seconds,0);
  assert.equal((await f.webhook(f.event())).status,200);
  assert.equal((await f.accounts.getWallet(subject))?.available_seconds,600);
  assert.equal((await f.subscriptions.current(subject)).checkout?.state,'credited');
  await assertLedger(f.pool,subject);
});

// Each test gets its own generated DB. Never truncate the development database.
async function database(t: TestContext) {
  const base = localDatabaseURL();
  const admin = createLocalPool(base);
  const name = `assistant_test_${randomUUID().replaceAll('-', '')}`;
  let pool: ReturnType<typeof createLocalPool> | undefined;
  t.after(async () => {
    await pool?.end();
    try { await admin.query(`DROP DATABASE IF EXISTS "${name}"`); }
    finally { await admin.end(); }
  });
  await admin.query(`CREATE DATABASE "${name}"`);
  const url = new URL(base);
  url.pathname = '/' + name;
  pool = createLocalPool(url.toString());
  return pool;
}

test('fresh migrations apply once, remain stable, and serialize concurrent runners', async t => {
  const pool = await database(t);
  const results = await Promise.all([migrate(pool), migrate(pool)]);
  assert.equal(results.flat().length, migrationNames.length);
  assert.deepEqual(await migrate(pool), []);
  const history = await pool.query('SELECT name FROM assistant_meta.migrations ORDER BY name');
  assert.deepEqual(history.rows, migrationNames.map(name => ({ name })));
});

test('account and wallet storage persists across pools and scopes lookups to subject', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query(`INSERT INTO assistant.accounts(user_id, email) VALUES
    ('alice', 'alice@example.invalid'), ('bob', 'bob@example.invalid')`);
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice'), ('bob')");
  const repository = new PostgresAccounts(pool);
  assert.equal((await repository.getAccount('alice'))?.email, 'alice@example.invalid');
  assert.deepEqual(await repository.getWallet('bob'), { available_seconds: 0, reserved_seconds: 0 });
  assert.equal(await repository.getAccount("alice' OR '1'='1"), null);
  assert.equal(await repository.getWallet('missing'), null);
  const connection = pool.options.connectionString;
  assert.equal(typeof connection, 'string');
  const reopened = createLocalPool(connection);
  try { assert.equal((await new PostgresAccounts(reopened).getAccount('alice'))?.id, 'alice'); }
  finally { await reopened.end(); }
});

test('schema rejects invalid balances, roles, duplicate wallets and orphan records', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query("INSERT INTO assistant.accounts(user_id,email) VALUES ('alice','alice@example.invalid')");
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice')");
  for (const sql of [
    "UPDATE assistant.wallets SET available_seconds = -1 WHERE user_id='alice'",
    "UPDATE assistant.wallets SET reserved_seconds = -1 WHERE user_id='alice'",
    "UPDATE assistant.accounts SET role='owner' WHERE user_id='alice'",
    "INSERT INTO assistant.wallets(user_id) VALUES ('alice')",
    "INSERT INTO assistant.wallets(user_id) VALUES ('missing')",
    "DELETE FROM assistant.accounts WHERE user_id='alice'",
  ]) { await assert.rejects(pool.query(sql)); }
  const protectedTables = await pool.query(`SELECT relname, relrowsecurity FROM pg_class
    WHERE relnamespace = 'assistant'::regnamespace ORDER BY relname`);
  for (const row of protectedTables.rows.filter(row => ['accounts', 'wallets'].includes(row.relname))) {
    assert.equal(row.relrowsecurity, true);
  }
});

test('edited migrations fail and a later failed migration rolls back all its changes', async t => {
  const pool = await database(t);
  await migrate(pool);
  const directory = await mkdtemp(join(tmpdir(), 'assistant-migration-'));
  t.after(() => rm(directory, { recursive: true, force: true }));
  const first = await readFile(new URL('../migrations/001_accounts_wallets.sql', import.meta.url), 'utf8');
  const second = await readFile(new URL('../migrations/002_auth_sessions.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '002_auth_sessions.sql'), second);
  const third = await readFile(new URL('../migrations/003_credit_sessions.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '003_credit_sessions.sql'), third);
  const fourth = await readFile(new URL('../migrations/004_wallet_projection_guard.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '004_wallet_projection_guard.sql'), fourth);
  const fifth = await readFile(new URL('../migrations/005_session_command_version.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '005_session_command_version.sql'), fifth);
  const sixth = await readFile(new URL('../migrations/006_answer_requests.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '006_answer_requests.sql'), sixth);
  const seventh = await readFile(new URL('../migrations/007_ai_action_purposes.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '007_ai_action_purposes.sql'), seventh);
  const eighth = await readFile(new URL('../migrations/008_audio_requests.sql', import.meta.url), 'utf8');
  await writeFile(join(directory, '008_audio_requests.sql'), eighth);
  await writeFile(join(directory, '001_accounts_wallets.sql'), first + '\n-- edited');
  await assert.rejects(migrate(pool, directory), /history differs/);
  await writeFile(join(directory, '001_accounts_wallets.sql'), first);
  await writeFile(join(directory, '009_failure.sql'),
    'CREATE TABLE assistant.must_rollback(id integer); SELECT * FROM assistant.no_such_table;');
  await assert.rejects(migrate(pool, directory));
  assert.equal((await pool.query("SELECT to_regclass('assistant.must_rollback') AS table_name")).rows[0].table_name, null);
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant_meta.migrations')).rows[0].count, migrationNames.length);
  assert.deepEqual(await migrate(pool), []);
});

test('concurrent provisioning creates one account/wallet and preserves balances and admin roles', async t => {
  const pool = await database(t);
  await migrate(pool);
  const repository = new PostgresAccounts(pool);
  const identity = await provider().verify(await token());
  assert(identity);
  await Promise.all(Array.from({ length: 6 }, () => repository.provision(identity)));
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant.accounts')).rows[0].count, 1);
  assert.deepEqual(await repository.getWallet(subject), { available_seconds: 0, reserved_seconds: 0 });
  // Trusted fixture grant, not a customer balance/role mutation API.
  await new PostgresBilling(pool).grantIncludedSeconds(subject, 'fixture-admin-minutes', 120);
  await pool.query("UPDATE assistant.accounts SET role='admin' WHERE user_id=$1", [subject]);
  const account = await repository.provision({ ...identity, email: 'updated@example.invalid' });
  assert.equal(account.email, 'updated@example.invalid');
  assert.equal(account.role, 'admin');
  assert.equal((await repository.getWallet(subject))?.available_seconds, 120);
  await pool.query("UPDATE assistant.accounts SET status='disabled' WHERE user_id=$1", [subject]);
  await assert.rejects(repository.provision(identity), /Account disabled/);
  assert.equal((await repository.getAccount(subject))?.status, 'disabled');
});

test('failed wallet creation rolls back new account provisioning', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query(`CREATE FUNCTION assistant.reject_wallet() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'test wallet failure'; END $$;
    CREATE TRIGGER reject_wallet BEFORE INSERT ON assistant.wallets
    FOR EACH ROW EXECUTE FUNCTION assistant.reject_wallet()`);
  const identity = await provider().verify(await token());
  assert(identity);
  const repository = new PostgresAccounts(pool);
  await assert.rejects(repository.provision(identity));
  assert.equal(await repository.getAccount(subject), null);
  assert.equal(await repository.getWallet(subject), null);
});

test('HTTP bootstrap uses signed identity, then logout blocks the same and refreshed session tokens', async t => {
  const pool = await database(t);
  await migrate(pool);
  const accounts = new PostgresAccounts(pool);
  let meterNow = 1_000_000;
  const billing = new PostgresBilling(pool, () => meterNow);
  const server = createLocalServer({ identity: provider(), accounts, auth: accounts, billing, now: Date.now,
    answers: { async *stream() { throw new Error('must never call an AI'); } } });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise<void>(resolve => {
    server.close(() => resolve()); server.closeAllConnections();
  }));
  const address = server.address();
  assert(address && typeof address !== 'string');
  const jwt = await token({ user_metadata: { role: 'admin' } });
  const request = (path: string, options: RequestInit = {}, accessToken = jwt) =>
    fetch(`http://127.0.0.1:${address.port}${path}`, {
      ...options, headers: { authorization: `Bearer ${accessToken}`, ...options.headers },
    });
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST' }, 'local-alice')).status, 401);
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST', body: '{"role":"admin"}' })).status, 400);
  assert.equal(await accounts.getAccount(subject), null);
  const response = await request('/v1/auth/bootstrap', { method: 'POST' });
  assert.equal(response.status, 200);
  const result = await response.json();
  assert.equal(result.account.id, subject);
  assert.equal(result.account.role, 'customer');
  assert.equal(result.wallet.available_seconds, 0);
  assert.equal((await request('/v1/me')).status, 200);
  assert.equal((await request('/v1/wallet')).status, 200);
  assert.equal((await request('/dev/answers', { method: 'POST' })).status, 404);
  await billing.grantIncludedSeconds(subject, 'signed-user-fixture-invoice', 60);
  const metered = await billing.prepare(subject, 'prepare-signed-user', sessionId);
  await billing.act(subject, metered.session.id, 'activate', 'activate-signed-user', sessionId);
  meterNow += 1200;
  assert.equal((await request('/v1/auth/logout', { method: 'POST' })).status, 200);
  assert.equal((await request('/v1/auth/logout', { method: 'POST' })).status, 200);
  assert.equal((await request('/v1/me')).status, 401);
  assert.equal((await billing.get(subject, metered.session.id)).session.state, 'stopped');
  assert.deepEqual(await accounts.getWallet(subject), { available_seconds: 58, reserved_seconds: 0 });
  await assert.rejects(billing.prepare(subject, 'prepare-after-logout', sessionId), /session_revoked/);
  const refreshed = await token({ jti: 'refreshed-access-token' });
  assert.equal((await request('/v1/auth/bootstrap', { method: 'POST' }, refreshed)).status, 401);
  assert.equal((await request('/v1/me', {}, await token({ session_id: '33333333-3333-4333-8333-333333333333' }))).status, 200);
});

test('revocation and provisioning serialize; a revoked session cannot provision again', async t => {
  const pool = await database(t);
  await migrate(pool);
  const accounts = new PostgresAccounts(pool);
  const identity = await provider().verify(await token());
  assert(identity);
  await accounts.provision(identity);
  const results = await Promise.allSettled([
    accounts.provision(identity), accounts.revokeSession(subject, sessionId),
  ]);
  assert.equal(results[1].status, 'fulfilled');
  assert.equal(await accounts.isSessionRevoked(subject, sessionId), true);
  await assert.rejects(accounts.provision(identity), /revoked/);
  await accounts.revokeSession(subject, sessionId);
  assert.equal((await pool.query('SELECT count(*)::integer AS count FROM assistant.revoked_auth_sessions')).rows[0].count, 1);
});

test('unprivileged database roles cannot read account rows or modify wallet balances', async t => {
  const pool = await database(t);
  await migrate(pool);
  await pool.query("INSERT INTO assistant.accounts(user_id,email) VALUES ('alice','alice@example.invalid')");
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice')");
  const client = await pool.connect();
  const role = `assistant_check_${randomUUID().replaceAll('-', '')}`;
  try {
    await client.query('BEGIN');
    await client.query(`CREATE ROLE "${role}" NOLOGIN`);
    await client.query(`GRANT USAGE ON SCHEMA assistant TO "${role}"`);
    await client.query(`GRANT SELECT ON ALL TABLES IN SCHEMA assistant TO "${role}"`);
    await client.query(`SET LOCAL ROLE "${role}"`);
    assert.deepEqual((await client.query('SELECT * FROM assistant.accounts')).rows, []);
    assert.deepEqual((await client.query('SELECT * FROM assistant.wallets')).rows, []);
    assert.deepEqual((await client.query('SELECT * FROM assistant.revoked_auth_sessions')).rows, []);
    await assert.rejects(client.query('UPDATE assistant.wallets SET available_seconds = 9999'));
  } finally {
    await client.query('ROLLBACK'); // Also removes the test role and grants.
    client.release();
  }
});

async function billingFixture(t: TestContext, seconds = 60) {
  const pool = await database(t);
  await migrate(pool);
  await pool.query(`INSERT INTO assistant.accounts(user_id,email) VALUES
    ('alice','alice@example.invalid'),('bob','bob@example.invalid')`);
  await pool.query("INSERT INTO assistant.wallets(user_id) VALUES ('alice'),('bob')");
  let now = 1_000_000;
  const billing = new PostgresBilling(pool, () => now);
  if (seconds) await billing.grantIncludedSeconds('alice', 'fixture-invoice', seconds);
  return { pool, billing, advance: (ms: number) => { now += ms; }, now: () => now };
}

async function assertLedger(pool: ReturnType<typeof createLocalPool>, userId = 'alice') {
  const sums = (await pool.query(`SELECT coalesce(sum(available_delta),0)::integer AS available_seconds,
    coalesce(sum(reserved_delta),0)::integer AS reserved_seconds FROM assistant.credit_ledger WHERE user_id=$1`, [userId])).rows[0];
  const wallet = await new PostgresAccounts(pool).getWallet(userId);
  assert.deepEqual(sums, wallet);
  assert(wallet && wallet.available_seconds >= 0 && wallet.reserved_seconds >= 0);
}

test('included subscription seconds are granted once under concurrent retries, without customer grant API', async t => {
  const { pool, billing } = await billingFixture(t, 0);
  await Promise.all(Array.from({ length: 5 }, () => billing.grantIncludedSeconds('alice', 'provider-invoice-cycle-1', 600)));
  assert.equal((await new PostgresAccounts(pool).getWallet('alice'))?.available_seconds, 600);
  await assert.rejects(billing.grantIncludedSeconds('alice', 'provider-invoice-cycle-1', 1200), /idempotency_conflict/);
  await assert.rejects(billing.grantIncludedSeconds('bob', 'provider-invoice-cycle-1', 600));
  assert.equal((await new PostgresAccounts(pool).getWallet('bob'))?.available_seconds, 0);
  await billing.grantIncludedSeconds('alice', 'provider-invoice-cycle-2', 600);
  assert.equal((await new PostgresAccounts(pool).getWallet('alice'))?.available_seconds, 1200);
  await assertLedger(pool);
});

test('startup is free, pause holds fractional credit, and final rounding happens once across resumes', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const prepared = await billing.prepare('alice', 'prepare-main');
  assert.equal(prepared.session.state, 'preparing');
  assert.equal(prepared.session.charged_seconds, 0);
  advance(10_000);
  await billing.act('alice', prepared.session.id, 'activate', 'activate-main');
  advance(1250);
  const heartbeat = await billing.act('alice', prepared.session.id, 'heartbeat', 'heartbeat-main');
  assert.equal(heartbeat.session.charged_seconds, 1);
  advance(250);
  const paused = await billing.act('alice', prepared.session.id, 'pause', 'pause-main');
  assert.equal(paused.session.active_ms, 1500);
  assert.equal(paused.session.reserved_seconds, 1);
  advance(100_000);
  assert.equal((await billing.get('alice', prepared.session.id)).session.active_ms, 1500);
  await billing.act('alice', prepared.session.id, 'resume', 'resume-main');
  advance(250);
  const stopped = await billing.act('alice', prepared.session.id, 'stop', 'stop-main');
  assert.equal(stopped.session.active_ms, 1750);
  assert.equal(stopped.session.charged_seconds, 2);
  assert.deepEqual(stopped.wallet, { available_seconds: 58, reserved_seconds: 0 });
  assert.deepEqual(await billing.act('alice', prepared.session.id, 'stop', 'stop-main'), stopped);
  await assertLedger(pool);
});

test('only one concurrent session can reserve a wallet; retries do not create extra sessions', async t => {
  const { pool, billing } = await billingFixture(t);
  const results = await Promise.allSettled(Array.from({ length: 5 }, (_, i) => billing.prepare('alice', `prepare-${i}`)));
  assert.equal(results.filter(result => result.status === 'fulfilled').length, 1);
  assert(results.filter(result => result.status === 'rejected').every(result => result.reason.code === 'session_conflict'));
  const first = await billing.current('alice');
  assert(first);
  assert.equal(first.wallet.reserved_seconds, 15);
  await assert.rejects(billing.prepare('bob', 'prepare-empty'), /insufficient_credit/);
  await assert.rejects(billing.get('bob', first.session.id), /session_not_found/);
  await assert.rejects(billing.get('alice', '-'.repeat(36)), /session_not_found/);
  await assertLedger(pool);
});

test('expired startup releases all credit, while a lost active session charges only its lease', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const waiting = await billing.prepare('alice', 'prepare-failure');
  advance(20_000);
  await billing.reconcileExpired();
  const failed = await billing.get('alice', waiting.session.id);
  assert.equal(failed.session.charged_seconds, 0);
  assert.deepEqual(failed.wallet, { available_seconds: 60, reserved_seconds: 0 });
  const running = await billing.prepare('alice', 'prepare-running');
  await billing.act('alice', running.session.id, 'activate', 'activate-running');
  advance(3_600_000);
  await billing.reconcileExpired();
  await billing.reconcileExpired();
  const expired = await billing.get('alice', running.session.id);
  assert.equal(expired.session.state, 'expired');
  assert.equal(expired.session.charged_seconds, 15);
  assert.deepEqual(expired.wallet, { available_seconds: 45, reserved_seconds: 0 });
  await assertLedger(pool);
});

test('last fractional second survives pause and terminates exactly at an exhausted balance', async t => {
  const { pool, billing, advance } = await billingFixture(t, 1);
  const prepared = await billing.prepare('alice', 'prepare-last');
  await billing.act('alice', prepared.session.id, 'activate', 'activate-last');
  advance(250);
  await billing.act('alice', prepared.session.id, 'pause', 'pause-last');
  advance(10_000);
  await billing.act('alice', prepared.session.id, 'resume', 'resume-last');
  advance(800);
  const exhausted = await billing.get('alice', prepared.session.id);
  assert.equal(exhausted.session.active_ms, 1000);
  assert.equal(exhausted.session.charged_seconds, 1);
  assert.equal(exhausted.session.state, 'exhausted');
  assert.deepEqual(exhausted.wallet, { available_seconds: 0, reserved_seconds: 0 });
  const retry = await billing.act('alice', prepared.session.id, 'resume', 'resume-terminal');
  assert.equal(retry.session.state, 'exhausted');
  await assert.rejects(billing.prepare('alice', 'prepare-no-credit'), /insufficient_credit/);
  await assertLedger(pool);
});

test('idempotency conflicts and historical heartbeat replies cannot renew an expired lease', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const prepared = await billing.prepare('alice', 'prepare-retry');
  assert.deepEqual(await billing.prepare('alice', 'prepare-retry'), prepared);
  await assert.rejects(billing.act('alice', prepared.session.id, 'activate', 'prepare-retry'), /idempotency_conflict/);
  await billing.act('alice', prepared.session.id, 'activate', 'activate-retry');
  advance(1000);
  const response = await billing.act('alice', prepared.session.id, 'heartbeat', 'heartbeat-retry');
  advance(100_000);
  assert.deepEqual(await billing.act('alice', prepared.session.id, 'heartbeat', 'heartbeat-retry'), response);
  const truth = await billing.get('alice', prepared.session.id);
  assert.equal(truth.session.state, 'expired');
  assert.equal(truth.session.charged_seconds, 16);
  await assertLedger(pool);
});

test('ledger is append-only and an operation failure rolls back its balance projection', async t => {
  const { pool, billing } = await billingFixture(t);
  await assert.rejects(pool.query('UPDATE assistant.credit_ledger SET available_delta=1'));
  await assert.rejects(pool.query('DELETE FROM assistant.credit_ledger'));
  await assert.rejects(pool.query('TRUNCATE assistant.credit_ledger'));
  await assert.rejects(pool.query("UPDATE assistant.wallets SET available_seconds=9999 WHERE user_id='alice'"));
  await pool.query(`CREATE FUNCTION assistant.reject_operation() RETURNS trigger LANGUAGE plpgsql AS $$
    BEGIN RAISE EXCEPTION 'operation fixture failure'; END $$;
    CREATE TRIGGER reject_operation BEFORE INSERT ON assistant.billing_operations
    FOR EACH ROW EXECUTE FUNCTION assistant.reject_operation()`);
  await assert.rejects(billing.grantIncludedSeconds('alice', 'rollback-invoice', 600));
  assert.equal((await new PostgresAccounts(pool).getWallet('alice'))?.available_seconds, 60);
  assert.equal((await pool.query("SELECT 1 FROM assistant.credit_ledger WHERE reference='included/rollback-invoice'")).rowCount, 0);
  await assertLedger(pool);
});

test('reconciliation works for disabled accounts and transaction checks reject revoked sessions', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const prepared = await billing.prepare('alice', 'prepare-disabled');
  await billing.act('alice', prepared.session.id, 'activate', 'activate-disabled');
  await pool.query("UPDATE assistant.accounts SET status='disabled' WHERE user_id='alice'");
  advance(20_000);
  await assert.rejects(billing.get('alice', prepared.session.id), /account_disabled/);
  await billing.reconcileExpired();
  assert.equal((await new PostgresAccounts(pool).getWallet('alice'))?.reserved_seconds, 0);
  await pool.query("UPDATE assistant.accounts SET status='active' WHERE user_id='alice'");
  await new PostgresAccounts(pool).revokeSession('alice', sessionId);
  await assert.rejects(billing.prepare('alice', 'prepare-revoked', sessionId), /session_revoked/);
  await assertLedger(pool);
});

test('HTTP session API rejects credit/clock injection and scopes session operations to the signed-in user', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const server = createLocalServer({ ...createFakeDependencies(), accounts: new PostgresAccounts(pool), billing, mode: 'local-ledger' });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise<void>(resolve => { server.close(() => resolve()); server.closeAllConnections(); }));
  const address = server.address();
  assert(address && typeof address !== 'string');
  const request = (path: string, key?: string, token = 'local-alice', body?: string, version?: number) => fetch(`http://127.0.0.1:${address.port}${path}`, {
    method: key === undefined ? 'GET' : 'POST',
    headers: { authorization: `Bearer ${token}`, ...(key === undefined ? {} : { 'idempotency-key': key }),
      ...(version === undefined ? {} : { 'x-session-version': String(version) }) }, body,
  });
  assert.equal((await request('/v1/sessions', '')).status, 400);
  assert.equal((await request('/v1/sessions', 'prepare-injected', 'local-alice', '{"seconds":99999,"now":0}')).status, 400);
  assert.equal((await request('/v1/grants', 'grant-injected')).status, 404);
  assert.equal((await request('/dev/answers', 'answer-bypass')).status, 404);
  const response = await request('/v1/sessions', 'prepare-http');
  assert.equal(response.status, 200);
  const { session } = await response.json();
  assert.equal((await request(`/v1/sessions/${session.id}`, undefined, 'local-bob')).status, 404);
  assert.equal((await request(`/v1/sessions/${session.id}/activate`, 'missing-version')).status, 428);
  assert.equal((await request(`/v1/sessions/${session.id}/activate`, 'bad-version-http', 'local-alice', undefined, -1)).status, 400);
  assert.equal((await request(`/v1/sessions/${session.id}/activate`, 'activate-http', 'local-alice', undefined, session.command_version)).status, 200);
  advance(1800);
  const stopped = await request(`/v1/sessions/${session.id}/stop`, 'stop-http');
  assert.equal(stopped.status, 200);
  assert.equal((await stopped.json()).session.charged_seconds, 2);
  await assertLedger(pool);
});

test('ordered session commands reject delayed resume/heartbeat and same-version concurrent commands', async t => {
  const { pool, billing, advance } = await billingFixture(t);
  const prepared = await billing.prepare('alice', 'prepare-ordered');
  const active = await billing.act('alice', prepared.session.id, 'activate', 'activate-ordered', undefined, prepared.session.command_version);
  advance(100);
  const paused = await billing.act('alice', active.session.id, 'pause', 'pause-ordered', undefined, active.session.command_version);
  await assert.rejects(billing.act('alice', active.session.id, 'heartbeat', 'heartbeat-delayed', undefined, active.session.command_version), /session_version_conflict/);
  const resumed = await billing.act('alice', paused.session.id, 'resume', 'resume-ordered', undefined, paused.session.command_version);
  const pausedAgain = await billing.act('alice', resumed.session.id, 'pause', 'pause-again', undefined, resumed.session.command_version);
  await assert.rejects(billing.act('alice', pausedAgain.session.id, 'resume', 'resume-delayed', undefined, paused.session.command_version), /session_version_conflict/);
  const attempts = await Promise.allSettled([
    billing.act('alice', pausedAgain.session.id, 'resume', 'resume-concurrent-a', undefined, pausedAgain.session.command_version),
    billing.act('alice', pausedAgain.session.id, 'resume', 'resume-concurrent-b', undefined, pausedAgain.session.command_version),
  ]);
  assert.equal(attempts.filter(result => result.status === 'fulfilled').length, 1);
  // Safety stop deliberately requires no version, including after lost replies.
  assert.equal((await billing.act('alice', pausedAgain.session.id, 'stop', 'stop-unconditional')).session.state, 'stopped');
  await assertLedger(pool);
});

async function answerFixture(t: TestContext, answerProvider: AnswerProvider = new FakeAnswerProvider(), actionProvider: ActionProvider = new FakeActionProvider()) {
  const setup = await billingFixture(t, 600);
  const { pool, billing } = setup;
  const requests = new PostgresAnswerRequests(pool, billing);
  const prepared = await billing.prepare('alice', 'prepare-answers');
  const active = await billing.act('alice', prepared.session.id, 'activate', 'activate-answers');
  const server = createLocalServer({ ...createFakeDependencies(), accounts: new PostgresAccounts(pool), billing,
    answerRequests: requests, answers: answerProvider, actions: actionProvider, mode: 'local-ledger' });
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  t.after(() => new Promise<void>(resolve => { server.close(() => resolve()); server.closeAllConnections(); }));
  const address = server.address();
  assert(address && typeof address !== 'string');
  const ask = (key: string, question = 'private question fixture', token = 'local-alice', version = active.session.command_version, signal?: AbortSignal) =>
    fetch(`http://127.0.0.1:${address.port}/v1/sessions/${active.session.id}/answers`, {
      method: 'POST', headers: { authorization: `Bearer ${token}`, 'content-type': 'application/json',
        'idempotency-key': key, 'x-session-version': String(version) }, body: JSON.stringify({ question }), signal,
    });
  return { ...setup, requests, active, ask, base: `http://127.0.0.1:${address.port}` };
}

test('bounded request context is forwarded once, fingerprinted and never stored as profile/image payloads',async t=>{
  const contexts:unknown[]=[];
  const f=await answerFixture(t,{async *stream(_question,_signal,context){contexts.push(context);yield 'Fixture contextual answer';}});
  const send=(key:string,context:unknown)=>fetch(f.base+`/v1/sessions/${f.active.session.id}/answers`,{
    method:'POST',headers:{authorization:'Bearer local-alice','content-type':'application/json','idempotency-key':key,
      'x-session-version':String(f.active.session.command_version)},body:JSON.stringify({question:'Fixture question',context})});
  const first=await send('context-once',{resume:'Private fixture context',job:'Fixture job'});
  assert.equal(first.status,200);await first.text();assert.equal(contexts.length,1);
  assert.deepEqual(contexts[0],{resume:'Private fixture context',job:'Fixture job'});
  assert.equal((await send('context-once',{resume:'Different context'})).status,409);
  assert.equal((await send('context-too-long',{resume:'x'.repeat(2001)})).status,400);
  assert.equal((await send('context-unknown',{access_token:'no'})).status,400);
  assert.equal((await send('context-image-wrong-purpose',{image_jpeg:'bad'})).status,400);
  assert.equal(contexts.length,1);
  const rows=JSON.stringify((await f.pool.query('SELECT * FROM assistant.answer_requests')).rows);
  assert(!rows.includes('Private fixture context'));assert(!rows.includes('Fixture question'));assert(!rows.includes('image_jpeg'));
});

test('metered answers require ownership/current active version and generate only once per key', async t => {
  let invocations = 0;
  const fixture = await answerFixture(t, { async *stream() { invocations++; yield '## Short\n- **Test:** simulated.'; } });
  const { ask, pool, billing, active } = fixture;
  assert.equal((await ask('wrong-owner', 'question', 'local-bob')).status, 404);
  assert.equal((await ask('stale-version', 'question', 'local-alice', 0)).status, 409);
  assert.equal((await ask('empty-question', '')).status, 400);
  const response = await ask('answer-once');
  assert.equal(response.status, 200);
  const events = await response.text();
  assert.match(events, /event: started/); assert.match(events, /event: delta/); assert.match(events, /event: completed/);
  assert.equal((await ask('answer-once')).status, 409);
  assert.equal((await ask('answer-once', 'different question')).status, 409);
  assert.equal(invocations, 1);
  await billing.act('alice', active.session.id, 'pause', 'pause-before-answer');
  assert.equal((await ask('answer-while-paused')).status, 409);
  assert.equal(invocations, 1);
  const metadata = (await pool.query('SELECT * FROM assistant.answer_requests')).rows;
  assert.equal(metadata.length, 1); assert.equal(metadata[0].state, 'completed');
  assert(!JSON.stringify(metadata).includes('private question fixture'));
});

test('pause then immediate resume cancels the old provider request across lifecycle transitions', async t => {
  let providerAborted = false;
  const fixture = await answerFixture(t, { async *stream(_question, signal) {
    yield 'first';
    try { await setTimeout(5000, undefined, { signal }); yield 'must-not-arrive'; }
    finally { providerAborted = signal.aborted; }
  } });
  const { ask, billing, active, requests } = fixture;
  const response = await ask('answer-interrupt');
  const reader = response.body!.getReader();
  let text = new TextDecoder().decode((await reader.read()).value);
  const paused = await billing.act('alice', active.session.id, 'pause', 'pause-answer-stream');
  await billing.act('alice', active.session.id, 'resume', 'resume-answer-stream', undefined, paused.session.command_version);
  while (true) { const chunk = await reader.read(); if (chunk.done) break; text += new TextDecoder().decode(chunk.value); }
  assert.match(text, /event: failed/); assert(!text.includes('event: completed')); assert(!text.includes('must-not-arrive'));
  assert.equal(providerAborted, true);
  const row = (await fixture.pool.query('SELECT id,state FROM assistant.answer_requests')).rows[0];
  assert.equal(row.state, 'cancelled');
  await assert.rejects(requests.check('alice', active.session.id, row.id), /answer_interrupted/);
});

test('lease exhaustion cuts a pending response off without additional upstream output', async t => {
  let providerAborted = false;
  const { ask, advance } = await answerFixture(t, { async *stream(_question, signal) {
    try { await setTimeout(5000, undefined, { signal }); yield 'too-late'; }
    finally { providerAborted = signal.aborted; }
  } });
  const response = await ask('answer-expire');
  advance(20_000);
  const body = await response.text();
  assert.match(body, /event: failed/); assert(!body.includes('too-late')); assert(providerAborted);
});

test('one running request and shared user/session budgets prevent generation bursts and session-reset bypass', async t => {
  const { requests, billing, active } = await answerFixture(t);
  const id = await requests.claim('alice', active.session.id, 'answer-running', 'question', active.session.command_version);
  await assert.rejects(requests.claim('alice', active.session.id, 'answer-concurrent', 'question', active.session.command_version), /answer_in_progress/);
  await requests.finish(id, 'completed');
  for (let i = 1; i < 20; i++) {
    const claimed = await requests.claim('alice', active.session.id, `answer-budget-${i}`, 'question', active.session.command_version);
    await requests.finish(claimed, 'completed');
  }
  await assert.rejects(requests.claim('alice', active.session.id, 'answer-budget-limit', 'question', active.session.command_version), /answer_rate_limited/);
  await billing.act('alice', active.session.id, 'stop', 'stop-budget-session');
  const next = await billing.prepare('alice', 'prepare-budget-next');
  const running = await billing.act('alice', next.session.id, 'activate', 'activate-budget-next');
  await assert.rejects(requests.claim('alice', running.session.id, 'answer-reset-bypass', 'question', running.session.command_version), /answer_rate_limited/);
});

test('output/provider failures are bounded, sanitized and release the running-request slot', async t => {
  let calls = 0;
  const { ask, pool } = await answerFixture(t, { async *stream() {
    calls++;
    if (calls === 1) yield 'x'.repeat(33_000);
    else throw new Error('private-provider-secret');
  } });
  const tooLarge = await (await ask('answer-output-cap')).text();
  assert.match(tooLarge, /answer_output_limit/); assert(!tooLarge.includes('x'.repeat(100)));
  const failed = await (await ask('answer-provider-fail')).text();
  assert.match(failed, /provider_failed/); assert(!failed.includes('private-provider-secret'));
  assert.equal((await pool.query("SELECT count(*)::integer AS count FROM assistant.answer_requests WHERE state='running'")).rows[0].count, 0);
});

test('browser/client disconnect aborts upstream work and terminates request metadata', async t => {
  let aborted = false;
  const { ask, pool } = await answerFixture(t, { async *stream(_question, signal) {
    try { await setTimeout(5000, undefined, { signal }); yield 'late'; }
    finally { aborted = signal.aborted; }
  } });
  const controller = new AbortController();
  const response = await ask('answer-client-close', 'question', 'local-alice', 1, controller.signal);
  const reader = response.body!.getReader();
  await reader.read(); controller.abort();
  for (let i = 0; i < 50 && !aborted; i++) await setTimeout(20);
  assert(aborted);
  for (let i = 0; i < 50; i++) {
    const states = await pool.query("SELECT state FROM assistant.answer_requests WHERE operation_key='answer-client-close'");
    if (states.rows[0]?.state !== 'running') { assert.equal(states.rows[0].state, 'cancelled'); return; }
    await setTimeout(20);
  }
  assert.fail('client request remained running');
});

test('request deadline and lost-server admission recovery are bounded independently of a longer session lease', async t => {
  const { ask, advance, requests, billing, active, pool } = await answerFixture(t, { async *stream(_question, signal) {
    await setTimeout(5000, undefined, { signal }); yield 'after-timeout';
  } });
  const response = await ask('answer-request-deadline');
  advance(8001);
  const body = await response.text();
  assert.match(body, /answer_timeout/); assert(!body.includes('after-timeout'));
  assert.equal((await billing.get('alice', active.session.id)).session.state, 'active');
  const lost = await requests.claim('alice', active.session.id, 'answer-lost-server', 'question', active.session.command_version);
  // A heartbeat extends the session; the old request's own deadline still expires.
  const renewed = await billing.act('alice', active.session.id, 'heartbeat', 'heartbeat-request-deadline');
  advance(8001);
  const replacement = await requests.claim('alice', active.session.id, 'answer-new-after-loss', 'question', renewed.session.command_version);
  await requests.finish(replacement, 'completed');
  assert.equal((await pool.query('SELECT state FROM assistant.answer_requests WHERE id=$1', [lost])).rows[0].state, 'cancelled');
  await assert.rejects(requests.claim('alice', active.session.id, 'answer-lost-server', 'question', renewed.session.command_version), /answer_already_processed/);
});

test('a long-lived session has a total answer budget even when its per-minute rate stays low', async t => {
  const { requests, billing, active, advance } = await answerFixture(t);
  let current = active;
  for (let i = 0; i < 30; i++) {
    const id = await requests.claim('alice', active.session.id, `long-session-answer-${i}`, 'question', current.session.command_version);
    await requests.finish(id, 'completed');
    advance(5000);
    current = await billing.act('alice', active.session.id, 'heartbeat', `long-session-heartbeat-${i}`);
  }
  await assert.rejects(requests.claim('alice', active.session.id, 'long-session-over-limit', 'question', current.session.command_version), /answer_budget_exhausted/);
});

function actionRequest(fixture: { base: string; active: { session: { id: string; command_version: number } } },
  purpose: string, key: string, overrides: RequestInit = {}) {
  return fetch(`${fixture.base}/v1/sessions/${fixture.active.session.id}/actions/${purpose}`, {
    method: 'POST', ...overrides,
    headers: { authorization: 'Bearer local-alice', 'content-type': 'application/json',
      'idempotency-key': key, 'x-session-version': String(fixture.active.session.command_version), ...overrides.headers },
    body: overrides.body ?? JSON.stringify({ input: 'private action fixture' }),
  });
}

test('all AI action purposes are simulated, metered and stored as metadata only', async t => {
  const fixture = await answerFixture(t);
  for (const purpose of actionPurposes) {
    const response = await actionRequest(fixture, purpose, `action-${purpose}`);
    assert.equal(response.status, 200);
    const stream = await response.text();
    assert.match(stream, /event: completed/);
    assert(stream.includes(`"purpose":"${purpose}"`));
    assert(!stream.includes('private action fixture'));
    assert.equal((await actionRequest(fixture, purpose, `action-${purpose}`)).status, 409);
  }
  const rows = (await fixture.pool.query('SELECT * FROM assistant.answer_requests ORDER BY created_at,id')).rows;
  assert.deepEqual(new Set(rows.map(row => row.purpose)), new Set(actionPurposes));
  assert(rows.every(row => row.state === 'completed'));
  assert(!JSON.stringify(rows).includes('private action fixture'));
  await assert.rejects(fixture.pool.query("UPDATE assistant.answer_requests SET purpose='unrestricted'"));
});

test('AI actions reject wrong owners, expired tokens, stale versions and unrecognized fields before invoking adapters', async t => {
  let calls = 0;
  const fixture = await answerFixture(t, undefined, { async *stream() { calls++; yield 'fixture'; } });
  for (const purpose of actionPurposes) {
    assert.equal((await actionRequest(fixture, purpose, `owner-${purpose}`, { headers: { authorization: 'Bearer local-bob' } })).status, 404);
    assert.equal((await actionRequest(fixture, purpose, `token-${purpose}`, { headers: { authorization: 'Bearer local-expired' } })).status, 401);
    assert.equal((await actionRequest(fixture, purpose, `stale-${purpose}`, { headers: { 'x-session-version': '0' } })).status, 409);
    assert.equal((await actionRequest(fixture, purpose, `field-${purpose}`, { body: JSON.stringify({ input: 'text', api_key: 'not-accepted' }) })).status, 400);
    assert.equal((await actionRequest(fixture, purpose, `image-${purpose}`, { body: JSON.stringify({ input: 'text', image: 'not-supported' }) })).status, 400);
  }
  assert.equal((await actionRequest(fixture, 'unknown', 'unknown-purpose')).status, 404);
  await fixture.billing.act('alice', fixture.active.session.id, 'pause', 'pause-all-purposes');
  for (const purpose of actionPurposes) assert.equal((await actionRequest(fixture, purpose, `paused-${purpose}`)).status, 409);
  assert.equal(calls, 0);
});

test('different AI purposes share deduplication, concurrent request slots and admission budgets', async t => {
  const fixture = await answerFixture(t);
  const { requests, active } = fixture;
  const id = await requests.claim('alice', active.session.id, 'mixed-running', 'private action fixture', active.session.command_version);
  assert.equal((await actionRequest(fixture, 'prewarm', 'mixed-concurrent')).status, 409);
  await requests.finish(id, 'completed');
  assert.equal((await actionRequest(fixture, 'classify', 'mixed-running')).status, 409);
  for (let index = 1; index < 20; index++) {
    const next = await requests.claim('alice', active.session.id, `mixed-budget-${index}`, 'text', active.session.command_version,
      undefined, actionPurposes[index % actionPurposes.length]);
    await requests.finish(next, 'completed');
  }
  for (const purpose of actionPurposes) assert.equal((await actionRequest(fixture, purpose, `mixed-limit-${purpose}`)).status, 429);
});

test('pausing a simulated AI action cancels its provider and blocks late chunks after rapid resume', async t => {
  let aborted = false;
  const fixture = await answerFixture(t, undefined, { async *stream(_purpose, _input, signal) {
    yield 'before-pause';
    try { await setTimeout(2000, undefined, { signal }); } catch { aborted = signal.aborted; }
    yield 'must-not-appear';
  } });
  const response = await actionRequest(fixture, 'summary', 'summary-interrupt');
  const paused = await fixture.billing.act('alice', fixture.active.session.id, 'pause', 'pause-summary');
  await fixture.billing.act('alice', fixture.active.session.id, 'resume', 'resume-summary', undefined, paused.session.command_version);
  const body = await response.text();
  assert.match(body, /event: failed/); assert(!body.includes('must-not-appear'));
  assert(aborted);
  assert.equal((await fixture.pool.query("SELECT state FROM assistant.answer_requests WHERE operation_key='summary-interrupt'")).rows[0].state, 'cancelled');
});

async function audioFixture(t: TestContext, provider: AudioProvider = new FakeAudioProvider()) {
  const setup = await billingFixture(t,600);
  const store = new PostgresAudioRelay(setup.pool,setup.billing);
  const prepared = await setup.billing.prepare('alice','audio-prepare');
  const active = await setup.billing.act('alice',prepared.session.id,'activate','audio-activate');
  const server = createLocalServer({...createFakeDependencies(),accounts:new PostgresAccounts(setup.pool),
    billing:setup.billing,audioRelay:store,audioProvider:provider,mode:'local-ledger'});
  await new Promise<void>(resolve => server.listen(0,'127.0.0.1',resolve));
  t.after(() => new Promise<void>(resolve => {server.close(() => resolve());server.closeAllConnections();}));
  const address = server.address(); assert(address && typeof address !== 'string');
  const request = (channel: string, sequence: number, key: string, options: RequestInit = {}) =>
    fetch(`http://127.0.0.1:${address.port}/v1/sessions/${active.session.id}/audio/${channel}`,{
      method:'POST',...options,headers:{authorization:'Bearer local-alice','content-type':'application/octet-stream',
        'x-audio-format':'pcm_s16le_16000_mono','x-audio-sequence':String(sequence),
        'idempotency-key':key,'x-session-version':String(active.session.command_version),...options.headers},
      body:options.body ?? Buffer.alloc(320),
    });
  return {...setup,store,active,request};
}

test('dual-channel audio produces normalized fixtures without storing PCM/transcripts or double-charging time', async t => {
  const f = await audioFixture(t);
  const responses = await Promise.all([f.request('me',0,'audio-first-me'),f.request('them',0,'audio-first-them')]);
  for (const [index,response] of responses.entries()) {
    assert.equal(response.status,200);
    const result = await response.json();
    assert.equal(result.channel,index === 0 ? 'me':'them'); assert.equal(result.sequence,0);
    assert.equal(result.final,true); assert.equal(result.simulated,true);
    assert.match(result.text,/No speech recognition occurred/);
    assert.equal(result.billing,'active_session_time');
  }
  const rows=(await f.pool.query('SELECT * FROM assistant.audio_requests')).rows;
  assert.equal(rows.length,2);assert(rows.every(row=>row.state==='completed' && row.byte_count===320));
  assert(!JSON.stringify(rows).includes('transcript'));
  f.advance(1100);
  const current=await f.billing.current('alice');assert.equal(current?.session.charged_seconds,1);
  await assertLedger(f.pool);
});

test('silent audio completes with an empty transcript and settles its request',async t=>{
  const f=await audioFixture(t,{async transcribe(){return '';}});
  const response=await f.request('me',0,'silent-frame');
  assert.equal(response.status,200);
  assert.equal((await response.json()).text,'');
  const rows=(await f.pool.query('SELECT state FROM assistant.audio_requests')).rows;
  assert.equal(rows.length,1);assert.equal(rows[0].state,'completed');
});

test('managed adapters require signed metered ownership and label successful output as real',async t=>{
  const pool=await database(t);await migrate(pool);
  const accounts=new PostgresAccounts(pool),billing=new PostgresBilling(pool);
  let calls=0;
  const answers=new ClaudeAnswerProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher:async()=>{
    calls++;
    const event=(type:string,extra:object={})=>`event: ${type}\ndata: ${JSON.stringify({type,...extra})}\n\n`;
    return new Response(event('message_start')+event('content_block_delta',{delta:{type:'text_delta',text:'Fixture answer'}})+
      event('message_delta',{delta:{stop_reason:'end_turn'}})+event('message_stop'),{headers:{'content-type':'text/event-stream'}});
  }});
  const audioProvider=new DeepgramAudioProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher:async()=>{
    calls++;return Response.json({results:{channels:[{alternatives:[{transcript:''}]}]}});
  }});
  const actions=new ClaudeActionProvider({apiKey:'fixture-provider-key',model:'fixture',authorized:true,fetcher:async(_url,init)=>{
    calls++;const body=JSON.parse(String(init?.body));const prompt=String(body.system);
    const output=prompt.startsWith('Classify')?'{"verdict":"answer"}':prompt.includes('readiness check')?'{"ready":true}':'Fixture action';
    const event=(type:string,extra:object={})=>`event: ${type}\ndata: ${JSON.stringify({type,...extra})}\n\n`;
    return new Response(event('message_start')+event('content_block_delta',{delta:{type:'text_delta',text:output}})+
      event('message_delta',{delta:{stop_reason:'end_turn'}})+event('message_stop'),{headers:{'content-type':'text/event-stream'}});
  }});
  const server=createLocalServer({identity:provider(),accounts,auth:accounts,billing,now:Date.now,answers,audioProvider,actions,
    providerMode:'managed',answerRequests:new PostgresAnswerRequests(pool,billing),audioRelay:new PostgresAudioRelay(pool,billing)});
  await new Promise<void>(resolve=>server.listen(0,'127.0.0.1',resolve));
  t.after(()=>new Promise<void>(resolve=>{server.close(()=>resolve());server.closeAllConnections();}));
  const address=server.address();assert(address&&typeof address!=='string');
  const jwt=await token();
  const request=(path:string,options:RequestInit={})=>fetch(`http://127.0.0.1:${address.port}${path}`,{
    ...options,headers:{authorization:`Bearer ${jwt}`,...options.headers}});
  assert.equal((await request('/v1/auth/bootstrap',{method:'POST'})).status,200);
  const capabilities=(await (await request('/v1/me')).json()).capabilities;
  assert.equal(capabilities.managed_ai,true);assert.equal(capabilities.metered_sessions,true);
  assert.equal(capabilities.paid_sessions,false);
  await assert.rejects(billing.prepare(subject,'no-paid-credit',sessionId),/insufficient_credit/);
  assert.equal(calls,0);
  await billing.grantIncludedSeconds(subject,'managed-fixture-invoice',60);
  const prepared=await billing.prepare(subject,'managed-prepare',sessionId);
  const active=await billing.act(subject,prepared.session.id,'activate','managed-activate',sessionId);
  const path=`/v1/sessions/${active.session.id}`;
  const meter=await (await request('/v1/sessions/current')).json();
  assert.equal(meter.current.simulated_services,false);
  const status=await request(path+'/audio');
  assert.equal(status.status,200);assert.equal((await status.json()).simulated,false);
  const headers={'content-type':'application/json','idempotency-key':'managed-answer','x-session-version':String(active.session.command_version)};
  assert.equal((await request(path+'/answers',{method:'POST',headers:{...headers,authorization:'Bearer local-alice'},body:'{"question":"fixture"}'})).status,401);
  assert.equal(calls,0);
  const answer=await request(path+'/answers',{method:'POST',headers,body:'{"question":"fixture"}'});
  assert.equal(answer.status,200);const wire=await answer.text();
  assert(wire.includes('"simulated":false'));assert(wire.includes('Fixture answer'));assert(!wire.includes('event: error'));
  const audio=await request(path+'/audio/me',{method:'POST',headers:{...headers,'content-type':'application/octet-stream',
    'idempotency-key':'managed-audio','x-audio-format':'pcm_s16le_16000_mono','x-audio-sequence':'0'},body:Buffer.alloc(320)});
  assert.equal(audio.status,200);const transcript=await audio.json();
  assert.equal(transcript.simulated,false);assert.equal(transcript.text,'');assert.equal(calls,2);
  await billing.act(subject,active.session.id,'stop','managed-stop',sessionId);
  // Optional real Swift HTTP client check; upstream identity and AI are still fixtures.
  if(process.env.ASSISTANT_NATIVE_SMOKE_BINARY){
    const beforeNative=calls;
    const result=await promisify(execFile)(process.env.ASSISTANT_NATIVE_SMOKE_BINARY,['--managed-session-smoke'],{
      timeout:15_000,maxBuffer:16_384,env:{PATH:process.env.PATH,
        ASSISTANT_MANAGED_FIXTURE:'true',ASSISTANT_MANAGED_FIXTURE_TOKEN:jwt,
        ASSISTANT_PREVIEW_BACKEND_URL:`http://127.0.0.1:${address.port}`},
    });
    assert.match(result.stdout,/Managed native HTTP smoke passed/);
    assert.equal(calls,beforeNative+7);
    assert.equal(await billing.current(subject,sessionId),null);
    t.diagnostic(result.stdout.trim());
  }
  await assertLedger(pool,subject);
});

test('audio rejects invalid format, oversized/odd/empty frames and wrong identity/version before adapter use',async t=>{
  let calls=0;
  const f=await audioFixture(t,{async transcribe(){calls++;return 'fixture';}});
  assert.equal((await f.request('me',0,'audio-wrong-owner',{headers:{authorization:'Bearer local-bob'}})).status,404);
  assert.equal((await f.request('me',0,'audio-expired-auth',{headers:{authorization:'Bearer local-expired'}})).status,401);
  assert.equal((await f.request('me',0,'audio-stale-version',{headers:{'x-session-version':'0'}})).status,409);
  assert.equal((await f.request('me',0,'audio-wrong-format',{headers:{'x-audio-format':'mp3'}})).status,415);
  for(const bytes of [0,3,32_002]) assert.equal((await f.request('me',0,`audio-bad-${bytes}`,{body:Buffer.alloc(bytes)})).status,bytes>32000?413:400);
  assert.equal((await f.request('other',0,'audio-other-channel')).status,404);
  assert.equal((await f.request('me',-1,'audio-bad-sequence')).status,400);
  assert.equal(calls,0);
});

test('audio sequence and idempotency reject replay; source duration cannot outrun active time',async t=>{
  const f=await audioFixture(t);
  assert.equal((await f.request('me',0,'audio-sequence-zero',{body:Buffer.alloc(32000)})).status,200);
  assert.equal((await f.request('me',0,'audio-sequence-zero',{body:Buffer.alloc(32000)})).status,409);
  assert.equal((await f.request('me',0,'audio-sequence-zero',{body:Buffer.alloc(32000,1)})).status,409);
  assert.equal((await f.request('me',0,'audio-replayed-sequence')).status,409);
  assert.equal((await f.request('me',2,'audio-sequence-gap')).status,409);
  assert.equal((await f.request('me',1,'audio-too-fast',{body:Buffer.alloc(32000)})).status,429);
  f.advance(1000);
  assert.equal((await f.request('me',1,'audio-paced-next',{body:Buffer.alloc(32000)})).status,200);
  assert.equal((await f.request('them',0,'audio-other-source',{body:Buffer.alloc(32000)})).status,200);
});

test('both pending audio channels cancel across rapid pause/resume and same-channel overlap is rejected',async t=>{
  let started=0,aborted=0;
  let ready!:()=>void;const both=new Promise<void>(resolve=>{ready=resolve;});
  const f=await audioFixture(t,{async transcribe(_pcm,_channel,signal){
    if(++started===2)ready();
    try{await setTimeout(5000,undefined,{signal});}catch{if(signal.aborted)aborted++;}
    return 'must-not-be-delivered';
  }});
  const pending=[f.request('me',0,'audio-pending-me'),f.request('them',0,'audio-pending-them')];
  await both;
  assert.equal((await f.request('me',1,'audio-overlap-me')).status,409);
  const paused=await f.billing.act('alice',f.active.session.id,'pause','audio-pause');
  await f.billing.act('alice',f.active.session.id,'resume','audio-resume',undefined,paused.session.command_version);
  for(const response of await Promise.all(pending)){
    assert.equal(response.status,409);const text=await response.text();assert(!text.includes('must-not-be-delivered'));
  }
  assert.equal(aborted,2);
  assert.equal((await f.pool.query("SELECT count(*)::integer AS count FROM assistant.audio_requests WHERE state='cancelled'")).rows[0].count,2);
});

test('audio provider failures and transcript limits return sanitized errors and release slots',async t=>{
  let calls=0;
  const f=await audioFixture(t,{async transcribe(){if(++calls===1)throw new Error('private-provider-secret');return 'x'.repeat(2001);}});
  const failed=await f.request('me',0,'audio-provider-fail');assert.equal(failed.status,503);
  assert(!(await failed.text()).includes('private-provider-secret'));
  assert.equal((await f.request('me',1,'audio-output-limit')).status,413);
  assert.equal((await f.pool.query("SELECT count(*)::integer AS count FROM assistant.audio_requests WHERE state='running'")).rows[0].count,0);
});

test('audio deadline and lease expiry abort stalled adapters without late output',async t=>{
  let ready!:()=>void,aborted=false;
  const started=new Promise<void>(resolve=>{ready=resolve;});
  const f=await audioFixture(t,{async transcribe(_pcm,_channel,signal){
    ready();try{await setTimeout(5000,undefined,{signal});}catch{aborted=signal.aborted;}return 'late-private-audio';
  }});
  const pending=f.request('me',0,'audio-timeout');await started;f.advance(2001);
  const response=await pending;assert.equal(response.status,408);assert(aborted);
  assert(!(await response.text()).includes('late-private-audio'));
  f.advance(15001);
  assert.equal((await f.request('them',0,'audio-after-expiry')).status,409);
});

test('audio disconnect aborts upstream work and terminates running metadata',async t=>{
  let ready!:()=>void,aborted=false;const started=new Promise<void>(resolve=>{ready=resolve;});
  const f=await audioFixture(t,{async transcribe(_pcm,_channel,signal){
    ready();try{await setTimeout(5000,undefined,{signal});}catch{aborted=signal.aborted;}return 'late';
  }});
  const controller=new AbortController();
  const pending=f.request('me',0,'audio-disconnect',{signal:controller.signal});
  await started;controller.abort();await assert.rejects(pending);
  for(let i=0;i<30;i++){
    const row=(await f.pool.query("SELECT state FROM assistant.audio_requests WHERE operation_key='audio-disconnect'")).rows[0];
    if(row.state==='cancelled')break;
    await setTimeout(10);
  }
  assert(aborted);
  assert.equal((await f.pool.query("SELECT state FROM assistant.audio_requests WHERE operation_key='audio-disconnect'")).rows[0].state,'cancelled');
});

test('audio minute budget is shared by channels and cannot reset by opening another session',async t=>{
  const f=await audioFixture(t);
  for(let i=0;i<120;i++){
    const id=await f.store.claim('alice',f.active.session.id,i%2?'me':'them',Math.floor(i/2),`audio-budget-${i}`,Buffer.alloc(2),f.active.session.command_version);
    await f.store.finish(id,'completed');
  }
  await assert.rejects(f.store.claim('alice',f.active.session.id,'me',60,'audio-over-budget',Buffer.alloc(2),f.active.session.command_version),/audio_budget_exhausted/);
  await f.billing.act('alice',f.active.session.id,'stop','audio-stop-budget');
  const p=await f.billing.prepare('alice','audio-restart');
  const active=await f.billing.act('alice',p.session.id,'activate','audio-restart-active');
  await assert.rejects(f.store.claim('alice',active.session.id,'me',0,'audio-reset-bypass',Buffer.alloc(2),active.session.command_version),/audio_budget_exhausted/);
});

test('audio session budget persists when rolling-minute usage is below its limit',async t=>{
  const f=await audioFixture(t);let active=f.active;
  for(let i=0;i<240;i++){
    const id=await f.store.claim('alice',active.session.id,'me',i,`audio-session-${i}`,Buffer.alloc(2),active.session.command_version);
    await f.store.finish(id,'completed');
    if(i%10===9){f.advance(6000);active=await f.billing.act('alice',active.session.id,'heartbeat',`audio-heartbeat-${i}`,undefined,active.session.command_version);}
  }
  await assert.rejects(f.store.claim('alice',active.session.id,'me',240,'audio-session-limit',Buffer.alloc(2),active.session.command_version),/audio_budget_exhausted/);
});

test('audio recovery scopes next sequences to the owner and expires lost-server slots without replay',async t=>{
  const f=await audioFixture(t);
  const id=await f.store.claim('alice',f.active.session.id,'me',0,'audio-lost-server',Buffer.alloc(320),f.active.session.command_version);
  const reopened=new PostgresAudioRelay(f.pool,f.billing);
  assert.equal((await reopened.status('alice',f.active.session.id)).channels[0].running,true);
  await assert.rejects(reopened.status('bob',f.active.session.id),/session_not_found/);
  f.advance(2001);
  const recovered=await reopened.status('alice',f.active.session.id);
  assert.deepEqual(recovered.channels,[{channel:'me',next_sequence:1,running:false},{channel:'them',next_sequence:0,running:false}]);
  assert.equal(await reopened.finish(id,'completed'),false);
  await assert.rejects(reopened.claim('alice',f.active.session.id,'me',0,'audio-lost-server',Buffer.alloc(320),f.active.session.command_version),/audio_already_processed/);
  assert.equal((await f.request('me',1,'audio-after-recovery')).status,200);
});
