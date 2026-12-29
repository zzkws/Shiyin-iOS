import {build} from 'esbuild';
import fs from 'node:fs';
import {createHash} from 'node:crypto';
import {buildLetterKit} from './reader-build.mjs';
import {checkedHeaders} from './src/headers.js';
import {readRecord} from './src/protocol.js';
import {makeLetter,extractLetter} from './src/letter.js';

const read=f=>fs.readFileSync(f,'utf8');
const hash=s=>createHash('sha256').update(s,'utf8').digest('base64');
export async function createKit(){
  const traceStyle=read('src/trace.css');
  const trace=await build({entryPoints:['src/trace-reader.js'],write:false,bundle:true,format:'iife',charset:'utf8',
    minify:true,legalComments:'eof',target:['safari16.4','chrome110']});
  const traceJS=trace.outputFiles[0].text.replace(/<\/script/gi,'<\\/script');
  const reader=`<!doctype html><html lang="zh-Hans"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,viewport-fit=cover">
<meta name="referrer" content="no-referrer"><meta name="format-detection" content="telephone=no">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; base-uri 'none'; object-src 'none'; form-action 'none'; script-src 'sha256-${hash(traceJS)}'; style-src 'sha256-${hash(traceStyle)}'; connect-src https://mempool.space https://blockstream.info">
<meta name="trace-payload" content="%%SY_TRACE%%"><title>证明过程</title><style>${traceStyle}</style></head>
<body class="tr-native"><main id="trace" aria-label="证明过程">正在用原件重算…</main><script>${traceJS}</script></body></html>`;
  fs.writeFileSync('kit/trace-kit.txt',reader);
  const {kit,main,js}=await buildLetterKit();
  fs.writeFileSync('kit/letter-kit.txt',kit);
  const sample=await readRecord(JSON.parse(read('kit/sample.json')));
  const header=(sample.proof&&fs.existsSync('tests/sample-header.json'))?JSON.parse(read('tests/sample-header.json')):null;
  if(header){
    const rows=await checkedHeaders(JSON.parse(read('tests/confirmation-headers.json')),{...header,reached:6});
    if(rows[0].header!==header.header)throw Error('sample header mismatch');
    header.successors=rows.slice(1).map(x=>x.header);
  }
  const page=makeLetter(kit,sample,header);
  const {r}=await extractLetter(page);
  if(r.id!==sample.id)throw Error('sample binding mismatch');
  fs.writeFileSync('kit/vow.html',page);
  console.log('HTML',Buffer.byteLength(page),'bytes, verifier',Buffer.byteLength(js),'bytes, header',!!header);
  return main;
}
