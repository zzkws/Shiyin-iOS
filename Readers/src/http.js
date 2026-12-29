import {decode} from './protocol.js';
export const auditError='网络返回的内容与凭证不符';
export class NetError extends Error{
  constructor(message,status=0){super(message);this.status=status;}
}
export async function fetchBytes(url,init={},timeout=14000,max=65536,onMissing=null){
  const controller=new AbortController();
  const t=setTimeout(()=>controller.abort(),timeout);
  try{
    const res=await fetch(url,{redirect:'manual',credentials:'omit',referrerPolicy:'no-referrer',cache:'no-store',...init,signal:controller.signal});
    if(res.status===404&&onMissing&&res.body){
      if(Number(res.headers.get('Content-Length'))<=256){
        const reader=res.body.getReader(),all=new Uint8Array(256);let n=0;
        while(true){
          const {done,value}=await reader.read();
          if(done){await onMissing(all.slice(0,n));break;}
          if(n+value.length>256){await reader.cancel();break;}
          all.set(value,n);n+=value.length;
        }
      }
      throw new NetError('暂时查不到记录',404);
    }
    if(!res.ok)throw new NetError(res.status===404?'暂时查不到记录':res.status===402?'免费额度不足，未付款':res.status===429?'请求较多，请稍后重试':'网络服务暂时不可用',res.status);
    if(Number(res.headers.get('Content-Length'))>max)throw new NetError('返回数据过长');
    if(!res.body){const b=new Uint8Array(await res.arrayBuffer());if(b.length>max)throw new NetError('返回数据过长');return b;}
    const reader=res.body.getReader();
    const all=new Uint8Array(max);
    let i=0;
    while(true){
      const {done,value}=await reader.read();if(done)break;
      if(i+value.length>max){await reader.cancel();throw new NetError('返回数据过长');}
      all.set(value,i);i+=value.length;
    }
    return all.slice(0,i);
  }catch(err){if(err instanceof NetError)throw err;throw new NetError('暂时无法连接，请稍后重试');}
  finally{clearTimeout(t);}
}
export async function getText(url,init,timeout,max){return decode(await fetchBytes(url,init,timeout,max));}
export async function json(url,init,timeout,max){return JSON.parse(await getText(url,init,timeout,max));}

