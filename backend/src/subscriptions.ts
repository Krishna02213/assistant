import {createHash} from 'node:crypto';
import type {Pool,PoolClient} from 'pg';
import {PaymentError,checkoutURL,record,resourceID,verifyRazorpayEvent} from './razorpay.ts';
import type {CheckoutRecord,RazorpayConfiguration} from './razorpay.ts';

export class PostgresSubscriptions {
  private pool:Pool;private config:RazorpayConfiguration;
  constructor(pool:Pool,config:RazorpayConfiguration){this.pool=pool;this.config=config;}
  private async transaction<T>(work:(client:PoolClient)=>Promise<T>){
    const client=await this.pool.connect();
    try{await client.query('BEGIN');const value=await work(client);await client.query('COMMIT');return value;}
    catch(error){await client.query('ROLLBACK');throw error;}finally{client.release();}
  }
  private async owner(client:PoolClient,user:string,session?:string){
    const account=await client.query('SELECT status FROM assistant.accounts WHERE user_id=$1 FOR UPDATE',[user]);
    if(!account.rowCount||account.rows[0].status!=='active')throw new PaymentError(403,'account_disabled');
    if(session&&(await client.query('SELECT 1 FROM assistant.revoked_auth_sessions WHERE user_id=$1 AND session_id=$2',[user,session])).rowCount)throw new PaymentError(401,'session_revoked');
  }
  private view(order?:CheckoutRecord){
    return {test_mode:true,plan:{...this.config.plan,interval:'monthly',rollover:'accumulate'},
      checkout:order?{id:order.id,state:order.state,url:order.checkout_url}:null};
  }
  async current(user:string){
    const row=(await this.pool.query<CheckoutRecord>('SELECT * FROM assistant.subscription_checkouts WHERE user_id=$1',[user])).rows[0];
    // Existing accounts see the exact purchased plan snapshot after config changes.
    return {...this.view(row),...(row?{plan:{plan_id:row.plan_id,amount:row.amount,currency:row.currency,
      included_seconds:row.included_seconds,total_count:row.total_count,interval:'monthly',rollover:'accumulate'}}:{})};
  }
  async checkout(user:string,key:string,session?:string){
    if(!/^[A-Za-z0-9._:-]{8,128}$/.test(key))throw new PaymentError(400,'invalid_idempotency_key');
    const decision=await this.transaction(async client=>{
      await this.owner(client,user,session);
      const old=(await client.query<CheckoutRecord>('SELECT * FROM assistant.subscription_checkouts WHERE user_id=$1',[user])).rows[0];
      if(old){
        if(old.operation_key!==key)throw new PaymentError(409,'subscription_already_exists');
        if(!old.checkout_url)throw new PaymentError(409,'checkout_needs_recovery');
        return {order:old,create:false};
      }
      const plan=this.config.plan;
      const row=await client.query<CheckoutRecord>(`INSERT INTO assistant.subscription_checkouts
        (user_id,operation_key,plan_id,amount,currency,included_seconds,total_count) VALUES($1,$2,$3,$4,$5,$6,$7) RETURNING *`,
        [user,key,plan.plan_id,plan.amount,plan.currency,plan.included_seconds,plan.total_count]);
      return {order:row.rows[0],create:true};
    });
    if(!decision.create)return this.current(user);
    // The durable creating row precedes the non-idempotent provider POST. A crash or
    // unknown result cannot trigger a second subscription creation on retry.
    let created:{id:string;url:string};
    try{created=await this.config.gateway.create(decision.order);resourceID(created.id,'sub');checkoutURL(created.url);}
    catch{throw new PaymentError(503,'checkout_needs_recovery');}
    await this.transaction(async client=>{
      const updated=await client.query(`UPDATE assistant.subscription_checkouts SET provider_subscription=$2,checkout_url=$3,
        state=CASE WHEN state='creating' THEN 'checkout_open' ELSE state END
        WHERE id=$1 AND (provider_subscription IS NULL OR provider_subscription=$2) RETURNING id`,[decision.order.id,created.id,created.url]);
      if(!updated.rowCount)throw new PaymentError(409,'subscription_conflict');
    });
    return this.current(user);
  }
  async webhook(raw:Buffer,signature:unknown,eventID:unknown){
    const event=verifyRazorpayEvent(raw,signature,eventID,this.config.webhookSecret,this.config.accountID);
    const hash=createHash('sha256').update(raw).digest('hex');
    const old=(await this.pool.query('SELECT payload_hash FROM assistant.payment_events WHERE event_id=$1',[event.id])).rows[0];
    if(old){if(old.payload_hash!==hash)throw new PaymentError(409,'payment_event_conflict');return {received:true,duplicate:true};}
    if(event.type!=='subscription.charged'){
      await this.transaction(async client=>{
        await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))',['payment-event/'+event.id]);
        const old=(await client.query('SELECT payload_hash FROM assistant.payment_events WHERE event_id=$1',[event.id])).rows[0];
        if(old&&old.payload_hash!==hash)throw new PaymentError(409,'payment_event_conflict');
        await client.query(`INSERT INTO assistant.payment_events(event_id,payload_hash,event_type,outcome) VALUES($1,$2,$3,'ignored') ON CONFLICT DO NOTHING`,[event.id,hash,event.type]);
      });
      return {received:true,ignored:true};
    }
    const payload=record(event.payload);
    const subscriptionID=resourceID(record(record(payload.subscription).entity).id,'sub');
    const paymentID=resourceID(record(record(payload.payment).entity).id,'pay');
    const verified=await this.config.gateway.charge(subscriptionID,paymentID);
    const sub=verified.subscription,payment=verified.payment,invoice=verified.invoice;
    const checkoutID=record(sub.notes).assistant_checkout_id;
    if(typeof checkoutID!=='string'||!/^[a-f0-9-]{36}$/.test(checkoutID))throw new PaymentError(422,'unrecognized_subscription');
    const order=(await this.pool.query<CheckoutRecord>('SELECT * FROM assistant.subscription_checkouts WHERE id=$1',[checkoutID])).rows[0];
    if(!order)throw new PaymentError(422,'unrecognized_subscription');
    const invoiceID=resourceID(invoice.id,'inv');
    const start=Number(invoice.billing_start),end=Number(invoice.billing_end);
    const lines=invoice.line_items;
    if(!Array.isArray(lines)||lines.length!==1)throw new PaymentError(422,'payment_plan_mismatch');
    const line=record(lines[0]);
    if(sub.entity!=='subscription'||payment.entity!=='payment'||invoice.entity!=='invoice'||sub.id!==subscriptionID||payment.id!==paymentID||sub.plan_id!==order.plan_id||sub.quantity!==1||sub.total_count!==order.total_count||
      (order.provider_subscription!==null&&order.provider_subscription!==subscriptionID)||invoice.subscription_id!==subscriptionID||
      invoice.payment_id!==paymentID||payment.invoice_id!==invoiceID||invoice.status!=='paid'||
      invoice.amount!==order.amount||invoice.amount_paid!==order.amount||invoice.amount_due!==0||invoice.currency!==order.currency||
      payment.amount!==order.amount||payment.currency!==order.currency||payment.status!=='captured'||
      ![true,1,'1'].includes(payment.captured as boolean|number|string)||payment.amount_refunded!==0||payment.refund_status!==null||
      typeof sub.customer_id!=='string'||!sub.customer_id||invoice.customer_id!==sub.customer_id||payment.customer_id!==sub.customer_id||
      typeof payment.order_id!=='string'||!payment.order_id||invoice.order_id!==payment.order_id||
      invoice.tax_amount!==0||line.type!=='plan'||line.quantity!==1||line.amount!==order.amount||line.currency!==order.currency||
      !Number.isSafeInteger(start)||!Number.isSafeInteger(end)||start<=0||end-start<27*86400||end-start>32*86400){
      throw new PaymentError(422,'payment_plan_mismatch');
    }
    return this.transaction(async client=>{
      // Same account/wallet lock order as session metering; grant and invoice/event
      // admission commit together. No separate grant transaction can partially win.
      await this.owner(client,order.user_id);
      await client.query('SELECT user_id FROM assistant.wallets WHERE user_id=$1 FOR UPDATE',[order.user_id]);
      await client.query('SELECT pg_advisory_xact_lock(hashtextextended($1,0))',['payment-event/'+event.id]);
      const old=(await client.query('SELECT payload_hash FROM assistant.payment_events WHERE event_id=$1',[event.id])).rows[0];
      if(old){if(old.payload_hash!==hash)throw new PaymentError(409,'payment_event_conflict');return {received:true,duplicate:true};}
      const current=(await client.query<CheckoutRecord>('SELECT * FROM assistant.subscription_checkouts WHERE id=$1 FOR UPDATE',[checkoutID])).rows[0];
      if(current.provider_subscription&&current.provider_subscription!==subscriptionID)throw new PaymentError(409,'subscription_conflict');
      const previous=(await client.query('SELECT * FROM assistant.subscription_invoices WHERE invoice_id=$1 OR payment_id=$2',[invoiceID,paymentID])).rows[0];
      let outcome='credited';
      if(previous){
        if(previous.invoice_id!==invoiceID||previous.payment_id!==paymentID||previous.checkout_id!==checkoutID||Number(previous.billing_start)!==start||Number(previous.billing_end)!==end)throw new PaymentError(409,'invoice_conflict');
        outcome='duplicate_invoice';
      }else{
        const overlap=await client.query(`SELECT 1 FROM assistant.subscription_invoices WHERE provider_subscription=$1 AND billing_start<$3 AND billing_end>$2`,[subscriptionID,start,end]);
        if(overlap.rowCount)throw new PaymentError(409,'billing_period_conflict');
        await client.query(`INSERT INTO assistant.subscription_invoices(invoice_id,payment_id,checkout_id,provider_subscription,billing_start,billing_end,included_seconds)
          VALUES($1,$2,$3,$4,$5,$6,$7)`,[invoiceID,paymentID,checkoutID,subscriptionID,start,end,order.included_seconds]);
        await client.query(`INSERT INTO assistant.credit_ledger(user_id,kind,available_delta,reserved_delta,reference)
          VALUES($1,'grant',$2,0,$3)`,[order.user_id,order.included_seconds,'razorpay-test/invoice/'+invoiceID]);
      }
      await client.query(`UPDATE assistant.subscription_checkouts SET provider_subscription=$2,state='credited' WHERE id=$1`,[checkoutID,subscriptionID]);
      await client.query('INSERT INTO assistant.payment_events(event_id,payload_hash,event_type,outcome) VALUES($1,$2,$3,$4)',[event.id,hash,event.type,outcome]);
      return {received:true,credited:outcome==='credited'};
    });
  }
}
