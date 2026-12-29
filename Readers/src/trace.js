// One local replay for the progress page, the native reader, and the sealed
// letter. Never derive "completed" from this view or from a batch advisory.
import {bytes,decode,hex,unhex,readRecord,equal,sha,concat} from './protocol.js';
import {evaluate,outline,matchHeader,receiptParts} from './ots.js';
import {checkSnapshot,identity,number,inspectHeader,required} from './headers.js';
import {getText,json} from './http.js';
import {timesFor} from './confirmations.js';
import {beijing,escapeText as esc} from './letter.js';

const display=b=>hex(b.slice().reverse());
const mismatch=()=>{throw Error('证明与原件或区块不一致');};

// Parse the transaction *without* witness as hashed for the txid. Accept only
// an output at its actual script position, never a substring in input data.
export function dataOutputs(raw){
  const v=new DataView(raw.buffer,raw.byteOffset,raw.length);
  let at=0;
  const take=n=>{
    const start=at;
    if(!Number.isSafeInteger(n)||n<0||(at+=n)>raw.length)throw RangeError();
    return start;
  };
  function count(){
    const b=raw[take(1)];
    if(b<253)return b;
    if(b!==253)throw RangeError(); // the OTS profile caps all messages at 4096
    const n=v.getUint16(take(2),true);
    if(n<253)throw RangeError();
    return n;
  }
  if(raw.length<60||raw.length>4096)return [];
  try{
    take(4);
    const inputs=count();
    if(!inputs||inputs>100)return [];
    for(let i=0;i<inputs;i++){take(36);take(count());take(4);}
    const outputs=count(),found=[];
    if(!outputs||outputs>455)return [];
    for(let i=0;i<outputs;i++){
      const amount=v.getBigUint64(take(8),true);
      const size=count(),start=take(size);
      if(size!==34||raw[start]!==0x6a||raw[start+1]!==32)continue;
      found.push({index:i,outputs,offset:start+2,amount:String(amount),
        script:hex(raw.slice(start,start+size)),value:raw.slice(start+2,start+34)});
    }
    take(4);return at===raw.length?found:[];
  }catch{return [];}
}
async function transaction(p){
  const {candidate,levels}=outline(p);
  if(!candidate||levels>32)return null;
  const a=p.steps,end=a.length-levels*3,txEnd=end-3,raw=a[txEnd].after;
  if(display(await sha(await sha(raw)))!==candidate)mismatch();
  const outputs=dataOutputs(raw);
  if(!outputs.length)return null;
  let left=0;
  for(let i=txEnd;i>0;i--){
    const s=a[i];
    if(s.tag!==0xf1&&s.tag!==0xf0)break;
    if(s.tag===0xf1)left+=s.part.length;
    const msg=a[i-1].after;
    if(msg.length!==32)continue;
    const output=outputs.find(v=>v.offset===left&&equal(v.value,msg));
    if(!output)continue;
    const path=[];
    let position=0;
    for(let j=end;j<a.length;j+=3){
      const s=a[j];
      if(s.part?.length!==32||a[j+2].size!==32)mismatch();
      const onLeft=s.tag===0xf1;
      if(onLeft)position+=2**path.length;
      path.push({side:onLeft?'左':'右',peer:hex(s.part),input:hex(a[j-1].after),
        first:hex(a[j+1].after),out:hex(a[j+2].after)});
    }
    return {output,commitment:hex(msg),merged:i,assembly:a.slice(i,end),
      txid:candidate,raw:hex(raw),first:hex(a[end-2].after),
      path,position,levels,root:display(p.msg)};
  }
  return null;
}
function safeBatch(q){
  if(!q||!identity(q.txid)||!number(q.confirmations))return null;
  if(q.confirmations===0)return {txid:q.txid,confirmations:0};
  if(!number(q.height,1)||!identity(q.hash))return null;
  return {txid:q.txid,height:q.height,hash:q.hash,confirmations:q.confirmations};
}
export async function traceData(record,{block,batch,online=false,exportable=false,offline=false,observations}={}){
  const r=await readRecord(record);
  if(record.id&&record.id!==r.id)mismatch();
  const digest=unhex(r.id);
  const blockProof=block?.proof||r.proof;
  if(blockProof&&r.proof&&blockProof!==r.proof)mismatch();
  const proof=blockProof?(await evaluate(bytes(blockProof),digest,true)).find(x=>x.kind==='block'):null;
  if(blockProof&&!proof)mismatch();
  let pending=null;
  for(const stamp of r.stamps){
    const ps=await evaluate(bytes(stamp,4096),digest,true);
    const receipt=ps.find(x=>x.kind==='pending'&&(!proof||equal(proof.data.slice(0,x.path.length),x.path)));
    if(receipt){pending=receipt;break;}
  }
  if(r.stamps.length&&!proof&&!pending)mismatch();
  const tx=proof?await transaction(proof):null;
  const q=proof?null:safeBatch(batch);
  let chain=[];
  if(block?.header){
    if(!proof||proof.height!==block.height)mismatch();
    await matchHeader(proof,unhex(block.header),block.hash);
    chain=await checkSnapshot(block);
    if(tx&&block.txid&&tx.txid!==block.txid)mismatch();
  }
  const src=chain.length?block:q;
  const count=number(src?.confirmations)?src.confirmations:chain.length||null;
  // Optional independently checked rows for a pending transaction. The
  // reported transaction still does not demonstrate inclusion of this vow.
  if(src?.hash&&observations?.length&&chain.length<observations.length&&observations.length<=Math.min(count,required)){
    const observed=[];
    for(const item of observations){
      const row=await inspectHeader(item.header,src.height+observed.length,observed.at(-1));
      if(!observed.length&&row.id!==src.hash)mismatch();
      observed.push(row);
    }
    chain=observed;
  }
  const attached=!!(proof&&block?.header&&chain.length);
  const sealed=attached&&chain.length===required;
  const main=!!(attached&&online&&count>=required);
  const steps=(proof||pending)?.steps||[];
  return {r,pending,proof,tx,steps,merge:tx?steps.slice(0,tx.merged):steps,chain,q,attached,count,
    main,sealed,ready:!!(main&&sealed&&exportable),offline:!!(offline&&sealed),
    root:proof?display(proof.msg):'',headerRoot:attached?display(unhex(block.header).slice(36,68)):'',height:src?.height};
}


