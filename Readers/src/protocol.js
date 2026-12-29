import {sha256,sha512} from '@noble/hashes/sha2.js';
import {verify,hashes} from '@noble/ed25519';
hashes.sha512=sha512;

// The exact UTF-8 bytes are the portable artifact. Neither JSON key order
// nor a device's time zone enters the signature or document hash.
export const limit = 240;
export const byLimit = 20;
export const defaultTitle = '我的誓言';
export const titleLimit = 32;
export function effectiveTitle(raw=''){
  if(typeof raw!=='string')throw Error('标题格式不正确');
  return raw.replace(/^[\p{White_Space}\u200b]+|[\p{White_Space}\u200b]+$/gu,'') || defaultTitle;
}
export function validateTitle(title){
  if(effectiveTitle(title)!==title||count(title)>titleLimit||
    /[\u0000-\u001f\u007f-\u009f\u2028-\u202e\u2066-\u2069\ufeff]/u.test(title)||
    !/[^\p{White_Space}\p{Default_Ignorable_Code_Point}]/u.test(title)||decode(utf8(title))!==title)
      throw Error('标题请保持在一行，最多 '+titleLimit+' 个字');
}
export const utf8 = s => new TextEncoder().encode(s);
export const decode = b => new TextDecoder('utf-8',{fatal:true,ignoreBOM:true}).decode(b);
export const hex = b => Array.from(b,x=>x.toString(16).padStart(2,'0')).join('');
export const unhex = s => {
  if(typeof s!=='string'||!/^([0-9a-f]{2})+$/.test(s))throw Error('指纹格式错误');
  return Uint8Array.from(s.match(/../g),v=>parseInt(v,16));
};
export const sha = async b => globalThis.crypto?.subtle ? new Uint8Array(await crypto.subtle.digest('SHA-256',b)) : sha256(b);
export const equal = (a,b)=>a.length===b.length&&a.every((x,i)=>x===b[i]);
export const concat = (...arrays) => {
  const out=new Uint8Array(arrays.reduce((n,a)=>n+a.length,0));
  let i=0;for(const a of arrays){out.set(a,i);i+=a.length;}return out;
};
export const base64 = b => {
  let s='';for(let i=0;i<b.length;i+=4096)s+=String.fromCharCode(...b.subarray(i,i+4096));
  return btoa(s);
};
export const b64 = b => base64(b).replaceAll('+','-').replaceAll('/','_').replace(/=+$/,'');
export function bytes(s,max=32768){
  if(typeof s!=='string'||s.length>Math.ceil(max*4/3)||!/^[A-Za-z0-9_-]+$/.test(s))throw Error('凭证编码不完整');
  let b;
  try {b=Uint8Array.from(atob(s.replaceAll('-','+').replaceAll('_','/')),c=>c.charCodeAt(0));}
  catch{throw Error('凭证编码有误');}
  if(b.length>max||b64(b)!==s)throw Error('凭证编码不规范');
  return b;
}
export const isoNow = () => new Date().toISOString().slice(0,19)+'Z';
export const count = s => Array.from(s).length;
export const short = (s,a=8) => s.slice(0,a)+'…'+s.slice(-a);
export const clean = s => s.replace(/\r\n?/g,'\n').trim();
export function validate(text,by){
  if(!text.trim())throw Error('请先写下你的誓言');
  if(count(text)>limit)throw Error('誓言最多可写 '+limit+' 个字');
  if(count(by)>byLimit||by.includes('\n'))throw Error('署名请保持在一行，最多 '+byLimit+' 个字');
  if(/[\u0000-\u0009\u000b-\u001f\u007f-\u009f\u2028\u2029\u202a-\u202e\u2066-\u2069\ufeff]/u.test(text+by) || decode(utf8(text+by))!==text+by)
    throw Error('请移除不可见的控制符后再试');
}
export async function signVow({text,by,mode,title},key,now=isoNow(),nonce=crypto.getRandomValues(new Uint8Array(16))){
  title=effectiveTitle(title);validateTitle(title);
  text=clean(text);by=clean(by);validate(text,by);
  if(!['link','public'].includes(mode))throw Error('请先选择封存方式');
  const content='SHIYIN/2\nTime: '+now+'\nMode: '+mode+'\nKey: '+b64(key.publicKey)+'\nNonce: '+b64(nonce)+'\nBy: '+by+'\nTitle: '+title+'\n\n'+text;
  const sig=await key.signMessage(utf8(content));
  const doc=b64(utf8(content+'\n\nSignature: '+b64(sig)+'\n'));
  return readRecord({v:1,doc,tx:'',ar:'',stamps:[],proof:''});
}
export function parseDocument(doc){
  const raw=bytes(doc,1500);
  const s=decode(raw);
  const m=/^SHIYIN\/([12])\nTime: (\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ)\nMode: (public|link)\nKey: ([\w-]{43})\nNonce: ([\w-]{22})\nBy: ([^\n]*)\n(?:Title: ([^\n]*)\n)?\n([\s\S]+)\n\nSignature: ([\w-]{86})\n$/.exec(s);
  if(!m||m[0]!==s)throw Error('誓言格式不正确，请检查原件是否完整');
  const [,version,time,mode,key,nonce,by,title,text,signature]=m;
  if((version==='2')!==(title!==undefined))throw Error('标题与原件版本不一致');
  if(title!==undefined)validateTitle(title);
  validate(text,by);
  if(clean(text)!==text||clean(by)!==by||!Number.isFinite(Date.parse(time))||new Date(time).toISOString()!==time.slice(0,-1)+'.000Z')throw Error('签名内容不规范');
  const publicKey=bytes(key,32);
  const unsigned=s.slice(0,s.lastIndexOf('\n\nSignature: '));
  if(bytes(nonce,16).length!==16)throw Error('凭证长度有误');
  if(publicKey.length!==32||!verify(bytes(signature,64),utf8(unsigned),publicKey,{zip215:false})) throw Error('签名不匹配，誓言或署名可能被改动');
  return {time,mode,publicKey,key,nonce,by,...(title===undefined?{}:{title}),text,signature,raw};
}
// Device-authored observation, separate from the Bitcoin time proof.
// The signature binds the device clock reading to this exact signed original.
// It never advances the proof or supplies any block or service timestamp.
const eventBytes=(id,seconds)=>utf8('SHIYIN-RECEIPT/1\nDocument: '+id+'\nReceived: '+seconds+'\n');
export function checkedReceiptTime(r) {
  const code=r.receiptNote;
  if(code===undefined)return null;
  const m=typeof code==='string'&&/^t([1-9][0-9]{9})_([A-Za-z0-9_-]{86})$/.exec(code);
  if(!m||(!r.stamps?.length&&!r.proof)||!r.publicKey||!r.id||
    !verify(bytes(m[2],64),eventBytes(r.id,m[1]),r.publicKey,{zip215:false}))
      throw Error('设备的回执时间签名不匹配');
  return Number(m[1])*1000;
}
export async function noteReceipt(r,key,now=Date.now()){
  const seconds=Math.floor(now/1000).toString();
  if(!equal(key.publicKey,r.publicKey)||!/^[1-9]\d{9}$/.test(seconds)||!r.stamps?.length)throw Error('无法标记回执时间');
  const receiptNote='t'+seconds+'_'+b64(await key.signMessage(eventBytes(r.id,seconds)));
  return {receiptNote,receiptAt:checkedReceiptTime({...r,receiptNote})};
}
export function backup(record){
  const {doc,tx,ar,stamps,proof}=record;
  return {v:1,doc,tx,ar,stamps:[...stamps],proof,...(record.receiptNote!==undefined?{receiptNote:record.receiptNote}:{})};
}
export async function readRecord(r){
  if(!r||r.v!==1||typeof r.doc!=='string'||typeof r.tx!=='string'||typeof r.ar!=='string'||typeof r.proof!=='string'||!Array.isArray(r.stamps)||r.stamps.length>4)throw Error('请选择誓言印章导出的 .json 凭证');
  const d=parseDocument(r.doc);
  if(r.tx && !/^[0-9a-f]{64}$/.test(r.tx))throw Error('交易号无效');
  if(r.ar && (d.mode!=='public'||bytes(r.ar,32).length!==32))throw Error('公开存档编号无效');
  for(const stamp of r.stamps)bytes(stamp,4096);
  if(r.proof)bytes(r.proof,32768);
  const id=hex(await sha(d.raw));
  const verified={...backup(r),...d,id};
  verified.receiptAt=checkedReceiptTime(verified);
  return verified;
}
