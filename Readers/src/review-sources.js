// Portable, opt-in recheck of a fully sealed receipt. A source learns only
// a public height. A matching sixth header commits to the five predecessors
// that were validated locally. Never let a provider choose the height or URL.
import {checkSnapshot,identity,number,required} from './headers.js';

export const minimum=2;
export const sources=Object.freeze([
  {id:'mempool.space',name:'mempool.space',path:'/api/block-height/'},
  {id:'blockstream.info',name:'Blockstream',path:'/api/block-height/'},
  {id:'btcscan.org',name:'BTCScan',path:'/api/block-height/'},
  {id:'api.blockchain.info',name:'Blockchain.com',path:'/haskoin-store/btc/block/height/',query:'?notx=true'},
  {id:'api.blockcypher.com',name:'BlockCypher',path:'/v1/btc/main/blocks/',query:'?txstart=1&limit=1'}
].map(x=>Object.freeze(x)));
export const reviewOrigins=sources.map(s=>'https://'+s.id).join(' ');
export const statuses=Object.freeze({
  pending:'查询中',match:'一致',mismatch:'不一致',height:'高度不一致',different:'记录不一致',
  offline:'未连上',timeout:'连接超时',limited:'请求受限',missing:'未查到',invalid:'响应无效',service:'服务不可用'
});
const has=(obj,key)=>Object.hasOwn(obj,key);
const conflict=state=>['mismatch','height','different'].includes(state);
const validHash=x=>typeof x==='string'&&identity(x.toLowerCase());
const row=(id,state,hash)=>({id,state,...(validHash(hash)?{hash:hash.toLowerCase()}:{})});
export function sourceURL(id,height){
  const source=sources.find(s=>s.id===id);
  if(!source||!number(height,required))throw Error('无效的复核请求');
  return 'https://'+source.id+source.path+height+(source.query||'');
}
export function reviewTarget(local){
  const chain=local?.chain;
  if(!Array.isArray(chain)||chain.length!==required||chain[0].header!==local.header||
     chain[0].id!==local.hash||chain[0].height!==local.height||local.successors?.length!==required-1||
     !chain.every((h,i)=>identity(h.id)&&h.height===local.height+i&&(!i||h.header===local.successors[i-1])))
    throw Error('需要六个连续区块头');
  return {height:chain.at(-1).height,hash:chain.at(-1).id,previous:chain.at(-2).id};
}
export function parseSource(id,text,expected){
  const invalid=row(id,'invalid');
  try{
    let hash;
    if(id==='api.blockchain.info'||id==='api.blockcypher.com'){
      const result=JSON.parse(text);
      const store=id==='api.blockchain.info';
      let item=result;
      if(store){
        if(!Array.isArray(result)||result.length>32)return invalid;
        const main=result.filter(x=>x?.mainchain===true);
        if(main.length>1)return row(id,'different');
        if(!main.length)return result.length?invalid:row(id,'missing');
        item=main[0];
      }else if(result?.chain!=='BTC.main')return invalid;
      if(!validHash(item.hash)||!number(item.height,1))return invalid;
      hash=item.hash.toLowerCase();
      if(item.height!==expected.height)return row(id,'height',hash);
      const field=store?'previous':'prev_block';
      if(has(item,field)&&hash===expected.hash){
        if(!validHash(item[field]))return invalid;
        if(item[field].toLowerCase()!==expected.previous)return row(id,'different',hash);
      }
    }else{
      if(!sources.some(s=>s.id===id)||!validHash(text.trim()))return invalid;
      hash=text.trim().toLowerCase();
    }
    return row(id,hash===expected.hash?'match':'mismatch',hash);
  }catch{return invalid;}
}

// No external script, redirect, credentials, referrer or uploaded document.
// A deadline covers both the initial connection and streaming the response.
async function lookup(id,target,timeout){
  const controller=new AbortController(),max=8192;
  let timer;
  async function request(){
    const res=await fetch(sourceURL(id,target.height),{signal:controller.signal,redirect:'error',
      cache:'no-store',referrerPolicy:'no-referrer',credentials:'omit',mode:'cors'});
    if(res.status!==200){
      res.body?.cancel().catch(()=>{});
      return row(id,res.status===404?'missing':[401,403,429].includes(res.status)?'limited':'service');
    }
    if(Number(res.headers.get('content-length'))>max||!res.body){
      res.body?.cancel().catch(()=>{});return row(id,'invalid');
    }
    const reader=res.body.getReader(),bytes=new Uint8Array(max);
    let size=0;
    try{
      for(;;){
        const {value,done}=await reader.read();
        if(done)break;
        if(value.length>max-size)return row(id,'invalid');
        bytes.set(value,size);size+=value.length;
      }
      return parseSource(id,new TextDecoder().decode(bytes.subarray(0,size)),target);
    }finally{reader.cancel().catch(()=>{});}
  }
  try{
    const deadline=new Promise(resolve=>{timer=setTimeout(()=>{
      resolve(row(id,'timeout'));controller.abort();
    },timeout);});
    return await Promise.race([request(),deadline]);
  }catch{return row(id,'offline');}
  finally{clearTimeout(timer);}
}

export function emptyReview(){return sources.map(s=>row(s.id,'pending'));}

// Derive all counts from one entry per allowlisted source. Recheck native
// bridge replies against the local hash rather than trusting any aggregate.
export function tally(rows,target){
  if(!target||!identity(target.hash)||!Array.isArray(rows)||rows.length!==sources.length)
    throw Error('复核结果不完整');
  const list=sources.map(source=>{
    const matches=rows.filter(r=>r?.id===source.id);
    if(matches.length!==1||!has(statuses,matches[0].state))throw Error('来源数据无效');
    const {id,state,hash}=matches[0];
    let result=state;
    if(state==='match'&&!validHash(hash))result='invalid';
    if(validHash(hash)&&hash.toLowerCase()!==target.hash&&!conflict(state))result='mismatch';
    return {...row(id,result,hash),name:source.name};
  });
  const matched=list.filter(s=>s.state==='match');
  const disagreed=list.filter(s=>conflict(s.state));
  const pending=list.filter(s=>s.state==='pending').length;
  const offline=list.filter(s=>['offline','timeout'].includes(s.state)).length;
  const found=matched.length+disagreed.length;
  const other=list.length-found-offline-pending;
  const passed=pending===0&&disagreed.length===0&&matched.length>=minimum;
  return {list,matched,disagreed,found,pending,offline,other,passed,target,total:list.length};
}

export async function reviewSources(local,onChange=()=>{},timeout=8000){
  // Never query on behalf of a snapshot that failed offline validation.
  const actual=reviewTarget({...local,chain:await checkSnapshot(local)});
  const target=reviewTarget(local);
  if(actual.hash!==target.hash||actual.previous!==target.previous||local.root!==local.headerRoot)
    throw Error('随附区块无效');
  const rows=emptyReview();
  onChange(rows.slice());
  await Promise.all(sources.map(async (s,i)=>{
    rows[i]=await lookup(s.id,target,timeout);
    onChange(rows.slice());
  }));
  return rows;
}