const field=(title,value,plain=false)=>`<div class="tr-field"><span>${esc(title)}</span><code${plain?' class="tr-text"':''}>${esc(value)}</code></div>`;
const tip=text=>`<p>${esc(text)}</p>`;
const more=(title,content)=>`<details class="tr-more"><summary>${esc(title)}</summary>${content}</details>`;
const head=(i,name,status,state,content)=>`<div class="tr-part" data-phase="${i}" data-tone="${state}">
<div class="tr-head"><span class="tr-n" aria-hidden="true">${i}</span><b>${name}</b><em>${esc(status)}</em></div>${content}</div>`;
function op(s,before){
  if(s.tag===8)return 'SHA-256';
  if(s.tag===0xf2)return '倒转字节顺序';
  if(s.tag===0xf3)return '转成十六进制文本';
  const side=s.tag===0xf1?'左':'右';
  return s.part.length===32&&before.length===32?side+'侧指纹':side+'拼 '+s.part.length+' 字节';
}
function select(type,labels){
  const label=type==='merge'?'指纹合并步骤':'交易合并层级';
  return `<div class="tr-pager" data-picker="${type}"><div class="tr-nav">
    <button type="button" data-jump="-1" aria-label="${label}，上一步">‹</button>
    <select aria-label="${label}">${labels.map((s,i)=>`<option value="${i}">${esc(s)}</option>`).join('')}</select>
    <button type="button" data-jump="1" aria-label="${label}，下一步">›</button></div>
    <div class="tr-op" aria-live="polite"></div></div>`;
}
function mergeStep(d,i){
  const before=i?d.merge[i-1].after:unhex(d.r.id),step=d.merge[i];
  const dig=step.part?.length===32&&before.length===32;
  const parts=receiptParts(d.pending);
  const caption=i+1===parts?.step?'这一步得到了首批合并指纹，也就是第一棵树的根。':
    parts&&i===parts.step?'左边加上 4 字节服务时间索引。':
    i+1===d.pending?.steps.length?(parts?'右边加上 8 字节校验码，得到 44 字节查询码。':'这里得到回执的查询码。'):
    i+1===d.merge.length&&d.tx?'这个值就是交易输出中的合并指纹。':'';
  const position=step.tag===0xf1?'左':'右';
  const rule=step.part?(position==='左'?'左侧数据 ＋ 当前值':'当前值 ＋ 右侧数据'):step.tag===8?'SHA-256（当前值）':op(step,before);
  return tip('第 '+(i+1)+' / '+d.merge.length+' 步　'+rule)+field(i?'上一步的结果':'原件指纹',hex(before))+
    (step.part?field(position+'侧'+(dig?'相邻指纹':'附加数据'),hex(step.part)):'')+
    field('本步结果 · '+step.size+' 字节',hex(step.after))+
    (caption?tip(caption):'');
}
function branchStep(d,i){
  const s=d.tx.path[i],start=d.tx.assembly?d.tx.merged+d.tx.assembly.length+i*3+1:null;
  const prefix=n=>start?'第 '+(start+n)+' 步 · ':'';
  return tip('第 '+(i+1)+' / '+d.tx.levels+' 层　'+(s.side==='左'?'左侧指纹 ＋ 当前值':'当前值 ＋ 右侧指纹'))+
    field(i?'上一层结果':'交易指纹 · 计算顺序',s.input)+field(s.side+'侧相邻指纹',s.peer)+
    field(prefix(0)+'拼接得到 64 字节',s.side==='左'?s.peer+s.input:s.input+s.peer)+
    field(prefix(1)+'第一次 SHA-256',s.first)+field(prefix(2)+'再算一次 SHA-256',s.out)+
    (i+1===d.tx.levels?field('区块交易树根 · 倒序显示',d.tx.root):'');
}
function entry(d){
  const {r}=d;
  return head(1,'签署誓言','签名已核对','ok',
    tip('设备为这份誓言生成 16 字节随机数。即使内容和署名相同，重新签署时也会得到不同的指纹。')+
    (r.title?field('标题',r.title,true):'')+field('正文',r.text,true)+field('发誓人',r.by||'匿名',true)+
    field('设备签署时间 · 北京时间',beijing(r.time))+field('随机数 · 十六进制',hex(bytes(r.nonce,16)))+
    more('签名原件里还有什么？',tip('设备把'+(r.title?'标题、':'')+'正文、署名、时间、分享方式、公钥和随机数按固定格式排列，再用 Ed25519 签名。签名能核对原件是否一致，姓名由发誓人自己填写。')+
      field('随机数 · 原件里的 Base64URL 编码',r.nonce)+field('公钥',r.key)+field('设备签名',r.signature)+field('完整原件 · UTF-8',decode(r.raw),true)))+
    head(2,'生成数字指纹','已重算','ok',
      tip('对签好名的 '+r.raw.length+' 字节原件计算一次 SHA-256，得到 32 字节指纹。提交给时间戳服务的只有这串指纹。')+
      field('原件指纹 · 64 位十六进制',r.id));
}
// Use one real adjacent pair from this proof. Do not infer how many people
// are represented by a side, or call earlier service padding another vow.
export function mergeExample(d){
  const a=d.merge;
  const i=a.findIndex((s,j)=>s.part?.length===32&&s.size===64&&a[j+1]?.tag===8);
  if(i<0)return null;
  const s=a[i],own=i?hex(a[i-1].after):d.r.id,peer=hex(s.part);
  const side=s.tag===0xf1?'右':'左';
  return {i,side,left:side==='左'?own:peer,right:side==='右'?own:peer,out:hex(a[i+1].after)};
}
function pairPicture(d){
  const e=mergeExample(d);
  if(!e)return '';
  const short=s=>s.slice(0,5)+'…'+s.slice(-5);
  const branch=(side,s)=>`<div data-own="${side===e.side}"><span>${side===e.side?'本条路径':'相邻指纹'} · ${side}</span><code>${short(s)}</code></div>`;
  return `<figure class="tr-pair" aria-label="从证明取出的一组合并步骤">
    <figcaption>第 ${e.i+1}、${e.i+2} 步 · 两个指纹合成一个</figcaption>
    <div class="tr-inputs">${branch('左',e.left)}${branch('右',e.right)}</div>
    <div class="tr-link" aria-hidden="true"></div><b>拼接后算一次 SHA-256</b>
    <code>${short(e.out)}</code></figure>`;
}
function receiptCard(r,p,tx){
  const parts=receiptParts(p);
  const size=p.path.length,tail=p.data.length-size;
  let lead='',detail=tip('回执前 '+size+' 字节给出 '+p.steps.length+' 步运算和拼接数据，后 '+tail+' 字节标记证明待补齐，并指定查询地址。')+
    tip('从原件指纹出发，按顺序拼接数据或计算哈希，就能自己算出查询码。只需这条路径上的相邻指纹，无需下载整棵树。');
  if(parts){
    lead=field('首批合并指纹 · 第 '+parts.step+' 步的树根',parts.root);
    detail+=tip('查询码由三段组成，共 4 ＋ 32 ＋ 8 ＝ 44 字节。')+
      field('① 服务时间索引 · 4 字节',parts.indexHex)+
      tip('换算为北京时间 '+beijing(parts.seconds*1000)+'。这个时间来自服务时钟，不能证明比特币何时收录。')+
      field('② 首批合并指纹 · 32 字节',parts.root)+
      field('③ 服务校验码 · 8 字节',parts.code)+
      tip('查询时把校验码原样交给服务检查。这个码由服务生成，本机不能单独验证它。');
  }
  detail+=field('完整查询码 · '+p.msg.length+' 字节',hex(p.msg))+
    tip('用查询码向回执指定的时间戳服务取回后续证明。回执不包含其他人的原文，也没有排队序号或参与人数。')+
    (r.receiptNote?field('设备对原件指纹和接收时间的签名',r.receiptNote.slice(12)):'')+
    more('查看原始回执',field('运算指令和数据 · '+size+' 字节',hex(p.path))+
      field('待补齐标记与查询地址 · '+tail+' 字节',hex(p.data.slice(size)))+
      tip('以上按原始顺序显示。每两个十六进制字符表示一个字节。'));
  if(tx&&tx.merged>p.steps.length)
    detail+=tip('这份凭证已补齐后续证明。从查询码继续算 '+(tx.merged-p.steps.length)+' 步，就得到交易里保存的最终合并指纹。');
  return lead+more('拆开这张回执 · '+p.data.length+' 字节',detail);
}
function mergeCard(d){
  const {r,pending,proof,tx,merge}=d;
  const pairs=merge.filter(s=>s.part?.length===32&&s.size===64).length;
  const label=tx?'已核对合并指纹':proof?'已取得证明':pending?'已收到回执':'等待回执';
  let html=tip('OpenTimestamps 把多份指纹两两合并，形成一棵默克尔树。按证明里的左右顺序拼接，每算一次就得到上一层的指纹。');
  if(r.receiptAt)html+=field('设备收到回执 · 北京时间',beijing(r.receiptAt))+
    tip('接收时间由签署设备另行签名。服务没有给出准确的合并完成时刻。');
  else if(pending||proof)html+=tip('这份记录没有附上设备接收时间。服务没有给出准确的合并完成时刻。');
  if(pending)html+=receiptCard(r,pending,tx);
  html+=pairPicture(d);
  if(merge.length){
    const parts=receiptParts(pending);
    const steps=merge.map((s,i)=>{
      const label=parts&&['首批合并指纹','加时间索引','得到查询码'][i+1-parts.step];
      return (i+1)+' · '+(label||op(s,i?merge[i-1].after:unhex(r.id)));
    });
    html+=tip((tx?'到合并指纹共 ':proof?'现有证明共 ':'目前回执包含 ')+merge.length+' 步运算，其中 '+pairs+' 步拼接相邻的 32 字节指纹。')+
      more('逐步查看运算 · '+merge.length+' 步',tip('每一步接着上一步的结果计算。可以用左右按钮逐步看，也可以直接选择某一步。')+select('merge',steps));
  }
  if(tx)html+=field('最终合并指纹',tx.commitment);
  else if(!proof)html+=tip(pending?'还要等完整证明，才能算出并核对最终合并指纹。':'收到回执后，这里会显示实际的合并步骤。');
  else html+=tip('当前证明可以重算区块交易树根，未能单独识别标准的数据输出。');
  return head(3,'合并指纹',label,tx?'ok':pending||proof?'active':'wait',html);
}
function transactionSteps(tx){
  if(!tx.assembly)return '';
  const steps=tx.assembly.slice(0,-2);
  return steps.map((s,i)=>{
    const side=s.tag===0xf1?'左':'右';
    return field('第 '+(tx.merged+i+1)+' 步 · '+side+'侧拼接 '+s.part.length+' 字节',hex(s.part))+
      (i+1<steps.length?field('这一步得到 '+s.size+' 字节',hex(s.after)):'');
  }).join('');
}
function txCard(d){
  const {q}=d,tx=d.tx||d.batchTx;
  if(!tx){
    let text=tip('服务把合并指纹写进一笔比特币交易的数据输出（OP_RETURN）。多份誓言可以共用一笔交易。');
    if(q)text+=field('服务报告的合并交易号',q.txid)+tip('还需取得完整证明，才能确定这份誓言确实包含在这笔交易里。');
    else text+=tip(d.proof?'这份证明未能单独识别交易号。':'取得交易数据后，这里会列出交易号、输出位置和写入的指纹。');
    return head(4,'写入比特币交易',q?'已有交易提示':d.proof?'未单独识别':'待核对',q?'active':'wait',text);
  }
  const o=tx.output;
  const hashLabel=i=>tx.assembly?'第 '+(tx.merged+tx.assembly.length-2+i)+' 步 · ':'';
  const script=`<div class="tr-script"><span><b>6a</b> OP_RETURN</span><span><b>20</b> 32 字节</span><code>${tx.commitment}</code></div>`;
  return head(4,'写入比特币交易',q?'合并交易':'指纹一致',q?'active':'ok',
    tip(q?'在服务报告的交易中，第 '+(o.index+1)+' 项输出包含下面的 32 字节。还要等完整证明，才能从这份誓言算出指纹并比对。':
      '交易的第 '+(o.index+1)+' 项输出，和上一步算出的合并指纹逐字节相同。')+
    tip('这项输出只存合并指纹。请保留原件，以便核对正文和署名。')+
    script+tip('6a 表示数据输出。十六进制 20 表示接下来有 32 字节，正好装下合并指纹。')+
    field('比特币交易号 · TXID',tx.txid)+
    more('查看交易原始字节和交易号算法',tip('交易共有 '+o.outputs+' 项输出。数据在第 '+(o.index+1)+' 项（vout '+o.index+'），金额 '+o.amount+' 聪。合并指纹从整笔交易的第 '+(o.offset+1)+' 字节开始。')+
      field('这项输出的完整脚本',o.script)+transactionSteps(tx)+field('交易原始字节 · 不含见证数据',tx.raw)+
      field(hashLabel(1)+'第一次 SHA-256',tx.first)+field(hashLabel(2)+'第二次 SHA-256',hex(unhex(tx.txid).reverse()))+
      tip('把第二次计算结果按字节倒序显示，就得到上面的交易号。')));
}


