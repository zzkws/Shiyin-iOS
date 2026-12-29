import {attachKeyPanel} from './key-panel.js';
import {networkVerdict,paintReview,resultFromRows} from './review.js';
import {reviewSources,emptyReview,reviewTarget} from './review-sources.js';
import {bindTrace} from './trace.js';
// A complete letter is a self-contained reader. The initial check and every
// detail expansion are local. Only an explicit button can initiate a request.
import {renderProgress} from './confirmations.js';
import {fileBackup,readPack,beijing,series,fileBase} from './letter.js';
import {detached,receiptInfo} from './ots.js';
import {journey,progressHTML,howHTML} from './progress.js';
const get=id=>document.getElementById(id);
const write=(id,s)=>{get(id).textContent=s;};
const hide=(id,hidden=true)=>{get(id).hidden=hidden;};
const bridge=document.body.hasAttribute('data-shiyin-reader')&&window.webkit?.messageHandlers?.shiyin;
let entry=null,lastNative=null,busy=false,unresolved=false;
function integrity(r){
  if(['vow-title','oath','signer','created','serial'].some(id=>document.querySelectorAll('#'+id).length!==1)||
    get('vow-title').textContent!==(r.title??'')||get('oath').textContent!==r.text||get('signer').textContent!==(r.by||'匿名')||
    get('created').textContent!==beijing(r.time)||get('serial').textContent!==series(r))
      throw Error('展示与原件不符');
}
function add(where,tag,s){
  const el=document.createElement(tag);el.textContent=s;get(where).append(el);return el;
}
function info(where,title,text){add(where,'b',title);add(where,'code',text);}
function url(title,link){
  const a=add('chain','a',title+' ↗');a.rel='noopener noreferrer';a.href=link;a.target='_blank';
}
function save(data,ext,type){
  if(!entry)return;
  integrity(entry.r);
  const link=document.createElement('a');
  link.download=fileBase(entry.r)+'.'+ext;
  link.href=URL.createObjectURL(new Blob([data],{type}));
  link.hidden=true;document.body.append(link);link.click();link.remove();
  setTimeout(()=>URL.revokeObjectURL(link.href),45000);
}
function files({r,local}){
  get('txt').onclick=()=>save(r.raw,'txt','text/plain;charset=utf-8');
  get('json').onclick=()=>save(JSON.stringify(fileBackup(r,local),null,2)+'\n','json','application/json');
  get('ots').onclick=()=>save(detached(r),'txt.ots','application/octet-stream');
  write('digest',r.id);write('key',r.key);write('sig',r.signature);
  write('savehint','签名原件和 .ots 也能交给独立工具核验。');
  write('path','');
  info('path','从签名原件重算的默克尔根',local.root);
  info('path','随附区块中的默克尔根',local.headerRoot);
  info('path','所附区块 #'+local.height+' 的哈希',local.hash);
  if(local.chain.length===6)info('path','第 6 次确认 · 区块 #'+local.chain[5].height,local.chain[5].id);
  write('compare-label','用其他可信来源的区块 #'+local.height+' 哈希核对');
  hide('compare',false);
  get('trusted').oninput=()=>{
    const s=get('trusted').value.trim().toLowerCase();
    const valid=/^[0-9a-f]{64}$/.test(s);
    get('comparison').dataset.match=valid?String(s===local.hash):'';
    write('comparison',!s?'':!valid?'请粘贴完整的 64 位十六进制区块哈希。':
      s===local.hash?'与提供的区块哈希一致。':'哈希不一致。请核对区块高度和凭证来源。');
  };
  get('trusted').oninput();
}
function paint(c){
  const valid=!!entry?.local&&!c.invalid;
  const verdict=networkVerdict(entry?.local,c.results?.btc,c.checking);
  const local=journey({...entry,file:true,invalid:!valid});
  if(valid)local.note='已在本机核对原件、署名和文件随附的区块证明。';
  const v=verdict.kind==='success'&&valid?journey({...c,file:true}):local;
  // Constrain a green result to the supplied bytes. Only the separate
  // review control can attest to a fresh network check.
  const check=get('local-check');
  check.dataset.state=valid?'verified':'failed';
  write('heading',valid?'离线核验通过':'离线核验未通过');
  write('desc',valid?'原文、署名和随附的区块证明一致。':'无法确认原文或证明。请核对原始文件。');
  write('blockCount',valid?'已核对 6 个区块':'');
  hide('milestones',!valid);
  if(valid)renderProgress(get('summary'),progressHTML(local),local);
  else get('summary').replaceChildren();
  if(verdict.conflict)unresolved=true;
  if(verdict.kind==='success'&&valid)unresolved=false;
  hide('past-warning',!valid||!unresolved||verdict.conflict);
  write('past-warning',unresolved?'此前查到不一致的主网记录。重新复核通过前，差异仍未排除。':'');
  bindTrace(get('journey'),valid?entry.r:null,v);
  attachKeyPanel(get('key-check'),valid?entry.r:null);
  hide('online-review',!valid);hide('how',!valid);hide('evidence',!valid);
  hide('download',!valid||!!bridge||unresolved||!!c.checking);
  write('chain','');
  if(!valid)return;
  get('explain').innerHTML=howHTML(v);
  paintReview(get('online-review'),get('refresh'),verdict,c.stamp||Date.now());
  const b=v.block;
  if(!b)return;
  if(b.txid){
    info('chain','已核对的比特币交易',b.txid);
    url('查看交易','https://mempool.space/zh/tx/'+b.txid);
  }
  info('chain','比特币区块 #'+b.height,b.hash);
  url('查看主网区块','https://mempool.space/zh/block/'+b.hash);
  info('chain','本轮结果一致的来源',b.providers.join(' · '));
}
async function openLocal(){
  const metas=document.querySelectorAll('meta[name="shiyin-proof"]');
  if(metas.length!==1)throw Error('凭证不完整');
  const {r,local}=await readPack(metas[0].content);
  integrity(r);
  if(!local||local.chain.length!==6||!r.proof)throw Error('缺少完整凭证');
  entry={r,local,receipts:await receiptInfo(r),path:{root:local.root}};
  files(entry);
  return entry;
}
function fail(){
  entry=null;paint({invalid:true});
}
function renderReply(rows,checking,stamp){
  const result=resultFromRows(entry,rows);
  const c={...entry,stamp,checking,recheckingBTC:checking,results:{btc:result},file:true};
  paint(c);
}
async function verifyOnline(){
  if(busy||!entry)return;
  if(bridge){
    renderReply(emptyReview(),true);
    try{bridge.postMessage('refresh');}catch{paint({...entry,results:{btc:{error:true}}});}
    return;
  }
  busy=true;
  try{
    // Clear all prior results before starting; every tap runs a new round.
    integrity(entry.r);
    renderReply(emptyReview(),true);
    const c=await openLocal();
    const rows=await reviewSources(c.local,partial=>{
      const verdict=networkVerdict(c.local,resultFromRows(c,partial),true);
      if(verdict.conflict)unresolved=true;
      paintReview(get('online-review'),get('refresh'),verdict);
    });
    integrity(c.r);
    renderReply(rows,false,Date.now());
  }catch{fail();}finally{busy=false;}
}
// The native renderer never sends an imported script or URL to this bridge.
// It supplies per-source results for the same document and the current run.
function receive(state){
  lastNative=state;
  if(!entry||!state||entry.r.id!==state.id)return;
  try{
    integrity(entry.r);
    unresolved=state.conflict===true;
    if(state.review){
      if(state.review.height!==reviewTarget(entry.local).height)throw Error('复核区块不匹配');
      renderReply(state.review.rows,state.checking,state.time);
    }else if(state.failed)paint({...entry,results:{btc:{bad:true}},stamp:state.time});
    else paint({...entry});
  }catch{fail();}
}
if(bridge)window.shiyinReceive=receive;
get('refresh').onclick=verifyOnline;
write('heading','正在核验凭证…');
write('desc','正在本机核对原文、署名和随附的区块。');
openLocal().then(c=>{paint(c);if(bridge&&lastNative)receive(lastNative);}).catch(fail);
