import {checkSnapshot} from './headers.js';
import {backup,hex,b64,utf8,decode,bytes,readRecord,unhex} from './protocol.js';
import {evaluate,matchHeader} from './ots.js';

export const MAX_HTML=1800000;
// Reproducible in Swift and JS, independent of the device's time zone.
export function beijing(iso){
  return new Date(new Date(iso).getTime()+28800000).toISOString().slice(0,19).replace('T',' ').replaceAll('-','.');
}
export const escapeText=s=>String(s).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
export const series=r=>r.id.slice(0,12).toUpperCase();
// Only the public signature name goes into a filename. Remove path and
// extension delimiters, bidi controls and OS-reserved punctuation.
export function fileBase(r){
  const date=beijing(r.time).slice(0,10).replaceAll('.','-');
  const name=(r.by||'').normalize('NFC').replace(/[^\p{L}\p{N}\p{M}\p{So}·]+/gu,'_')
    .replace(/^[_·\p{M}]+|[_·]+$/gu,'')||(r.by?'已署名':'匿名');
  return '誓言印章-'+date+'-'+name+'-'+series(r);
}
export function fileBackup(r,block=r.localHeader){
  const b=backup(r);
  if(block&&r.proof&&(!block.proof||block.proof===r.proof)){
    const {height,hash,header,successors}=block;
    b.bitcoinHeader={height,hash,header,...(successors?{successors}:{})};
  }
  return b;
}
export function packLetter(r,block){
  return b64(utf8(JSON.stringify(fileBackup(r,block))));
}
// Static previews can show what is *enclosed*, never a cached verdict.
function previewHint(r,block){
  const h=fileBackup(r,block).bitcoinHeader;
  if(h&&h.successors?.length===5&&/^[a-f0-9]{160}$/.test(h.header)&&Number.isSafeInteger(h.height)){
    const time=new DataView(unhex(h.header).buffer).getUint32(68,true)*1000;
    return '文件附有区块 #'+h.height+' 至 #'+(h.height+5)+' 的区块头。首个区块时间约为 '+beijing(time)+'（北京时间）。';
  }
  return r.proof?'文件附有时间证明。':r.stamps.length?'文件附有回执，可查询进度。':'文件只含签名原件。';
}
export function makeLetter(template,r,block){
  const values={
    PACK:packLetter(r,block),TITLE:r.title??'',TEXT:r.text,BY:r.by||'匿名',DATE:beijing(r.time),
    HINT:previewHint(r,block),
    SERIAL:series(r)
  };
  const found=new Set();
  const result=template.replace(/%%SY_([A-Z]+)%%/g,(_,tag)=>{
    if(!Object.hasOwn(values,tag)||found.has(tag))throw Error('HTML 模板损坏');
    found.add(tag);return escapeText(values[tag]);
  });
  if(found.size!==Object.keys(values).length||utf8(result).length>MAX_HTML)throw Error('无法生成 HTML，请更新誓言印章');
  return result;
}
export async function readPack(pack){
  return readBackup(JSON.parse(decode(bytes(pack,86000))));
}
export async function readBackup(b){
  const r=await readRecord(b);
  const h=b.bitcoinHeader;
  if(h!==undefined){
    if(!r.proof||!h||!/^[0-9a-f]{160}$/.test(h.header)||!/^[0-9a-f]{64}$/.test(h.hash))throw Error('附带的区块头格式无效');
    const p=(await evaluate(bytes(r.proof),unhex(r.id))).find(x=>x.kind==='block');
    if(!p||h.height!==p.height)throw Error('区块高度不一致');
    const match=await matchHeader(p,unhex(h.header),h.hash);
    const chain=await checkSnapshot(h);
    const local={...match,header:h.header,chain,root:hex(p.msg.slice().reverse()),
      headerRoot:hex(unhex(h.header).slice(36,68).reverse()),
      ...(h.successors?{successors:h.successors}:{})};
    r.localHeader=local;
    return {r,local};
  }
  return {r,local:null};
}
// Read only the envelope and compare the visible fields as plain text.
// Never parse external markup in a live document or evaluate its script.
export async function extractLetter(s){
  if(typeof s!=='string'||s.length>MAX_HTML||utf8(s).length>MAX_HTML)throw Error('文件过大');
  const tags=[...s.matchAll(/<meta name="shiyin-proof" content="([A-Za-z0-9_-]+)">/g)];
  if(tags.length!==1)throw Error('请选择由誓言印章生成的 HTML 凭证');
  const {r,local}=await readPack(tags[0][1]);
  for(const [key,value] of [['vow-title',r.title??''],['oath',r.text],['signer',r.by||'匿名'],['created',beijing(r.time)],['serial',series(r)]]){
    const prefix=' id="'+key+'">';
    const at=s.indexOf(prefix);
    if(key==='vow-title'&&at<0&&r.title===undefined)continue; // Original SHIYIN/1 HTML.
    if(at<0||at!==s.lastIndexOf(prefix)||!s.startsWith(escapeText(value)+'</',at+prefix.length))
      throw Error('页面展示与签名原件不一致，请索取原始文件');
  }
  return {r,local};
}