// In the interval between a batch announcement and the full proof, independently
// check only the public transaction. This result never enters a signed file,
// never claims the missing prefix, and cannot influence the export decision.
export function nonWitness(raw){
  if(raw.length>16384||raw.length<60)mismatch();
  if(raw[4]!==0)return raw;
  if(raw[5]!==1)mismatch();
  const v=new DataView(raw.buffer,raw.byteOffset,raw.length);
  let i=6;
  function skip(n){i+=n;if(i>raw.length)mismatch();}
  function size(){
    const b=v.getUint8(i++);
    if(b<253)return b;
    if(b!==253)mismatch();
    const n=v.getUint16(i,true);skip(2);
    if(n<253)mismatch();
    return n;
  }
  const inputs=size();
  if(!inputs||inputs>100)mismatch();
  for(let j=0;j<inputs;j++){skip(36);skip(size());skip(4);}
  const outputs=size();
  if(!outputs||outputs>455)mismatch();
  for(let j=0;j<outputs;j++){skip(8);skip(size());}
  const end=i;
  let any=false;
  for(let j=0;j<inputs;j++){
    const n=size();
    if(n>1024)mismatch();
    if(n)any=true;
    for(let k=0;k<n;k++)skip(size());
  }
  if(!any||i+4!==raw.length)mismatch();
  return concat(raw.slice(0,4),raw.slice(6,end),raw.slice(i));
}
export async function inspectBatch(q,rawText,branch,head){
  if(!safeBatch(q)||!head||head.id!==q.hash||head.height!==q.height)mismatch();
  const row=await inspectHeader(head.header,q.height);
  if(row.id!==q.hash||!Array.isArray(branch?.merkle)||branch.merkle.length>32||
     branch.block_height!==q.height||!number(branch.pos,0,2**branch.merkle.length-1))mismatch();
  if(!/^(?:[a-f0-9]{2}){60,16384}$/.test(rawText))mismatch();
  const raw=nonWitness(unhex(rawText)),first=await sha(raw),txid=await sha(first);
  if(display(txid)!==q.txid)mismatch();
  const outputs=dataOutputs(raw);
  if(outputs.length!==1)mismatch();
  const path=[];
  let current=txid,index=branch.pos;
  for(const sibling of branch.merkle){
    if(!identity(sibling))mismatch();
    const peer=unhex(sibling).reverse(),side=index%2?'左':'右';
    const joined=index%2?concat(peer,current):concat(current,peer);
    const mid=await sha(joined),out=await sha(mid);
    path.push({side,peer:hex(peer),input:hex(current),first:hex(mid),out:hex(out)});
    current=out;index=Math.floor(index/2);
  }
  if(!equal(current,unhex(head.header).slice(36,68)))mismatch();
  return {output:outputs[0],commitment:hex(outputs[0].value),raw:hex(raw),first:hex(first),
    txid:q.txid,position:branch.pos,levels:path.length,path,root:display(current)};
}
const txCache=new Map();
async function observeBatch(q,row){
  const key=q.txid+':'+q.hash;
  if(!txCache.has(key)){
    if(txCache.size>=12)txCache.delete(txCache.keys().next().value);
    const task=Promise.any(['https://mempool.space/api/','https://blockstream.info/api/'].map(async base=>{
      const root=base+'tx/'+q.txid;
      const options={redirect:'error'};
      const [raw,branch]=await Promise.all([getText(root+'/hex',options,9000,32768),json(root+'/merkle-proof',options,9000,5000)]);
      return inspectBatch(q,raw.trim(),branch,row);
    }));
    txCache.set(key,task.catch(err=>{txCache.delete(key);throw err;}));
  }
  return txCache.get(key);
}
function treeCard(d){
  const tx=d.tx||d.batchTx,root=d.root||d.batchTx?.root,headerRoot=d.headerRoot||
    (d.batchTx&&d.chain.length?display(unhex(d.chain[0].header).slice(36,68)):'');
  let text=tip('这次合并的是区块里的交易号。把交易指纹和相邻指纹按顺序拼起来，每层连续算两次 SHA-256，最后得到区块的交易树根（默克尔根）。');
  if(tx){
    text+=tip('这笔交易在区块中的索引为 '+tx.position+'（从 0 起）。证明给出了 '+tx.levels+' 层路径。');
    if(tx.levels)text+=more('查看交易到区块的 '+tx.levels+' 层路径',tip('下方运算使用原始字节顺序。浏览器显示的交易号和树根按字节倒序。')+
      select('branch',tx.path.map((x,i)=>(i+1)+' 层 · '+x.side+'侧指纹')));
  }
  if(root)text+=field('沿路径重算的交易树根',root);
  if(headerRoot)text+=field('区块 #'+d.height+' 头部的交易树根',headerRoot);
  if(d.batchTx)text+=tip('这里核对的是这笔合并交易。誓言到合并指纹之间还缺一段证明。');
  if(!root)text+=tip('取得交易的区块路径后，会同时列出计算结果和区块头记录。');
  return head(5,'核对区块里的交易',headerRoot&&headerRoot===root?'树根一致':'待核对',headerRoot&&root===headerRoot?'ok':'wait',text);
}
function chainCard(d){
  const count=Math.min(d.count||0,required),at=d.chain.length;
  const summary=d.offline?'已核对 6 块':d.count==null?'等待收录':count+' / 6';
  let html=tip('交易只写入一次。收录它的区块算第 1 次，后面每个新区块都记下前一个区块的指纹，接上一个就再加 1 次。');
  if(d.q)html+=tip('以下是合并交易的进度，仍在等这份誓言的完整证明。');
  html+='<div class="tr-blocks">';
  for(let i=0;i<required;i++){
    const row=d.chain[i],done=i<count;
    const description=i?'接上第 '+i+' 个新区块':'区块收录交易';
    const label='第 '+(i+1)+' 次　'+description;
    const date=row?beijing(row.time):'';
    const state=row?'#'+row.height:(done?'已确认':i===count?'等待中':'待确认');
    const h=`<span>${label}</span><em>${state}</em>`;
    if(row){
      const prior=display(unhex(row.header).slice(4,36));
      const match=i&&prior===d.chain[i-1].id;
      html+=`<details class="tr-block"><summary>${h}<time>${date} · 北京时间</time></summary>
        ${field('本区块哈希',row.id)}${field('头部记录的前一区块哈希',prior)}
        ${tip(match?'与上一个区块 #'+(row.height-1)+' 的哈希完全相同。':'这一块的交易树根用于核对交易是否被收录。')}
        ${field('区块头 · 80 字节',row.header)}</details>`;
    }else{
      html+=`<div class="tr-missing" data-filled="${done}">${h}${done?'<small>区块 #'+(d.height+i)+' · 区块头待核对</small>':''}</div>`;
    }
  }
  html+='</div>';
  if(at)html+=tip('点开各次确认可比对区块哈希。区块时间由矿工填写，是近似值，确认按区块顺序计算。');
  if(!d.offline&&d.count>required)html+=tip('累计已有 '+d.count+' 次确认，这里列出最早的 6 次。');
  return head(6,'六次区块确认',summary,count===required?'ok':count?'active':'wait',html);
}
function finishCard(d){
  const ok=d.offline||d.ready||d.main&&d.sealed;
  const first=d.attached?'签名原件能沿证明路径算到区块 #'+d.height+' 的交易树根。':'等待把原件指纹一路重算到区块头。';
  const second=d.sealed?'六个区块头的哈希、工作量和前后连接均已核对。':'取得连续六个区块头后，逐一检查哈希、工作量和前后连接。';
  const third=d.main?'本次核对的主网记录与凭证中的区块一致。':
    d.offline?'核对使用文件内保存的区块。要确认该区块仍在主网，请联网复核或与独立来源比对。':
      '还需联网核对主网区块。';
  const rows=[[d.attached,first],[d.sealed,second],[d.main,third]].map(([passed,t])=>
    `<div class="tr-check" data-pass="${!!passed}"><b>${passed?'✓':'·'}</b>${esc(t)}</div>`).join('');
  return head(7,'最终核对与离线凭证',d.offline?'离线通过':d.ready?'可导出':ok?'核对通过':'待完成',ok?'ok':'wait',
    rows+(d.tx&&d.attached?tip('本次重算共 '+d.steps.length+' 步。合并指纹 '+d.tx.merged+' 步，复原交易并计算交易号 '+d.tx.assembly.length+' 步，核对交易树 '+(d.tx.levels*3)+' 步。'):'')+
    tip(ok?'这份 HTML 保存签名原件、时间证明和六个区块头。它能说明这份原件在收录区块形成前已存在。':'全部核对通过后才开放 HTML 导出。文件会包含签名原件、时间证明和六个区块头。'));
}
export function renderTrace(d){
  return `<div class="tr-wrap">
    <div class="tr-top"><b>从原件到区块</b><span>${esc(d.r.id.slice(0,12).toUpperCase())}</span></div>
    ${entry(d)}${mergeCard(d)}${txCard(d)}${treeCard(d)}${chainCard(d)}${finishCard(d)}
    <div class="tr-foot">时间均为北京时间。设备时间可调整，区块时间为近似值。署名由发誓人填写。</div>
  </div>`;
}


