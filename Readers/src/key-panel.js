import {beginCheck,matchesKnownKey} from './key-check.js';
import {sha,hex} from './protocol.js';

// All user-controlled values go through textContent or value. In a portable
// file only the verifier is available. It has no link to key storage.
export function attachKeyPanel(panel,r){
  if(!r){
    panel.cancelCheck?.();panel.checkID=null;panel.hidden=true;
    panel.querySelector('[data-keys]').replaceChildren();
    return;
  }
  panel.hidden=false;
  if(panel.checkID===r.id)return;
  panel.cancelCheck?.();
  panel.checkID=r.id;
  const root=panel.querySelector('[data-keys]');
  root.innerHTML=`<div class="ky-info"><strong>原件签名有效</strong><p>发誓人用私钥签名，原件里有配对的公钥。用这把公钥，能核对对方现在是否还能用原私钥签名。</p>
    <div class="ky-print"><span>公钥指纹 · SHA-256</span><code data-id></code></div></div>
    <details class="ky-known"><summary>核对已知公钥</summary>
      <label>粘贴从可信渠道拿到的公钥或完整公钥指纹<textarea data-known rows="2" maxlength="128" autocomplete="off" autocapitalize="none" spellcheck="false" dir="ltr"></textarea></label>
      <button type="button" data-compare disabled>比对公钥</button>
      <p data-match data-result role="status"></p>
    </details>
    <div><p data-purpose>想确认对方还能使用这份誓言的签名密钥？把一次性核对码发给对方，请对方签名回应。</p>
      <div data-session hidden>
        <label>① 把核对码发给对方<textarea readonly rows="3" data-query aria-label="本次核对码" dir="ltr"></textarea></label>
        <button type="button" data-copy="query">复制核对码</button>
        <p>请对方在原来的 iPhone 上打开这份誓言，轻点署名，选择「回应对方的核对码」。</p>
        <p>核对码 5 分钟内有效。请保持本页打开，生成新码会让旧码失效。</p>
        <label>② 粘贴对方的回应码<textarea data-input="answer" rows="3" maxlength="120" autocomplete="off" autocorrect="off" spellcheck="false" autocapitalize="none" placeholder="SYA1. 开头" dir="ltr"></textarea></label>
        <button type="button" data-test class="ky-action" disabled>核对回应</button>
      </div>
    </div>
    <p data-result role="status" aria-live="polite" aria-atomic="true"></p>
    <button type="button" data-new class="ky-action">生成核对码</button>
    <p class="ky-warning">核对只能证明对方能使用原私钥。署名由本人填写，真实身份需另行确认。请勿索取或发送私钥。</p>`;
  const find=sel=>root.querySelector(sel);
  const result=find('[data-result]:not([data-match])'),holder=find('[data-session]'),again=find('[data-new]');
  const response=find('[data-input="answer"]');
  const prompt=find('[data-purpose]'),verify=find('[data-test]');
  let session=null,timer=null,revision=0;
  const current=()=>panel.isConnected&&panel.checkID===r.id&&root.contains(again);
  const notify=(text,kind='')=>{result.dataset.type=kind;result.textContent=text;};
  const stop=()=>{
    revision++;clearTimeout(timer);session?.cancel();session=null;
    holder.hidden=true;response.value='';find('[data-query]').value='';
    verify.disabled=true;
    prompt.hidden=false;again.classList.add('ky-action');again.textContent='重新生成核对码';
  };
  panel.cancelCheck=stop;
  sha(r.publicKey).then(hash=>{if(current())find('[data-id]').textContent=hex(hash);}).catch(()=>{});
  const trusted=find('[data-known]'),compare=find('[data-compare]'),match=find('[data-match]');
  trusted.oninput=()=>{compare.disabled=!trusted.value.trim();match.textContent='';};
  compare.onclick=async()=>{
    const value=trusted.value;
    const ok=await matchesKnownKey(r,value);
    if(!current()||trusted.value!==value)return;
    match.dataset.type=ok?'ok':'bad';
    match.textContent=ok?'公钥一致，原件签名有效。':'公钥不匹配，请核对来源和完整内容。';
  };
  again.onclick=()=>{
    stop();notify('');
    try{
      const s=session=beginCheck(r);
      find('[data-query]').value=s.request;holder.hidden=false;
      prompt.hidden=true;again.classList.remove('ky-action');
      timer=setTimeout(()=>{
        if(current()&&session===s){stop();notify('核对码已过期，请重新生成。','bad');}
      },300000);
    }catch(e){notify(e.message,'bad');}
  };
  response.oninput=()=>{verify.disabled=!response.value.trim();notify('');};
  verify.onclick=()=>{
    if(!session)return;
    try{
      session.check(response.value);stop();
      prompt.hidden=true;again.classList.remove('ky-action');again.textContent='再次核对';
      notify('核对通过。对方刚用签署这份誓言的原密钥作了回应。本次核对码已失效。','ok');
    }catch(e){
      if(!session.active)stop();
      notify(e.message,'bad');
    }
  };
  for(const button of root.querySelectorAll('[data-copy]')){
    button.onclick=async()=>{
      const input=find('[data-'+button.dataset.copy+']');
      if(!input.value)return;
      const call=revision;
      try{
        await navigator.clipboard.writeText(input.value);
        if(current()&&call===revision)notify('核对码已复制。');
      }catch{
        if(current()&&call===revision){input.focus();input.select();notify('请长按选中的文字复制。');}
      }
    };
  }
}
