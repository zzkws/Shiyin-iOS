// Only cryptographically checked results from readBitcoin can close the last
// step. The elapsed time, a receipt, a block advisory and the UI never can.
import {beijing} from './letter.js';
import {trailHTML,required} from './confirmations.js';

export const stepNames=['OpenTimestamps','比特币记录','离线凭证'];
const marks={ok:'已完成',now:'正在处理',wait:'等待中',later:'待进行',bad:'未通过'};
const esc=s=>String(s).replace(/[&<>"']/g,t=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[t]));
export function completed(b){
  return !!b&&Number.isSafeInteger(b.sources)&&b.sources>=2&&Number.isSafeInteger(b.confirmations)&&b.confirmations>=required;
}

// File export requires the full proof and all six validated, linked headers.
// An advisory, a receipt, or a local snapshot alone never unlocks this.
export function canExport(c){
  const b=c?.results?.btc?.value;
  return !!(!c?.invalid&&!c?.results?.btc?.bad&&completed(b)&&b.proof&&b.proof===c.r?.proof&&
    b.successors?.length===required-1&&b.chain?.length===required&&b.chain[0]?.id===b.hash&&
    b.chain[0]?.header===b.header&&b.successors.every((h,i)=>b.chain[i+1]?.header===h));
}
export function batchProgress(q){
  if(!q?.height||!Number.isSafeInteger(q.target)||q.target<1||q.target>144||
     !Number.isSafeInteger(q.confirmations)||q.confirmations<0)return null;
  const left=Math.max(0,q.target-q.confirmations);
  const label=left?'已确认 '+q.confirmations+' / '+q.target:q.confirmations+' 次确认';
  const short=left?'比特币确认 '+q.confirmations+'/'+q.target:'等待完整证明';
  return {left,label,short};
}
export function journey(c,job){
  const r=c.r||{},state=c.results?.btc,block=state?.value;
  const checking=!!(c.recheckingBTC||c.checking&&!state);
  const attached=!!r.proof;
  const path=c.path;
  const waiting=!!c.receipts?.some(x=>!x.bad);
  const batch=path||block||state?.bad||!waiting?null:Object.values(c.batches||{})
    .filter(x=>x&&/^[0-9a-f]{64}$/.test(x.txid)&&Number.isSafeInteger(x.confirmations)&&x.confirmations>=0)
    .sort((a,b)=>b.confirmations-a.confirmations)[0];
  const rows=(middle,last='later',first='ok')=>[first,middle,last].map((mark,i)=>({mark,title:stepNames[i],detail:marks[mark]}));
  function screen(k,heading,note,steps,data={}){
    return {k,heading,note,steps,hasSlip:!!(r.stamps?.length||r.receiptNote),receivedAt:r.receiptAt||null,calendarAt:c.receipts?.length===1?c.receipts[0].calendarAt:null,good:k==='ok',file:!!c.file,exportable:canExport(c),...data};
  }
  if(c.invalid)return screen('bad','原件核验未通过','原文、署名或随附的证明不一致。请向分享人索取原始文件。',rows('later','later','bad'));
  if(c.reading)return screen('reading','正在核对原件','正在检查誓言和署名。',rows('later','later','now'));
  if(state?.bad)return screen('bad','证明核验未通过','凭证与核验结果不符。请核对原始文件。',path?rows('ok','bad'):rows('bad'));
  if(block){
    const enough=completed(block);
    if(enough)return screen('ok','比特币主网核验通过','这份誓言和署名在该区块形成前就已存在。',rows('ok','ok'),{block,local:c.local});
    const one=block.sources<2;
    return screen('confirming',one?'等待第二个来源核对':'等待更多区块确认',
      one?'一个来源已匹配，联网后将自动复核。':'已匹配区块，达到 6 次确认后再完成核验。',block.confirmations<required?rows('wait'):rows('ok','wait'),{block,local:c.local});
  }
  if(attached&&c.local?.chain?.[0]?.id===c.local?.hash&&c.local?.hash){
    const tail=checking?'正在联网复核主网。':state?.error?'联网复核暂不可用。':'尚未联网复核主网。';
    return screen('local','离线核验通过','原文和署名与所附区块的证明一致。'+tail,rows('ok','ok'),{local:c.local,checking});
  }
  if(path||attached){
    if(checking)return screen('verify','正在核对比特币主网','已取得时间证明，正在核对区块记录。',rows('ok','now'));
    return screen('offline','等待联网核验',c.local?'文件中的证明与区块头匹配，还需联网核对主网。':'文件附有时间证明，联网后将重新核对。',rows('ok','wait'));
  }
  if(!waiting){
    if(job?.submitting||c.sending)return screen('send','誓言已签署','正在提交数字指纹。',rows('now'));
    if(r.stamps?.length&&c.receipts==null)return screen('read','正在读取回执','誓言和署名已核对。',rows('now'));
    if(r.stamps?.length)return screen('bad','回执核验未通过','请使用完整的原始文件。',rows('bad'));
    return screen('absent','只有签名，尚无回执',c.canPublish?'联网后可重试，无需重新签署。':'请向发誓人索取进度链接。',rows('wait'));
  }
  if(batch){
    if(batchProgress(batch)?.left===0)return screen('batch','等待完整证明','合并交易已达到确认要求。收到证明后会自动核对这份誓言。',rows('wait'),{batch});
    return screen('batch',batch.height?'合并交易已入块':'合并交易已发出',
      batch.height?'这笔交易被收录算第 1 次，之后每接一个区块加 1 次。':'正在等比特币收录这笔交易，随后还要核对这份誓言。',rows('wait'),{batch});
  }
  if(checking)return screen('ask','正在查询时间证明','已收到回执，无需再次提交。',rows('now'));
  if(state?.error)return screen('unclear','已收到回执，等待证明','暂时查不到最新进度。稍后打开进度链接即可。',rows('wait'));
  return screen('pending','等待比特币证明','已收到回执，可以先离开。打开进度链接会自动查询。',rows('wait'));
}
// The status and explanation are next to the step they describe.
export function stages(v){
  const q=v.batch;
  let main='',detail='',last='待生成',note='';
  switch(v.k){
    case 'reading':main='待查询';break;
    case 'read':main='查询中';detail='正在读取回执。';break;
    case 'send':main='提交中';detail='原件已保存，正在提交数字指纹。';note='收到回执即可分享进度链接。';break;
    case 'absent':main='未提交成功';detail=v.note;break;
    case 'ask':main='查询中';detail='已收到回执，无需再次提交。';note='完成六次确认并核对原件后，将生成 HTML。';break;
    case 'pending':case 'unclear':
      main=v.k==='unclear'?'待查询':'等待中';detail=v.k==='unclear'?'暂时查不到最新进度，无需重新发誓。':'还没收到交易进度，暂时无法显示确认次数。';
      note='完成六次确认并核对原件后，将生成 HTML。';break;
    case 'batch':{
      const left=batchProgress(q)?.left;
      if(left===0){main='已确认';detail='';}
      else if(left){main='确认中';detail='交易已收录，还需 '+left+' 个新区块。';}
      else{main='待收录';detail='合并交易已发出，等待区块收录。';}
      note=left===0?'正在等待完整证明，收到后自动核对原文和署名。':'完成六次确认并核对原件后，将生成 HTML。';break;
    }
    case 'verify':main='已有证明';last='核验中';note='正在核对比特币主网记录。';break;
    case 'offline':main='已有证明';last='待联网';note='联网后会自动核验，无需再次发誓。';break;
    case 'local':main='已附区块';last='离线通过';note=v.note;break;
    case 'confirming':main=v.steps[1].mark==='ok'?'已记录':'确认中';last='待复核';note=v.note;break;
    case 'ok':main='已记录';last=v.file?'主网通过':v.exportable?'可导出':'准备中';
      note=v.file||v.exportable?v.note:'主网核验通过，正在补齐离线所需的区块。';break;
    case 'bad':
      if(v.steps[0].mark==='bad'){main='无法核对';}
      else main=v.steps[1].mark==='ok'?'已有证明':'异常';
      last='未通过';note=v.note;break;
  }
  const rows=v.steps.map((s,i)=>({...s,mark:v.k==='bad'&&i===2?'bad':s.mark,status:['',main,last][i],note:['',detail,note][i]}));
  if(v.k==='ok'&&!v.file&&!v.exportable)rows[2].mark='now';
  let mark='ok',status=v.hasSlip?'已收回执':'已有证明';
  let text=v.receivedAt?'设备接收时间　'+beijing(v.receivedAt):
    v.calendarAt?'回执时间索引　'+beijing(v.calendarAt):'未附设备接收时间。';
  if(['absent','send','read','reading','bad'].includes(v.k)){
    const failed=v.k==='bad',missing=v.k==='absent',sending=v.k==='send';
    mark=failed?'bad':missing?'wait':'now';
    status=failed?'待核对':missing?'未收回执':sending?'提交中':'核对中';
    text=failed?'':missing?v.note:sending?'正在提交原件的数字指纹。':'正在读取签名与回执。';
    if(!failed)rows[1]={...rows[1],mark:'later',status:'待收录',note:''};
  }
  rows[0]={...rows[0],mark,status,note:text};
  return rows;
}
export function stampCard(view){
  const b=view.block||view.local;
  const time=b?`<div class="sy-block-date"><span>区块 #${Number(b.height)}</span> <time>${beijing(b.time)}</time></div>`:'';
  return time+trailHTML(view);
}
export function progressHTML(view){
  return `<div class="sy-proof ${view.good||view.k==='local'?'done':view.k==='bad'?'problem':'pending'}" data-step="${view.k}">
    <h2 id="heading" class="a11y">${esc(view.heading)}</h2>
    <ol class="sy-flow" aria-label="核验进度">${stages(view).map(({mark,title,status,note},i)=>`<li class="${mark}">
    <div class="sy-stage"><span class="pin" aria-hidden="true">${mark==='ok'?'✓':mark==='bad'?'!':mark==='wait'?'◷':mark==='now'?'…':'·'}</span>
    <b>${esc(title)}</b><strong>${esc(status)}</strong></div>
    ${note?`<p>${esc(note)}</p>`:''}${i===1?stampCard(view):''}</li>`).join('')}</ol>
  </div>`;
}
export function howHTML(view){
  const steps=['设备把正文、署名和随机数一起签署，再提交原件的数字指纹。回执表示服务已接收。接收时间由签署设备记录，不能代替区块时间。',
  '多份指纹逐层合并，合并指纹放入交易的数据输出（OP_RETURN）。区块收录这笔交易算第 1 次，后面每接一个区块再加 1 次。',
  '满 6 次后，按完整证明从原件重算到区块头。与主网核对通过后就能导出 HTML。'];
  return `<div class="how">${steps.map((s,i)=>`<p><b>${stepNames[i]}</b>${s}</p>`).join('')}
  <p>打开 HTML 可离线核对原件与所附区块。要确认区块仍在主网，可联网复核或比对独立取得的区块哈希。</p></div>`;
}
