import {build} from 'esbuild';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import {fileURLToPath} from 'node:url';
import {reviewOrigins} from './src/review-sources.js';

const base=new URL('./',import.meta.url);
const read=f=>fs.readFileSync(new URL(f,base),'utf8');
const encoded=f=>fs.readFileSync(new URL(f,base)).toString('base64');
const hash=s=>createHash('sha256').update(s,'utf8').digest('base64');

export async function buildLetterKit(webSigner=false){
  const shell=read('src/letter-shell.html').replace('@@ORIGINS@@',reviewOrigins);
  const traceStyle=read('src/trace.css');
  const style=read('src/letter.css')+'\n'+read('src/progress.css')+'\n'+traceStyle+'\n'+read('src/key-panel.css')+'\n'+read('src/reading.css');
  const main=await build({absWorkingDir:fileURLToPath(base),entryPoints:['src/letter-agent.js'],write:false,bundle:true,format:'iife',charset:'utf8',
    minify:true,legalComments:'eof',target:['safari16.4','chrome110'],metafile:true});
  let js=main.outputFiles[0].text.replace(/<\/script/gi,'<\\/script');
  // Change only the signer instructions before computing the reader CSP.
  if(webSigner){
    const prompt='请对方在原来的 iPhone 上打开这份誓言，轻点署名，选择「回应对方的核对码」。';
    if(!js.includes(prompt))throw Error('Check the signer response instructions');
    js=js.replace(prompt,'请对方用原来的浏览器或已恢复原密钥的浏览器打开这份誓言，点署名，选择「回应对方的核对码」。');
  }
  const kit=shell.replace('@@HASH@@',hash(js)).replace('@@STYLEHASH@@',hash(style))
    .replace('@@WAX@@',()=>encoded('dist/wax.png')).replace('@@STYLE@@',()=>style).replace('@@JS@@',()=>js);
  return {kit,main,js};
}
