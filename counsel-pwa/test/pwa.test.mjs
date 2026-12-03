import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import path from 'node:path';
import { fileURLToPath } from 'node:url';
import { setupPwa, browserKind, openOutUrl } from '../public/pwa.js';
const publicDir = fileURLToPath(new URL('../public/',import.meta.url));
const source=fs.readFileSync(path.join(publicDir,'sw.js'),'utf8');

function worker({online=false}={}) {
  const listeners={}, stored=new Map([['/index.html',new Response('<html>JARVIS NOVA ไทย</html>')],['/thai.css',new Response('thai styles')]]);
  const matched=[],deleted=[];
  const context={URL,Response,fetch:async()=>{if(!online)throw new Error('offline');return new Response('fresh');},
    caches:{open:async()=>({addAll:async names=>{for(const name of names)assert.ok(fs.existsSync(path.join(publicDir,name==='/'?'index.html':name)));},put:async()=>{}}),
      match:async(request,options)=>{const value=typeof request==='string'?request:request.url;matched.push(value);const url=new URL(value,'https://nova.test');return stored.get(options?.ignoreSearch?url.pathname:value)?.clone();},
      keys:async()=>['counsel-shell-v32','other-app-data'],delete:async name=>deleted.push(name)},
    self:{location:{origin:'https://nova.test'},addEventListener:(type,fn)=>listeners[type]=fn,skipWaiting:()=>{},clients:{claim:async()=>{}}}};
  vm.runInNewContext(source,context);
  return {listeners,matched,deleted};
}

test('Thai PWA has stable identity, standalone launch and real PNG icons',()=>{
  const manifest=JSON.parse(fs.readFileSync(path.join(publicDir,'manifest-thai.webmanifest')));
  assert.equal(manifest.display,'standalone');assert.equal(manifest.lang,'th');
  assert.equal(manifest.id,'/nova?app=thai');assert.equal(manifest.start_url,'/nova?app=thai');
  assert.equal(manifest.name,'NOVA');
  for(const size of [192,512]){
    const entry=manifest.icons.find(i=>i.sizes===`${size}x${size}`);assert.ok(entry);
    const png=fs.readFileSync(path.join(publicDir,entry.src));
    assert.equal(png.readUInt32BE(16),size);assert.equal(png.readUInt32BE(20),size);
  }
});

test('all offline shell resources exist; cache cleanup preserves other apps',async()=>{
  const w=worker();let install,activate;
  w.listeners.install({waitUntil:p=>install=p});await install;
  w.listeners.activate({waitUntil:p=>activate=p});await activate;
  assert.deepEqual(w.deleted,['counsel-shell-v32']);
});

test('reopening the installed Thai start URL offline returns the cached app screen',async()=>{
  const w=worker();let reply;
  w.listeners.fetch({request:{url:'https://nova.test/nova?lang=th&app=thai',method:'GET',mode:'navigate',headers:new Headers()},respondWith:p=>reply=p});
  assert.match(await (await reply).text(),/JARVIS NOVA ไทย/);
});

test('offline static assets tolerate version queries',async()=>{
  const w=worker();let reply;
  w.listeners.fetch({request:{url:'https://nova.test/thai.css?v=33',method:'GET',mode:'cors',headers:new Headers()},respondWith:p=>reply=p});
  assert.equal(await (await reply).text(),'thai styles');
});

test('owner codes, API answers and authenticated requests never enter the offline cache',()=>{
  const w=worker();
  for(const [url,method,headers] of [['/api/voice/people','GET',{}],['/api/ask','POST',{}],['/config.json','GET',{}],['/thai.css','GET',{authorization:'Bearer test'}]]){
    let intercepted=false;w.listeners.fetch({request:{url:`https://nova.test${url}`,method,mode:'cors',headers:new Headers(headers)},respondWith:()=>intercepted=true});
    assert.equal(intercepted,false,url);
  }
  assert.deepEqual(w.matched,[]);
});

