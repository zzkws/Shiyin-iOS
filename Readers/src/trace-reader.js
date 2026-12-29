import {mountTrace} from './trace.js';
import {readBackup} from './letter.js';
import {decode,bytes} from './protocol.js';

const output=document.getElementById('trace');
async function load(payload){
  const state=JSON.parse(decode(bytes(payload,100000)));
  const {r,local}=await readBackup(state.record);
  const block=local?{...local,...(state.online?{confirmations:state.confirmations}:{})}:null;
  await mountTrace(output,r,{block,batch:state.batch,online:state.online===true,exportable:state.exportable===true,
    offline:!state.online&&local?.chain?.length===6,live:!!state.batch});
}
let last='';
window.shiyinTrace=payload=>{
  if(payload===last)return;
  last=payload;
  load(payload).catch(()=>{if(payload===last)output.textContent='无法读取证明，请返回并重新核验。';});
};
window.shiyinTrace(document.querySelector('meta[name="trace-payload"]').content);