function draw(el,d){
  // Keep the reader's position when the advisory or a newer proof arrives.
  const was=[...el.querySelectorAll('.tr-more,.tr-block')].filter(a=>a.open).map(a=>a.querySelector('summary').textContent);
  const choices=Object.fromEntries([...el.querySelectorAll('[data-picker]')].map(p=>[p.dataset.picker,p.querySelector('select').selectedIndex]));
  el.innerHTML=renderTrace(d);
  for(const details of el.querySelectorAll('.tr-more,.tr-block')){
    if(was.includes(details.querySelector('summary').textContent))details.open=true;
  }
  for(const picker of el.querySelectorAll('[data-picker]')){
    const type=picker.dataset.picker;
    const input=picker.querySelector('select'),out=picker.querySelector('.tr-op');
    const buttons=picker.querySelectorAll('button');
    const show=i=>{
      if(i<0||i>=input.options.length)return;
      input.selectedIndex=i;
      buttons[0].disabled=i===0;buttons[1].disabled=i===input.options.length-1;
      out.innerHTML=type==='merge'?mergeStep(d,i):branchStep({...d,tx:d.tx||d.batchTx},i);
    };
    input.onchange=()=>show(input.selectedIndex);
    for(const button of buttons)button.onclick=()=>show(input.selectedIndex+Number(button.dataset.jump));
    show(Math.min(choices[type]||0,input.options.length-1));
  }
}
export async function mountTrace(el,r,options={}){
  const key=Symbol();el.generation=key;
  const current=()=>el.isConnected&&el.generation===key;
  try{
    const d=await traceData(r,options);
    if(!current())return;
    draw(el,d);
    // No background requests from an opened file. A pending page fetches only
    // public block and transaction identifiers, never the vow or its fingerprint.
    if(!options.live||!d.q?.height||!d.count)return;
    const q=d.q;
    try{
      const t={height:q.height,hash:q.hash,reached:Math.min(required,q.confirmations)};
      if(d.chain.length<t.reached)d.chain=await timesFor(t);
      if(!current()||!d.chain?.length)return;
      draw(el,d);
      d.batchTx=await observeBatch(q,d.chain[0]);
      if(current())draw(el,d);
    }catch{/* The verified receipt and reported depth are still available. */}
  }catch{
    if(current())el.textContent='这份数据无法完整重算。请刷新进度或重新导入原件。';
  }
}
export function bindTrace(panel,r,v,live=false){
  const target=panel.querySelector('[data-trace]');
  panel.hidden=!r||v.k==='bad';
  if(panel.hidden){panel.ontoggle=null;target.generation=null;target.replaceChildren();delete panel.traceKey;return;}
  const base=v.block||v.local||r.localHeader;
  const prior=v.local||r.localHeader;
  const block=base&&prior?.hash===base.hash&&!base.successors&&prior?.successors?
    {...base,successors:prior.successors}:base;
  const options={block,batch:v.batch,online:v.good,exportable:v.exportable,offline:v.k==='local',live};
  const key=JSON.stringify([r.id,r.receiptNote,r.stamps,r.proof,block?.hash,block?.proof,block?.confirmations,block?.successors?.length,
    v.batch?.txid,v.batch?.confirmations,v.batch?.hash,options.online,options.exportable,options.offline]);
  const open=()=>{
    if(!panel.open||panel.traceKey===key)return;
    panel.traceKey=key;
    if(!target.firstChild)target.textContent='正在用原件重算…';
    mountTrace(target,r,options);
  };
  panel.ontoggle=open;open();
}

