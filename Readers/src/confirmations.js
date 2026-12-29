// Render the measured depth or the sequence checked inside a complete file.
import {number,identity,required,verifiedTimes} from './headers.js';
export {checkedHeaders,verifiedTimes,required} from './headers.js';
import {beijing} from './letter.js';
export function confirmationTrail(v){
  if(['send','absent','read','reading','bad'].includes(v.k))return null;
  const offline=v.k==='local',src=v.block||v.batch||(offline?v.local:null);
  const chain=(src?.chain||v.local?.chain)?.[0]?.id===src?.hash?(src?.chain||v.local?.chain):null;
  const height=number(src?.height,1)?src.height:null;
  const hash=identity(src?.hash)?src.hash:null;
  const count=offline?(chain?.length===required?required:null):height&&number(src?.confirmations,1)?src.confirmations:
    !height&&src?.confirmations===0?0:null;
  const service=number(v.batch?.target,1,144)?v.batch.target:null;
  const reached=Math.min(required,count??0);
  const status=offline?'已核对 6 / 6 个区块':count===null?'进度待查':!count?'等待收录':
    '已确认 '+reached+' / 6';
  const caption=offline?'文件内的 6 个区块依次相连，已逐个核对。':count===null?'收到区块信息后，这里会显示实际进度。':
    !count?'交易被收录时算第 1 次。':
    count<required?'还需 '+(required-count)+' 个新区块 · 下一块 #'+(height+count):
    !v.block?(service>count?'已达 6 次，服务要求 '+service+' 次确认。':'累计 '+count+' 次确认，等待完整证明。'):
    '区块 #'+height+' · 累计 '+count+' 次确认';
  const note=offline?(v.file?'以上六次核对使用文件随附的区块头。当前主网的复核结果在下方单独显示。':'这里只检查文件中的区块和它们的连接，未查询当前主网。'):service&&service!==required?
    '这份回执要求 '+service+' 次确认。誓言印章至少等 6 次，还会用完整证明核对誓言和署名。':
    'OpenTimestamps 默认等 6 次。后面接的区块越多，原来的记录就越难被替换。誓言印章还会用完整证明核对誓言和署名。';
  const rows=Array.from({length:required},(_,i)=>{
    const done=i<reached,next=count!==null&&i===reached;
    return {n:i+1,label:i?'接上第 '+i+' 个新区块':'交易被区块收录',
      height:height&&count?height+i:null,done,next,
      status:offline?'已核对':count===null?'待核对':done?'已确认':next?'等待中':'待确认'};
  });
  return {count,status,caption,height,hash,rows,note,reached,offline,chain};
}
export function trailHTML(v,time=''){
  const t=confirmationTrail(v);
  if(!t||t.count===null)return '';
  const known=t.count!==null;
  const tiles=known?`<span aria-hidden="true" class="sy-numbers">${t.rows.map(r=>
    `<i class="${r.done?'past':r.next?'next':'later'}">${r.n}</i>`).join('')}</span>`:'';
  const rows=t.rows.map(r=>`<li data-confirmation="${r.n}" data-confirmed="${r.done}" data-next="${r.next}">
    <div><b>第 ${r.n} 次　${r.label}</b><em>${r.status}</em></div>
    ${r.height?`<small>${r.done?'区块':'等待区块'} #${r.height}</small>`:''}</li>`).join('');
  return `<div class="when sy-depth">${time}
    <details class="sy-trail"><summary><span class="sy-caption"><strong>${t.status}</strong>
      <span class="sy-open">${known?(t.count>6?'查看前 6 次':'查看每次确认'):'6 次确认怎么算？'}</span>
      <span class="sy-close">收起确认详情</span></span>${tiles}</summary>
    <small>${t.caption}</small><p>同一笔交易只写入一次。收录它的区块算第 1 次，后面每接一个新区块就加 1 次。</p>
    <ol aria-label="六次确认明细">${rows}</ol>
    <small data-times>${known?'':'暂未查到区块信息，以上仅说明每次确认的含义。'}</small>
    <p>${t.note}</p><button type="button" class="sy-fold">收起确认详情</button>
    </details></div>`;
}
const saved=new Map();
export function timesFor(t){
  const key=t.hash+':'+t.height+':'+t.reached;
  if(!saved.has(key)){
    if(saved.size>=16)saved.delete(saved.keys().next().value);
    saved.set(key,verifiedTimes(t).catch(err=>{saved.delete(key);throw err;}));
  }
  return saved.get(key);
}
function fillTimes(details,t){
  if(!details.open||!t.hash||!t.height||!t.reached||details.dataset.loading)return;
  details.dataset.loading='1';
  const msg=details.querySelector('[data-times]');
  msg.textContent='正在核对区块时间…';
  const attached=t.chain?.length>=t.reached?t.chain.slice(0,t.reached):null;
  if(t.offline&&!attached){msg.textContent='文件未附完整区块记录。';return;}
  (attached?Promise.resolve(attached):timesFor(t)).then(values=>{
    if(!details.isConnected||!values)return;
    for(const [i,item] of values.entries()){
      const target=details.querySelector('[data-confirmation="'+(i+1)+'"] small');
      if(t.offline){
        target.textContent='区块 #'+item.height+'  ·  '+beijing(item.time).slice(5);continue;
      }
      const a=document.createElement('a');
      a.href='https://mempool.space/zh/block/'+item.id;a.rel='noreferrer noopener';
      a.target='_blank';
      a.textContent='区块 #'+item.height+'  ·  '+beijing(item.time).slice(5)+' ↗';
      target.replaceChildren(a);
    }
    msg.textContent='按区块顺序计数。时间由矿工填写，可能与设备时钟有偏差。'+(t.offline?'':'点按可查看区块。');
  }).catch(()=>{
    delete details.dataset.loading;
    msg.textContent='区块时间暂不可用，确认数来自本次查询。';
  });
}
export function renderProgress(root,html,v){
  const previous=root.querySelector('.sy-trail'),show=previous?.open;
  const focused=previous?.querySelector('summary')===document.activeElement;
  root.innerHTML=html;
  const details=root.querySelector('.sy-trail');
  if(!details)return;
  const t=confirmationTrail(v);
  let preserve=!!show;
  details.addEventListener('toggle',()=>{
    if(details.open&&!preserve){
      const summary=details.querySelector('summary');
      const rect=details.getBoundingClientRect();
      if(rect.top<0||rect.bottom>window.innerHeight)summary.scrollIntoView({block:'start',behavior:matchMedia('(prefers-reduced-motion:reduce)').matches?'instant':'smooth'});
    }
    preserve=false;
    fillTimes(details,t);
  });
  details.querySelector('.sy-fold').onclick=()=>{
    details.open=false;const summary=details.querySelector('summary');
    summary.focus({preventScroll:true});summary.scrollIntoView({block:'nearest'});
  };
  if(show)details.open=true;
  if(focused)details.querySelector('summary').focus({preventScroll:true});
}
