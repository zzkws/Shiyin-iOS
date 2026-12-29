// A local signature check and a fresh mainnet lookup are separate facts.
// A timeout is not a disagreement and an early majority is never a verdict.
import {completed} from './progress.js';
import {beijing} from './letter.js';
import {minimum,sources,statuses,reviewTarget,tally} from './review-sources.js';

export function resultFromRows(entry,rows){
  const report=tally(rows,reviewTarget(entry.local));
  const result={report};
  if(report.disagreed.length)result.bad=true;
  else if(report.passed){
    result.value={...entry.local,sources:report.matched.length,
      providers:report.matched.map(s=>s.id),proof:entry.r.proof,
      confirmations:entry.local.chain.length};
  }else if(!report.pending)result.error=true;
  return result;
}
export function networkVerdict(local,state,checking=false){
  const report=state?.report;
  const button='再次联网复核';
  const fail=(detail,conflict=false)=>({kind:'failed',title:'联网复核失败',detail,button,conflict,report});
  const bad=report?.disagreed||[];
  const warning=bad.map(s=>s.name).join('、')+' 与凭证不一致。';
  if(checking||report?.pending)return {kind:'checking',title:'正在联网复核',
    detail:bad.length?warning+'仍在等待其他来源。':'等各家返回结果或超时后，再给出结论。',button:'复核中…',report,conflict:!!bad.length};
  if(!state)return {kind:'idle',title:'尚未联网复核',detail:'将查询 '+sources.length+' 家来源。只发送公开的区块高度，不发送誓言和署名。',button:'联网复核'};
  if(bad.length)return fail(warning+'即使其他来源一致，本次也不通过。',true);
  const b=state.value;
  if(state.bad||b&&(!local||b.height!==local.height||b.hash!==local.hash||b.header!==local.header||
    b.headerRoot!==local.root||local.successors&&b.successors&&
    (local.successors.length!==b.successors.length||local.successors.some((s,i)=>s!==b.successors[i]))))
    return fail('区块数据不一致。请稍后重试或核对文件来源。',true);
  if(report&&!report.passed){
    if(report.matched.length===1)return fail('仅 1 家与凭证一致，至少需要 '+minimum+' 家才能交叉确认。');
    return fail('没有查到有效的主网记录。离线核验结果仍然保留。');
  }
  if(state.error||!b)return fail('未能取得主网区块数据。请检查网络或稍后重试。');
  if(!Number.isSafeInteger(b.sources)||b.sources<minimum||report&&report.matched.length!==b.sources)
    return fail('需要至少 '+minimum+' 家来源一致。请稍后重试。');
  if(!completed(b))return fail('当前未能确认这笔记录已满 6 次确认，请稍后重试。');
  if(local.successors?.length===5&&b.successors?.length!==5)
    return fail('已查到收录区块，但后续五个区块的数据不完整。请稍后重试。');
  return {kind:'success',title:'联网复核成功',button,report,detail:
    local.successors?.length===5?'凭证中的 6 个区块与主网记录一致。':'原件与收录区块一致。'};
}

function sourcePanel(panel,report){
  const board=panel.querySelector('[data-statistics]');
  if(!board?.replaceChildren)return;
  const details=panel.querySelector('[data-sources]');
  board.hidden=details.hidden=!report;
  if(!report){board.replaceChildren();details.open=false;return;}
  const {total,found,matched,disagreed,offline,pending,other,target,list}=report;
  const el=(tag,text,kind)=>{
    const e=document.createElement(tag);
    if(text!=null)e.textContent=text;
    if(kind)e.className=kind;
    return e;
  };
  const status=el('p','共查 '+total+' 家，'+found+' 家查到记录'+(pending?'，'+pending+' 家查询中':'')+'。','rv-status');
  const grid=el('div',null,'rv-grid');
  for(const [n,label,tone] of [[matched.length,'一致','good'],[disagreed.length,'不一致','bad'],[offline,'未连上','away']]){
    const box=el('div',null,'rv-metric');
    if(n)box.dataset.tone=tone;
    box.append(el('b',n+' 家'),el('span',label));grid.append(box);
  }
  board.replaceChildren(status,grid);
  if(other)board.append(el('p','另有 '+other+' 家已响应，但没有返回有效记录。','rv-other'));
  const inside=details.querySelector('[data-source-rows]');
  inside.replaceChildren();
  for(const s of list){
    const line=el('li');
    const bad=disagreed.includes(s);
    line.dataset.tone=bad?'bad':s.state==='match'?'good':'neutral';
    const name=el('div');
    name.append(el('b',s.name));
    if(s.id!==s.name)name.append(el('small',s.id));
    const label=(bad?'! ':s.state==='match'?'✓ ':'')+statuses[s.state];
    line.append(name,el('span',label));
    if(s.state==='mismatch'&&s.hash)line.append(el('code',s.hash));
    if(s.state==='different')line.append(el('small',s.hash?'与前一区块的连接不符。':'同一高度返回了多条主链记录。'));
    inside.append(line);
  }
  details.querySelector('[data-anchor]').textContent='本次查询第 6 个区块 #'+target.height+'。它与前 5 个区块逐一相连，这些连接已在本机核对。';
  const expected=details.querySelector('[data-expected]');
  expected.textContent=target.hash;
}
export function paintReview(panel,button,verdict,stamp){
  panel.dataset.state=verdict.kind;
  panel.dataset.conflict=String(!!verdict.conflict);
  const terminal=['success','failed'].includes(verdict.kind);
  const title=panel.querySelector('[data-verdict]');
  title.textContent=verdict.title;
  panel.querySelector('[data-reason]').textContent=verdict.detail;
  const date=panel.querySelector('[data-review-time]');
  date.hidden=!terminal||!stamp;
  date.textContent=date.hidden?'':'北京时间　'+(typeof stamp==='string'?stamp:beijing(stamp));
  sourcePanel(panel,verdict.report);
  button.textContent=verdict.button;
  button.disabled=verdict.kind==='checking';
}
