import {createHmac,timingSafeEqual} from 'node:crypto';

export class PaymentError extends Error {
  status:number;code:string;
  constructor(status:number,code:string){super(code);this.status=status;this.code=code;}
}
export type SubscriptionPlan={plan_id:string;amount:number;currency:string;included_seconds:number;total_count:number};
export type CheckoutRecord=SubscriptionPlan & {id:string;user_id:string;operation_key:string;
  state:string;provider_subscription:string|null;checkout_url:string|null;provider_status?:string;cancel_state?:string};
export function record(value:unknown):Record<string,unknown>{
  if(!value||typeof value!=='object'||Array.isArray(value))throw new PaymentError(422,'invalid_payment_data');
  return value as Record<string,unknown>;
}
export function resourceID(value:unknown,prefix:string):string{
  if(typeof value!=='string'||!new RegExp(`^${prefix}_[A-Za-z0-9]{1,80}$`).test(value))throw new PaymentError(422,'invalid_payment_data');
  return value;
}
export function checkoutURL(value:unknown):string{
  if(typeof value!=='string'||value.length>1024)throw new PaymentError(422,'invalid_checkout_url');
  let url:URL;try{url=new URL(value);}catch{throw new PaymentError(422,'invalid_checkout_url');}
  if(url.protocol!=='https:'||url.hostname!=='rzp.io'||url.port||url.username||url.password||url.hash||url.search||
    !/^\/rzp\/[A-Za-z0-9_-]+$/.test(url.pathname))throw new PaymentError(422,'invalid_checkout_url');
  return url.toString();
}
export interface SubscriptionGateway {
  create(order:CheckoutRecord):Promise<{id:string;url:string}>;
  charge(subscription:string,payment:string):Promise<{subscription:Record<string,unknown>;payment:Record<string,unknown>;invoice:Record<string,unknown>}>;
  recover?(order:CheckoutRecord):Promise<Record<string,unknown>|null>;
  cancel?(subscription:string):Promise<Record<string,unknown>>;
  refund?(payment:string,amount:number,id:string):Promise<Record<string,unknown>>;
  refundStatus?(payment:string,id:string):Promise<Record<string,unknown>|null>;
}
export class RazorpayTestGateway implements SubscriptionGateway {
  private keyID:string;private secret:string;private allowed:boolean;private fetcher:typeof fetch;
  constructor(options:{keyID:string;secret:string;authorized?:boolean;fetcher?:typeof fetch}){
    if(!/^rzp_test_[A-Za-z0-9]{4,80}$/.test(options.keyID)||!/^[A-Za-z0-9_-]{8,256}$/.test(options.secret))throw new Error('Invalid Razorpay test credentials.');
    this.keyID=options.keyID;this.secret=options.secret;this.allowed=options.authorized===true;this.fetcher=options.fetcher??fetch;
  }
  private async request(path:string,signal:AbortSignal,body?:unknown){
    if(!this.allowed)throw new PaymentError(503,'payment_calls_disabled');
    try{
      signal.throwIfAborted();
      const response=await this.fetcher('https://api.razorpay.com/v1/'+path,{method:body?'POST':'GET',redirect:'error',signal,
        headers:{authorization:'Basic '+Buffer.from(this.keyID+':'+this.secret).toString('base64'),accept:'application/json',
          ...(body?{'content-type':'application/json'}:{})},...(body?{body:JSON.stringify(body)}:{})});
      if(!response.ok||!response.headers.get('content-type')?.toLowerCase().startsWith('application/json')||!response.body)throw new PaymentError(503,'payment_provider_unavailable');
      const reader=response.body.getReader();const chunks:Uint8Array[]=[];let size=0;
      try{while(true){const item=await reader.read();if(item.done)break;size+=item.value.length;
        if(size>65_536)throw new PaymentError(503,'payment_provider_unavailable');chunks.push(item.value);}}
      finally{await reader.cancel().catch(()=>{});reader.releaseLock();}
      return record(JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(Buffer.concat(chunks))));
    }catch{throw new PaymentError(503,'payment_provider_unavailable');}
  }
  async create(order:CheckoutRecord){
    const signal=AbortSignal.timeout(7000);
    const plan=await this.request('plans/'+resourceID(order.plan_id,'plan'),signal);
    const item=record(plan.item);
    if(plan.id!==order.plan_id||plan.period!=='monthly'||plan.interval!==1||item.amount!==order.amount||item.currency!==order.currency){
      throw new PaymentError(422,'payment_plan_mismatch');
    }
    // Subscriptions create has no assumed idempotency support: never retry this POST.
    const value=await this.request('subscriptions',signal,{plan_id:order.plan_id,total_count:order.total_count,quantity:1,
      customer_notify:false,notes:{assistant_checkout_id:order.id}});
    if(value.plan_id!==order.plan_id||value.quantity!==1||value.total_count!==order.total_count||
       record(value.notes).assistant_checkout_id!==order.id||value.status!=='created')throw new PaymentError(503,'payment_provider_unavailable');
    return {id:resourceID(value.id,'sub'),url:checkoutURL(value.short_url)};
  }
  async charge(subscription:string,payment:string){
    const signal=AbortSignal.timeout(7000);
    const responses=await Promise.allSettled([
      this.request('subscriptions/'+resourceID(subscription,'sub'),signal),
      this.request('payments/'+resourceID(payment,'pay'),signal)]);
    for(const response of responses)if(response.status==='rejected')throw new PaymentError(503,'payment_provider_unavailable');
    const sub=(responses[0] as PromiseFulfilledResult<Record<string,unknown>>).value;
    const paid=(responses[1] as PromiseFulfilledResult<Record<string,unknown>>).value;
    const invoice=await this.request('invoices/'+resourceID(paid.invoice_id,'inv'),signal);
    return {subscription:sub,payment:paid,invoice};
  }
  async recover(order:CheckoutRecord){
    const signal=AbortSignal.timeout(7000);
    if(order.provider_subscription)return this.request('subscriptions/'+resourceID(order.provider_subscription,'sub'),signal);
    // Bounded search of provider records after an unknown non-idempotent create.
    const matches:Record<string,unknown>[]=[];
    for(let skip=0;skip<1000;skip+=100){
      const page=await this.request(`subscriptions?count=100&skip=${skip}`,signal);
      if(!Array.isArray(page.items)||page.items.length>100)throw new PaymentError(503,'payment_recovery_required');
      for(const item of page.items){const value=record(item);if(value.notes&&typeof value.notes==='object'&&!Array.isArray(value.notes)&&record(value.notes).assistant_checkout_id===order.id)matches.push(value);}
      if(page.items.length<100){if(matches.length>1)throw new PaymentError(409,'ambiguous_subscription');return matches[0]??null;}
    }
    throw new PaymentError(503,'payment_recovery_required');
  }
  async cancel(subscription:string){
    return this.request('subscriptions/'+resourceID(subscription,'sub')+'/cancel',AbortSignal.timeout(7000),{cancel_at_cycle_end:false});
  }
  async refund(payment:string,amount:number,id:string){
    return this.request('payments/'+resourceID(payment,'pay')+'/refund',AbortSignal.timeout(7000),{
      amount,speed:'normal',receipt:id,notes:{assistant_refund_id:id}});
  }
  async refundStatus(payment:string,id:string){
    const page=await this.request('payments/'+resourceID(payment,'pay')+'/refunds?count=100',AbortSignal.timeout(7000));
    if(!Array.isArray(page.items)||page.items.length>=100)throw new PaymentError(503,'payment_recovery_required');
    const matches=page.items.map(record).filter(value=>value.receipt===id&&value.notes&&record(value.notes).assistant_refund_id===id);
    if(matches.length>1)throw new PaymentError(409,'ambiguous_refund');return matches[0]??null;
  }
}

