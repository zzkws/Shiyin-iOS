// Live proof of possession. A fresh verifier-created nonce is bound to this
// signed original and a distinct purpose. No code carries a private key or
// grants permission to submit an oath. Do not persist sessions or verdicts.
import {verify} from '@noble/ed25519';
import {b64,bytes,unhex,utf8,equal,sha,hex} from './protocol.js';

const missing='请粘贴对方为这份誓言生成的核对码。';
const mismatch='核对未通过。请确认是同一份誓言和本次核对码。';
const expired='核对码已失效，请重新生成。';
const lifetime=300000;

export async function matchesKnownKey(r,text){
  if(typeof text!=='string'||!r?.publicKey||r.publicKey.length!==32)return false;
  const value=text.trim();
  if(/^[A-Za-z0-9_-]{43}$/.test(value))return b64(r.publicKey)===value;
  if(/^[0-9a-fA-F]{64}$/.test(value))return hex(await sha(r.publicKey))===value.toLowerCase();
  return false;
}
function message(r,request){
  const code=typeof request==='string'?request.trim():'';
  const parts=/^SYQ1\.([A-Za-z0-9_-]{43})\.([A-Za-z0-9_-]{22})$/.exec(code);
  if(!parts)throw Error(missing);
  if(parts[1]!==b64(unhex(r.id)))throw Error('核对码属于另一份誓言，请打开对应的原件。');
  try{if(bytes(parts[2],16).length!==16)throw Error();}catch{throw Error(missing);}
  return utf8('SHIYIN-KEY-CHECK/1\nDocument: '+r.id+'\nChallenge: '+parts[2]+'\n');
}
export function matchesReply(r,request,answer){
  try{
    const m=typeof answer==='string'&&/^SYA1\.([A-Za-z0-9_-]{86})$/.exec(answer.trim());
    return !!m&&verify(bytes(m[1],64),message(r,request),r.publicKey,{zip215:false});
  }catch{return false;}
}
export async function answerCheck(r,request,key){
  const payload=message(r,request);
  if(!key||!equal(key.publicKey,r.publicKey))
    throw Error('这里没有这份誓言的原私钥。请到最初签署的 iPhone 上回应。');
  const answer='SYA1.'+b64(await key.signMessage(payload));
  if(!matchesReply(r,request,answer))throw Error('未能核对本次签名，请重试。');
  return answer;
}
export function beginCheck(r){
  if(!globalThis.crypto?.getRandomValues)throw Error('此环境无法生成随机核对码，请在誓言印章 App 中核对。');
  const request='SYQ1.'+b64(unhex(r.id))+'.'+b64(crypto.getRandomValues(new Uint8Array(16)));
  const start=Date.now(),clock=performance.now();
  let ended=false;
  return {
    request,
    get active(){
      const elapsed=Date.now()-start,delta=performance.now()-clock;
      if(elapsed<0||delta<0||elapsed>=lifetime||delta>=lifetime)ended=true;
      return !ended;
    },
    cancel(){ended=true;},
    check(answer){
      if(!this.active)throw Error(expired);
      if(!matchesReply(r,request,answer))throw Error(mismatch);
      ended=true;
      return true;
    }
  };
}