test('install button is visible on first visit and consumes a browser prompt only once',async()=>{
  const listeners={}, clicks={};let prompted=0;
  const previous={window:globalThis.window,navigator:Object.getOwnPropertyDescriptor(globalThis,'navigator'),matchMedia:globalThis.matchMedia};
  globalThis.window={addEventListener:(name,fn)=>listeners[name]=fn};
  globalThis.matchMedia=()=>({matches:false});
  Object.defineProperty(globalThis,'navigator',{value:{userAgent:'test',platform:'test',maxTouchPoints:0},configurable:true});
  try{
    const panel={hidden:false},help={open:false,querySelector:()=>({addEventListener(){}}),showModal(){this.open=true;},close(){this.open=false;}},button={addEventListener:(type,fn)=>clicks[type]=fn};
    const ui=setupPwa({button,panel,help,getText:k=>k,enabled:()=>true});
    assert.equal(panel.hidden,false);
    listeners.beforeinstallprompt({preventDefault(){},prompt:async()=>prompted++,userChoice:Promise.resolve({outcome:'dismissed'})});
    assert.equal(panel.hidden,false);await clicks.click();await clicks.click();assert.equal(prompted,1);
    ui.refresh();assert.equal(panel.hidden,false);assert.equal(help.open,true);
    listeners.appinstalled();assert.equal(panel.hidden,true);
  }finally{
    globalThis.window=previous.window;globalThis.matchMedia=previous.matchMedia;
    if(previous.navigator)Object.defineProperty(globalThis,'navigator',previous.navigator);else delete globalThis.navigator;
  }
});

// Other phones open the link inside LINE or a non-Chrome browser, where the install prompt never comes.
const UA = {
  lineAndroid: 'Mozilla/5.0 (Linux; Android 13; CPH2451 Build/TP1A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/120.0 Mobile Safari/537.36 Line/14.1.0',
  lineIos: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Mobile/15E148 Safari Line/14.1.0',
  chrome: 'Mozilla/5.0 (Linux; Android 13; K) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Mobile Safari/537.36',
  samsung: 'Mozilla/5.0 (Linux; Android 13; SM-A536E) AppleWebKit/537.36 (KHTML, like Gecko) SamsungBrowser/23.0 Chrome/115.0.0.0 Mobile Safari/537.36',
  oppo: 'Mozilla/5.0 (Linux; U; Android 12; CPH2269) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/90.0 Mobile Safari/537.36 HeyTapBrowser/45.10',
  safari: 'Mozilla/5.0 (iPhone; CPU iPhone OS 17_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.2 Mobile/15E148 Safari/604.1',
};
const PAGE = 'https://counsel.srv2091778.hstgr.cloud/nova?lang=th';

test('LINE and in-app windows get the leave-the-app help, real browsers keep theirs', () => {
  assert.equal(browserKind(UA.lineAndroid), 'inApp');
  assert.equal(browserKind(UA.lineIos), 'inApp');
  assert.equal(browserKind(UA.chrome), 'android');
  assert.equal(browserKind(UA.samsung), 'android');
  assert.equal(browserKind(UA.safari), 'ios');
});

test('the open-out button leaves LINE or jumps to Chrome, and hides where it cannot help', () => {
  assert.equal(openOutUrl(PAGE, UA.lineAndroid), PAGE + '&openExternalBrowser=1');
  assert.equal(openOutUrl(PAGE, UA.lineIos), PAGE + '&openExternalBrowser=1');
  const chrome = 'intent://counsel.srv2091778.hstgr.cloud/nova?lang=th#Intent;scheme=https;package=com.android.chrome;end';
  assert.equal(openOutUrl(PAGE, UA.samsung), chrome);
  assert.equal(openOutUrl(PAGE, UA.oppo), chrome);
  assert.equal(openOutUrl(PAGE, UA.chrome), null);
  assert.equal(openOutUrl(PAGE, UA.safari), null);
  assert.equal(openOutUrl('', UA.lineAndroid), null);
});