export type RazorpayConfiguration={gateway:SubscriptionGateway;plan:SubscriptionPlan;webhookSecret:string;accountID:string;refundsEnabled?:boolean};
export function razorpayConfiguration(env:NodeJS.ProcessEnv,mode:string):RazorpayConfiguration|undefined{
  if(env.ASSISTANT_RAZORPAY_TEST_ENABLED===undefined||env.ASSISTANT_RAZORPAY_TEST_ENABLED==='false')return undefined;
  if(env.ASSISTANT_RAZORPAY_TEST_ENABLED!=='true'||mode!=='local-supabase'||env.ASSISTANT_ALLOW_RAZORPAY_TEST_CALLS!=='true')throw new Error('Razorpay test mode requires verified auth and explicit test-call configuration.');
  const plan={plan_id:env.ASSISTANT_SUBSCRIPTION_PLAN_ID??'',amount:Number(env.ASSISTANT_SUBSCRIPTION_AMOUNT),
    currency:env.ASSISTANT_SUBSCRIPTION_CURRENCY??'',included_seconds:Number(env.ASSISTANT_SUBSCRIPTION_SECONDS),
    total_count:Number(env.ASSISTANT_SUBSCRIPTION_CYCLES)};
  resourceID(plan.plan_id,'plan');
  if(!Number.isSafeInteger(plan.amount)||plan.amount<1||plan.amount>100_000_000||!/^[A-Z]{3}$/.test(plan.currency)||
    !Number.isSafeInteger(plan.included_seconds)||plan.included_seconds<60||plan.included_seconds>86_400_000||
    !Number.isInteger(plan.total_count)||plan.total_count<1||plan.total_count>120||plan.total_count*plan.included_seconds>2_147_483_647||
    env.ASSISTANT_SUBSCRIPTION_ROLLOVER!=='accumulate')throw new Error('Configure a single test subscription, monthly billing and explicit accumulate policy.');
  const webhookSecret=env.RAZORPAY_TEST_WEBHOOK_SECRET??'';
  if(!/^[A-Za-z0-9_-]{16,256}$/.test(webhookSecret))throw new Error('Invalid test webhook secret.');
  const accountID=resourceID(env.RAZORPAY_TEST_ACCOUNT_ID,'acc');
  const gateway=new RazorpayTestGateway({keyID:env.RAZORPAY_TEST_KEY_ID??'',secret:env.RAZORPAY_TEST_KEY_SECRET??'',authorized:true});
  if(env.ASSISTANT_TEST_REFUND_POLICY!==undefined&&env.ASSISTANT_TEST_REFUND_POLICY!=='full_unused')throw new Error('Unknown test refund policy.');
  return {gateway,plan,webhookSecret,accountID,refundsEnabled:env.ASSISTANT_TEST_REFUND_POLICY==='full_unused'};
}

export function verifyRazorpayEvent(raw:Buffer,signature:unknown,eventID:unknown,secret:string,accountID:string,now=Date.now()){
  if(raw.length===0||raw.length>262_144||typeof signature!=='string'||!/^[a-f0-9]{64}$/.test(signature)||
    typeof eventID!=='string'||!/^[A-Za-z0-9_-]{1,128}$/.test(eventID))throw new PaymentError(400,'invalid_webhook');
  const expected=createHmac('sha256',secret).update(raw).digest();
  if(!timingSafeEqual(expected,Buffer.from(signature,'hex')))throw new PaymentError(400,'invalid_webhook');
  try{
    const value=record(JSON.parse(new TextDecoder('utf-8',{fatal:true}).decode(raw)));
    // Razorpay signatures do not include a timestamp; retain valid delayed retries.
    if(value.entity!=='event'||value.account_id!==accountID||typeof value.event!=='string'||
      !/^[a-z._]{1,100}$/.test(value.event)||!Number.isSafeInteger(value.created_at)||
      Number(value.created_at)<=0||Number(value.created_at)>Math.floor(now/1000)+300)throw new Error();
    return {id:eventID,type:value.event,payload:value.payload};
  }catch{throw new PaymentError(400,'invalid_webhook');}
}
