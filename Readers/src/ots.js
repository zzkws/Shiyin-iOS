// Strict OpenTimestamps Bitcoin profile. Re-evaluate from the signed document
// on every read. Untrusted receipts cannot supply a URL outside this list.
import {inspectHeader,completeHeaders} from './headers.js';
import {unhex,hex,decode,bytes,b64,sha,concat,equal} from './protocol.js';
import {fetchBytes,getText,NetError,auditError} from './http.js';
import {calendars,accept} from './calendar.js';
export {calendars} from './calendar.js';
export const providers=['https://mempool.space/api','https://blockstream.info/api'];
const magic=unhex('004f70656e54696d657374616d7073000050726f6f6600bf89e2e884e892940108');
const pending='83dfe30d2ef90c8e',bitcoin='0588960d73d71901';
const bad=()=>{throw new NetError('时间证明格式无效',409);};
class Cursor{
  constructor(a){this.a=a;this.pos=0;}
  take(n){
    if(n<0||this.pos+n>this.a.length)bad();
    const i=this.pos;this.pos+=n;
    return this.a.slice(i,this.pos);
  }
  one(){return this.take(1)[0];}
  variable(){
    let n=0;
    for(let i=0;i<5;i++){
      const v=this.one();n+=(v&127)*2**(7*i);
      if(v<128){if(i&&v===0)bad();return n;}
    }
    bad();
  }
  chunk(max=4096){const n=this.variable();if(n>max)bad();return this.take(n);}
  end(){if(this.pos!==this.a.length)bad();}
}
export const calendarNames=['Alice','Bob','Finney'];
export const calendarTitle=server=>calendarNames[calendars.indexOf(server)]||'未识别的回执';
export async function evaluate(raw,digest,withTrace=false){
  if(raw.length>32768||digest.length!==32)bad();
  const cursor=new Cursor(raw);
  let steps=0;
  const results=[];
  async function node(msg,path,depth,stepsTaken){
    if(depth>160||msg.length>4096)bad();
    let another;
    do{
      if(++steps>320||results.length>=16)bad();
      let tag=cursor.one();
      another=tag===0xff;
      if(another)tag=cursor.one();
      const start=cursor.pos-1;
      if(tag===0){
        const type=hex(cursor.take(8));
        const payload=new Cursor(cursor.chunk(1024));
        const data=concat(path,raw.slice(start,cursor.pos));
        if(type===bitcoin){
          const height=payload.variable();payload.end();
          if(!height||height>10000000||msg.length!==32)bad();
          results.push({kind:'block',height,msg,data,steps:stepsTaken});
        }else if(type===pending){
          const server=decode(payload.chunk(200));payload.end();
          if(!calendars.includes(server)||!msg.length||msg.length>128)bad();
          results.push({kind:'pending',server,msg,path,data,steps:stepsTaken});
        }
      }else{
        let next,part;
        if(tag===8)next=await sha(msg);
        else if(tag===0xf0||tag===0xf1){
          part=cursor.chunk();
          if(!part.length||msg.length+part.length>4096)bad();
          next=tag===0xf0?concat(msg,part):concat(part,msg);
        }else if(tag===0xf2)next=msg.slice().reverse();
        else if(tag===0xf3)next=new TextEncoder().encode(hex(msg));
        else bad();
        const step={tag,size:next.length};
        if(withTrace){step.after=next;if(part)step.part=part;}
        if(tag===8)step.hash=hex(next);
        await node(next,concat(path,raw.slice(start,cursor.pos)),depth+1,[...stepsTaken,step]);
      }
    }while(another);
  }
  await node(digest,new Uint8Array(),0,[]);
  cursor.end();
  if(!results.length)bad();
  return results;
}
export function detached(r,stamp=r.proof||r.stamps[0]){
  if(!stamp)throw Error('尚未收到时间戳回执');
  return concat(magic,unhex(r.id),bytes(stamp));
}
// One POST per explicit submission. An existing receipt or proof can
// only be queried. A different calendar is used only on an explicit retry.
export async function submitOnce(r,attempt=0){
  if(r.stamps?.length)return r.stamps[0];
  if(r.proof||!Number.isSafeInteger(attempt)||attempt<0)bad();
  return stamp(r,calendars[[1,0,2][attempt%3]]);
}
async function stamp(r,server){
  if(!calendars.includes(server))bad();
  const digest=unhex(r.id);
  const raw=await fetchBytes(server+'/digest',{method:'POST',body:digest,headers:{'Accept':'application/vnd.opentimestamps.v1'}},14000,4096);
  const result=(await evaluate(raw,digest)).find(x=>x.kind==='pending'&&x.server===server);
  if(!result)bad();
  return b64(result.data);
}
// A 404 may carry a batch advisory. Some providers omit cross-origin
// headers for errors, so this is optional. It can never advance the proof.
export function announced(raw){
  if(raw.length>256)return null;
  let text;try{text=decode(raw).trim();}catch{return null;}
  const m=/^Timestamped by transaction ([0-9a-f]{64}); waiting for ([1-9]\d{0,2}) confirmations$/.exec(text);
  if(!m||Number(m[2])>144)return null;
  return {txid:m[1],target:Number(m[2])};
}
async function lookupBatch(raw,name,onStep){
  const entry=announced(raw);if(!entry)return null;
  const reports=await Promise.allSettled(providers.map(async g=>{
    const status=JSON.parse(await getText(g+'/tx/'+entry.txid+'/status',{},7000,1200));
    const source=new URL(g).hostname;
    if(status.confirmed===false&&!status.block_height&&!status.block_hash)return {height:null,hash:null,confirmations:0,source};
    const h=status.block_height;
    if(status.confirmed!==true||!Number.isSafeInteger(h)||h<1||h>10000000||!/^[0-9a-f]{64}$/.test(status.block_hash))throw new Error();
    const tip=Number(await getText(g+'/blocks/tip/height',{},6000,32));
    if(!Number.isSafeInteger(tip)||tip<h||tip>10000000)throw new Error();
    return {height:h,hash:status.block_hash,confirmations:tip-h+1,source};
  }));
  const ok=reports.filter(x=>x.status==='fulfilled').map(x=>x.value);
  if(!ok.length||ok.some(o=>o.height!==ok[0].height||o.hash!==ok[0].hash)){
    onStep({phase:'batchUnknown',conflict:ok.length>0});
    return null;
  }
  return {...entry,name,height:ok[0].height,hash:ok[0].hash,confirmations:Math.min(...ok.map(x=>x.confirmations)),sources:ok.map(x=>x.source)};
}
async function upgrade(p,digest,onStep){
  const key=hex(p.msg);
  const onMissing=async raw=>{
    const batch=await lookupBatch(raw,calendarTitle(p.server),onStep);
    if(batch)onStep({phase:'batch',batch});
  };
  const tail=await fetchBytes(p.server+'/timestamp/'+key,{redirect:'manual',headers:{'Accept':accept}},11500,28500,onMissing);
  const nodes=await evaluate(concat(p.path,tail),digest);
  const proof=nodes.find(x=>x.kind==='block');
  if(!proof)throw new NetError('等待比特币区块确认',404);
  return proof;
}
export async function matchHeader(proof,header,hash){
  if(header.length!==80||hash!==hex((await sha(await sha(header))).reverse())||!equal(header.slice(36,68),proof.msg))
    throw new NetError(auditError,409);
  const time=new DataView(header.buffer,header.byteOffset,80).getUint32(68,true);
  return {height:proof.height,hash,time:new Date(1000*time).toISOString()};
}
async function atProvider(proof,g){
  const [hash,tip]=await Promise.all([
    getText(g+'/block-height/'+proof.height,{},11000,128),
    getText(g+'/blocks/tip/height',{},11000,32)
  ]);
  if(!/^[a-f0-9]{64}$/.test(hash)||!/^\d+$/.test(tip)||Number(tip)<proof.height)throw Error('区块高度不可用');
  const header=unhex(await getText(g+'/block/'+hash+'/header',{},11000,256));
  try{await inspectHeader(hex(header),proof.height);}catch{throw new NetError(auditError,409);}
  return {...await matchHeader(proof,header,hash),confirmations:Number(tip)-proof.height+1,
    provider:new URL(g).hostname,header:hex(header),headerRoot:hex(header.slice(36,68).reverse())};
}
export async function checkBlock(proof,local){
  const outcomes=await Promise.allSettled(providers.map(g=>atProvider(proof,g)));
  if(outcomes.some(o=>o.reason?.status===409))throw new NetError(auditError,409);
  const ok=outcomes.filter(o=>o.status==='fulfilled').map(o=>o.value);
  if(!ok.length)throw new NetError('暂时无法获取比特币区块头');
  if(ok.some(o=>o.hash!==ok[0].hash))throw new NetError('区块源暂时不一致，请稍后重试',409);
  const summary=outline(proof);
  const info={...ok[0],sources:ok.length,providers:ok.map(x=>x.provider),confirmations:Math.min(...ok.map(o=>o.confirmations)),
    proof:b64(proof.data),root:hex(proof.msg.slice().reverse()),hashCount:summary.hashCount,steps:summary.steps};
  if(local&&(local.height!==info.height||local.hash!==info.hash||local.header!==info.header))throw new NetError(auditError,409);
  const extra=completeHeaders(info);
  // A candidate transaction is only presented if a Bitcoin index independently
  // places that exact txid in the very same block whose header was checked.
  if(summary.candidate){
    const matches=await Promise.allSettled(providers.map(async g=>{
      const status=JSON.parse(await getText(g+'/tx/'+summary.candidate+'/status',{},6500,1200));
      return status.confirmed===true&&status.block_hash===info.hash&&status.block_height===info.height;
    }));
    if(matches.some(x=>x.value===true)){info.txid=summary.candidate;info.levels=summary.levels;}
  }
  await extra;
  if(info.successors&&local?.successors&&info.successors.some((v,i)=>v!==local.successors[i]))
    throw new NetError('凭证中的后续区块与主网不一致',409);
  return info;
}
// Count operations along one *selected* branch, never across unrelated leaves.
export function outline(p){
  const a=p.steps||[];
  const summary={steps:a.length,hashCount:a.filter(s=>s.tag===8).length};
  let j=a.length-1,levels=0;
  while(j>=2&&a[j].tag===8&&a[j-1].tag===8&&[240,241].includes(a[j-2].tag)&&a[j-2].size===64){
    levels++;j-=3;
  }
  if(j>=2&&a[j].tag===8&&a[j-1].tag===8&&a[j-2].size>=70&&a[j].hash){
    summary.candidate=hex(unhex(a[j].hash).reverse());summary.levels=levels;
  }
  return summary;
}
// The public calendar's 44-byte lookup message is derived by the last
// three operations. It is not the entire receipt, nor a Bitcoin timestamp.
// Accept other valid OTS layouts, but never infer their fields from length.
export function receiptParts(p){
  const steps=p?.steps,n=steps?.length||0,m=p?.msg;
  if(p?.kind!=='pending'||n<3||!(m instanceof Uint8Array)||m.length!==44||
    steps[n-3].tag!==8||steps[n-3].size!==32||steps[n-3].hash!==hex(m.slice(4,36))||
    steps[n-2].tag!==0xf1||steps[n-2].size!==36||steps[n-1].tag!==0xf0||steps[n-1].size!==44)return null;
  const seconds=new DataView(m.buffer,m.byteOffset,44).getUint32(0,false);
  return {step:n-2,seconds,indexHex:hex(m.slice(0,4)),root:hex(m.slice(4,36)),code:hex(m.slice(36))};
}
export async function receiptInfo(r){
  return Promise.all(r.stamps.map(async s=>{
    try{
      const p=(await evaluate(bytes(s,4096),unhex(r.id))).find(x=>x.kind==='pending');
      if(!p)bad();
      const parts=receiptParts(p);
      return {name:calendarTitle(p.server),url:p.server,message:hex(p.msg),calendarAt:parts?parts.seconds*1000:null,...outline(p)};
    }catch{return {name:'回执无法解析',bad:true};}
  }));
}
export async function findBitcoinPath(r,onStep=()=>{}){
  const digest=unhex(r.id);
  if(r.proof){
    const node=(await evaluate(bytes(r.proof),digest)).find(x=>x.kind==='block');
    if(!node)bad();
    onStep({phase:'path',height:node.height,root:hex(node.msg.slice().reverse()),...outline(node)});
    return node;
  }
  if(!r.stamps.length)throw new NetError('尚无时间戳回执');
  const attempts=r.stamps.map(async s=>{
    const ps=await evaluate(bytes(s,4096),digest);
    const p=ps.find(x=>x.kind==='pending');
    if(!p)bad();
    try{
      const result=await upgrade(p,digest,onStep);
      onStep({phase:'calendar',name:calendarTitle(p.server),outcome:'已返回证明'});
      return result;
    }catch(err){
      onStep({phase:'calendar',name:calendarTitle(p.server),outcome:err.status===404?'未返回证明':err.status===409?'回执异常':'暂未查到'});
      throw err;
    }
  });
  let proof;
  try{proof=await Promise.any(attempts);}catch(e){
    const errors=e.errors||[];
    if(errors.some(v=>v.status===404))return null;
    if(errors.some(v=>v.status===409))bad();
    throw new NetError('暂时无法连接时间戳服务');
  }
  onStep({phase:'path',height:proof.height,root:hex(proof.msg.slice().reverse()),...outline(proof)});
  return proof;
}
export async function readBitcoin(r,onStep=()=>{}){
  const proof=await findBitcoinPath(r,onStep);
  return proof?checkBlock(proof,r.localHeader):null;
}

