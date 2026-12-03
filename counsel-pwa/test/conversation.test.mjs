import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';
import { TEXT } from '../public/texts.js';

// Exercise the shipped browser handlers with fake hardware and transport.
// No microphone, AI provider or remote service is used by these tests.
const app = fs.readFileSync(new URL('../public/app.js', import.meta.url), 'utf8');
const part = (from, to) => app.slice(app.indexOf(from), app.indexOf(to, app.indexOf(from)));
const handlers = [part('async function start(mode,', 'startBtns.forEach((b) => (b.onclick'),
  part('function transmitText(text)', '// คำถามเริ่มต้น 3 ข้อ'),
  part('function handle(msg)', 'async function start(mode,'),
  part('function urlStart(search)', '// ↑ urlStart')].join('\n');
function harness({token='test-only',language='th',online=true,mic=true,nova=true}={}) {
  const elements = new Map();
  const $ = id => {
    if (!elements.has(id)) elements.set(id, {value:'',checked:false,hidden:false,disabled:false,open:false,textContent:''});
    return elements.get(id);
  };
  $('length').value='2'; $('ear').value='gemini'; $('earBox').hidden=true;
  const calls={mic:0,audio:0,log:[],sent:[]};
  class Socket {
    static OPEN=1;
    constructor(url){this.url=url;this.readyState=0;}
    send(data){calls.sent.push(JSON.parse(data));}
  }
  const c={ $, navigator:{onLine:online}, tokenIn:{value:token,focus:()=>{}}, pairSels:[{value:'th',selectedOptions:[{text:'Thai'}]},{value:'en',selectedOptions:[{text:'English'}]}],
    t:k=>k, modeName:x=>x, addLine:(...x)=>calls.log.push(x), localStorage:{setItem:()=>{}}, KEYS:{},
    voiceSel:{value:'Charon',selectedOptions:[{text:'Charon'}]}, langSel:{value:language}, speedIn:{value:'1'},
    GEMINI_VOICES:new Set(['Charon']), ensurePlayback:async()=>{calls.audio++;}, askMic:async()=>{calls.mic++;c.micStream=mic?{}:null;return mic;},
    starting:false, sessionReady:false, pendingText:'', selectedMode:'counsel', ws:null, micStream:null,proc:null,
    startBtns:[{disabled:false,dataset:{mode:'counsel'},classList:{toggle:()=>{}}}], stopBtn:{}, statusEl:{},
    refreshCommunication:()=>{}, IS_NOVA:nova,deviceId:()=>'device-1',quickRow:{},location:{protocol:'https:',host:'nova.test'},
    WebSocket:Socket, updateSpeed:()=>{},voiceOnlyIn:{checked:false},gate:{},GATE:{},
    touch:()=>{}, setInterval:()=>1,idleTimer:null,checkIdle:()=>{},
    document:{body:{dataset:{}}},startMic:()=>{},watchTalk:()=>{},
    textIn:{value:''},followSpokenLanguage:()=>{},suggestFollowups:()=>{},startReply:()=>{},URLSearchParams};
  vm.runInNewContext(handlers,c);
  return {c,calls,$};
}
test('text starts a session without microphone permission or audio hardware',async()=>{
  const {c,calls}=harness();
  assert.equal(await c.start('counsel'),true);
  assert.equal(calls.mic,0);assert.equal(calls.audio,0);
  assert.equal(c.ws.url,'wss://nova.test/ws');
});
test('voice requests the microphone only on explicit voice start; denial still permits text',async()=>{
  const {c,calls}=harness({mic:false});
  assert.equal(await c.start('counsel',{microphone:true}),true);
  assert.equal(calls.mic,1);assert.equal(calls.audio,1);assert.equal(c.micStream,null);
});
test('selected conversation and language reach the existing WebSocket auth',async()=>{
  const {c,calls}=harness({language:'hi'});
  await c.start('dhamma'); c.ws.onopen();
  assert.equal(calls.sent[0].mode,'dhamma');assert.equal(calls.sent[0].lang,'hi');
  assert.equal(calls.sent[0].voice,'Charon');
});
test('missing access code opens both settings levels and preserves typed text',async()=>{
  const {c,calls,$}=harness({token:''});c.textIn.value='hello';
  await c.sendText('hello');
  assert.equal($('settingsPanel').open,true);assert.equal($('accessPanel').open,true);
  assert.equal(c.textIn.value,'hello');assert.equal(c.ws,null);assert.equal(c.pendingText,'');assert.equal(calls.mic,0);
});
test('first message waits for server ready, then sends once and clears the composer',async()=>{
  const {c,calls}=harness(); c.textIn.value='hello';
  await c.sendText('hello');
  assert.equal(calls.sent.length,0);assert.equal(c.textIn.value,'hello');
  await c.sendText('duplicate');assert.equal(c.pendingText,'hello');
  c.ws.readyState=1;c.handle({type:'ready',mode:'counsel',voice:'Charon'});
  assert.deepEqual(calls.sent,[{type:'text',text:'hello'}]);assert.equal(c.textIn.value,'');
  c.handle({type:'ready',mode:'counsel'});assert.equal(calls.sent.length,1);
});
test('offline and identical interpreter languages do not open a session',async()=>{
  const offline=harness({online:false});assert.equal(await offline.c.start('counsel'),false);assert.equal(offline.c.ws,null);
  const same=harness();same.c.pairSels[1].value='th';
  assert.equal(await same.c.start('interpret'),false);assert.equal(same.c.ws,null);assert.equal(same.$('pairPanel').open,true);
});
test('all five languages have complete native labels for both channels',()=>{
  for(const language of ['th','en','zh','hi','my']) {
    for(const key of ['customizeTitle','conversationTitle','textMode','voiceMode','voiceStart','voicePause','fontSizeLabel','showArtwork','replyAudio','languageSync']) {
      assert.equal(typeof TEXT[language][key],'string',`${language}.${key}`);assert.ok(TEXT[language][key].trim());
    }
  }
});
test('public page without a code starts as a guest and sends this device id',async()=>{
  const {c,calls}=harness({token:'',nova:false});
  assert.equal(await c.start('search'),true); c.ws.onopen();
  assert.equal(calls.sent[0].token,'');assert.equal(calls.sent[0].device,'device-1');assert.equal(calls.sent[0].mode,'search');
});
test('q=price prefills without sending and voice=1 asks for voice input',()=>{
  const {c,calls}=harness();
  assert.equal(c.urlStart('?mode=search&q=price&voice=1&openExternalBrowser=1'),true);
  assert.equal(c.textIn.value,'qPrice');assert.equal(calls.sent.length,0);
  const d=harness().c; assert.equal(d.urlStart('?q=places'),false); assert.equal(d.textIn.value,'qPlaces');
  const e=harness().c; assert.equal(e.urlStart('?q=other'),false); assert.equal(e.textIn.value,'');
});
