import {BillingError} from './billing.ts';

export type ProviderContext={resume?:string;job?:string;image_jpeg?:string};
export function validateContext(value:unknown):ProviderContext|undefined{
  if(value===undefined)return undefined;
  if(!value||typeof value!=='object'||Array.isArray(value))throw new BillingError(400,'invalid_context');
  const fields=value as Record<string,unknown>;
  if(Object.keys(fields).some(key=>!['resume','job','image_jpeg'].includes(key)))throw new BillingError(400,'invalid_context');
  const result:ProviderContext={};
  for(const key of ['resume','job'] as const){
    const text=fields[key];if(text===undefined)continue;
    if(typeof text!=='string'||text.length>2000)throw new BillingError(400,'context_limit');
    if(text.trim())result[key]=text;
  }
  if(fields.image_jpeg!==undefined){
    if(typeof fields.image_jpeg!=='string'||fields.image_jpeg.length>699_052||fields.image_jpeg.length%4!==0||!/^[A-Za-z0-9+/]*={0,2}$/.test(fields.image_jpeg))throw new BillingError(400,'invalid_image');
    const bytes=Buffer.from(fields.image_jpeg,'base64');
    if(bytes.length<12||bytes.length>524_288||bytes.toString('base64')!==fields.image_jpeg||bytes.readUInt16BE(0)!==0xffd8||bytes.readUInt16BE(bytes.length-2)!==0xffd9)throw new BillingError(400,'invalid_image');
    let offset=2,dimensions=false,scan=false;
    while(offset+4<bytes.length){
      if(bytes[offset++]!==0xff)break;
      while(bytes[offset]===0xff)offset++;
      const marker=bytes[offset++];
      if(marker===0xda){scan=offset+2<=bytes.length&&bytes.readUInt16BE(offset)>=6&&offset+bytes.readUInt16BE(offset)<bytes.length-2;break;}
      if(marker===0xd9)break;
      if(marker===0x01||marker>=0xd0&&marker<=0xd8)continue;
      if(offset+2>bytes.length)break;const length=bytes.readUInt16BE(offset);
      if(length<2||offset+length>bytes.length)break;
      if([0xc0,0xc1,0xc2].includes(marker)){
        if(length<8)break;
        const h=bytes.readUInt16BE(offset+3),w=bytes.readUInt16BE(offset+5),channels=bytes[offset+7];
        if(!w||!h||w>1568||h>1568||![1,3].includes(channels)||bytes[offset+2]!==8)throw new BillingError(400,'image_dimensions');
        dimensions=true;
      }
      offset+=length;
    }
    if(!dimensions||!scan)throw new BillingError(400,'invalid_image');
    result.image_jpeg=fields.image_jpeg;
  }
  return Object.keys(result).length?result:undefined;
}
