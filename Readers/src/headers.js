// All verification in this file up to checkedHeaders() is offline. A valid
// header proves work at its stated target, not membership of the best chain.
import {unhex,hex,sha,concat} from './protocol.js';
import {json} from './http.js';

export const required=6;
export const number=(n,lo=0,hi=10000000)=>Number.isSafeInteger(n)&&n>=lo&&n<=hi;
export const identity=x=>typeof x==='string'&&/^[0-9a-f]{64}$/.test(x);
const invalid=()=>{throw Error('比特币区块头不一致');};
const word=n=>{const b=new Uint8Array(4);if(!number(n,0,0xffffffff))invalid();
  new DataView(b.buffer).setUint32(0,n,true);return b;};

// The supported mainnet proof profile uses canonical, positive nBits with a
// target no easier than Bitcoin's proof-of-work limit. No chain selection.
export async function inspectHeader(header,height,previous){
  if(typeof header!=='string'||!/^[0-9a-f]{160}$/.test(header)||!number(height,1))invalid();
  const raw=unhex(header),v=new DataView(raw.buffer,raw.byteOffset,80);
  const degree=raw[75],mantissa=v.getUint32(72,true)&0xffffff;
  if(degree<3||degree>29||mantissa<0x8000||mantissa>=0x800000||(degree===29&&mantissa>0xffff))invalid();
  const target=new Uint8Array(32);
  target.set(raw.slice(72,75).reverse(),32-degree);
  const id=hex((await sha(await sha(raw))).reverse());
  if(id>hex(target))invalid();
  if(previous){
    if(hex(raw.slice(4,36).reverse())!==previous.id)invalid();
    // A mainnet difficulty change is possible only at a retarget boundary.
    if(height%2016!==0&&header.slice(144,152)!==previous.header.slice(144,152))invalid();
  }
  return {id,height,header,time:new Date(v.getUint32(68,true)*1000).toISOString()};
}
export async function checkSnapshot({height,hash,header,successors}){
  if(!identity(hash)||!number(height,1))invalid();
  if(successors!==undefined&&(!Array.isArray(successors)||successors.length!==required-1))invalid();
  const chain=[await inspectHeader(header,height)];
  if(chain[0].id!==hash)invalid();
  for(const next of successors||[])chain.push(await inspectHeader(next,height+chain.length,chain.at(-1)));
  return chain;
}
export async function checkedHeaders(entries,t){
  if(!identity(t.hash)||!number(t.height,1)||!number(t.reached,1,required)||
      !Array.isArray(entries)||entries.length<t.reached||entries.length>32)throw Error('区块记录不全');
  const result=[];
  for(const h of entries.slice(0,t.reached).reverse()){
    const {previousblockhash:prev,merkle_root:root,height,id}=h;
    if(height!==t.height+result.length||!identity(id)||!identity(prev)||!identity(root)||
       (result.length?prev!==result.at(-1).id:id!==t.hash))throw Error('区块未连续');
    const bytes=concat(word(h.version),unhex(prev).reverse(),unhex(root).reverse(),word(h.timestamp),word(h.bits),word(h.nonce));
    const row=await inspectHeader(hex(bytes),height,result.at(-1));
    if(row.id!==id)invalid();
    result.push(row);
  }
  return result;
}
export async function verifiedTimes(t){
  if(!t?.reached||!identity(t.hash)||!number(t.height,1)||!number(t.reached,1,required))return null;
  const top=t.height+t.reached-1;
  const [a,b]=await Promise.all(['https://mempool.space/api/','https://blockstream.info/api/'].map(
    async base=>checkedHeaders(await json(base+'blocks/'+top,{},8000,32768),t)));
  if(JSON.stringify(a)!==JSON.stringify(b))throw Error('区块时间待复核');
  return a;
}
// Only accept a new bundle when the first header also matches byte-for-byte.
// If the auxiliary query fails, the single verified header still suffices.
export async function completeHeaders(block){
  if(!block||block.sources<2||block.confirmations<required)return block;
  try{
    const rows=await verifiedTimes({height:block.height,hash:block.hash,reached:required});
    if(rows?.[0].header===block.header){
      block.chain=rows;
      block.successors=rows.slice(1).map(x=>x.header);
    }
  }catch{}
  return block;
}
