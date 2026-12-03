import test from 'node:test';
import assert from 'node:assert/strict';
import fs from 'node:fs';
import {setupPwa} from '../public/pwa.js';
import {TEXT} from '../public/texts.js';

async function withBrowser(options, check) {
  const previous = {window:globalThis.window, navigator:Object.getOwnPropertyDescriptor(globalThis,'navigator'), matchMedia:globalThis.matchMedia};
  const listeners={}, clicks={}, copy={};
  const display={matches:!!options.standalone, addEventListener:(name,fn)=>listeners.display=fn};
  const panel={hidden:true}, button={disabled:false, addEventListener:(name,fn)=>clicks[name]=fn};
  const help={open:false, querySelector:selector=>selector==='p'?copy:{addEventListener(){}}, showModal(){this.open=true;}, close(){this.open=false;}};
  globalThis.window={addEventListener:(name,fn)=>listeners[name]=fn};
  globalThis.matchMedia=()=>display;
  Object.defineProperty(globalThis,'navigator',{configurable:true,value:{userAgent:options.agent||'Windows Chrome',platform:options.platform||'Win32',maxTouchPoints:options.touches||0,standalone:options.iosStandalone||false}});
  try {
    const ui=setupPwa({button,panel,help,getText:key=>key,enabled:()=>options.enabled!==false});
    await check({listeners,click:()=>clicks.click(),panel,help,copy,button,display,ui});
  } finally {
    globalThis.window=previous.window;globalThis.matchMedia=previous.matchMedia;
    if(previous.navigator)Object.defineProperty(globalThis,'navigator',previous.navigator);else delete globalThis.navigator;
  }
}

test('first click without a native prompt gives platform instructions, never a dead button',async()=>{
  for(const [agent,expected] of [['Windows Chrome','pwaDesktop'],['Android Chrome','pwaAndroid'],['iPhone Safari','pwaIos']]) {
    await withBrowser({agent},async({panel,click,help,copy})=>{
      assert.equal(panel.hidden,false);assert.equal(help.open,false);
      await click();assert.equal(help.open,true);assert.equal(copy.textContent,expected);
    });
  }
});

test('iPad desktop user agent gets home-screen instructions',async()=>{
  await withBrowser({agent:'Macintosh Safari',platform:'MacIntel',touches:5},async({click,copy})=>{
    await click();assert.equal(copy.textContent,'pwaIos');
  });
});

test('a native prompt is only shown after a click and rapid clicks cannot duplicate it',async()=>{
  await withBrowser({},async({listeners,click,button,panel})=>{
    let count=0,finish;
    const choice=new Promise(resolve=>finish=resolve);
    listeners.beforeinstallprompt({preventDefault(){},prompt:async()=>count++,userChoice:choice});
    assert.equal(count,0);
    const pending=click();await click();assert.equal(button.disabled,true);assert.equal(count,1);
    finish({outcome:'accepted'});await pending;
    assert.equal(panel.hidden,true);assert.equal(button.disabled,false);
  });
});

test('withdrawn native prompt falls back to instructions and leaves installation available',async()=>{
  await withBrowser({},async({listeners,click,panel,help})=>{
    listeners.beforeinstallprompt({preventDefault(){},prompt:async()=>{throw Error('withdrawn');}});
    await click();assert.equal(panel.hidden,false);assert.equal(help.open,true);
  });
});

test('installed app, standalone windows and disabled pages hide the install action',async()=>{
  for(const options of [{standalone:true},{iosStandalone:true},{enabled:false}]) {
    await withBrowser(options,async({panel})=>assert.equal(panel.hidden,true));
  }
  await withBrowser({},async({listeners,click,panel,help})=>{
    await click();assert.equal(help.open,true);
    listeners.appinstalled();assert.equal(panel.hidden,true);assert.equal(help.open,false);
  });
});

test('changing to standalone hides installation and closes its help',async()=>{
  await withBrowser({},async({listeners,click,display,panel,help})=>{
    await click();display.matches=true;listeners.display();
    assert.equal(panel.hidden,true);assert.equal(help.open,false);
  });
});

test('all five languages have native install labels and platform instructions',()=>{
  for(const code of ['th','en','zh','hi','my'])for(const key of ['pwaTitle','pwaHint','pwaInstall','pwaHelpTitle','pwaIos','pwaAndroid','pwaDesktop','pwaClose']) {
    assert.equal(typeof TEXT[code][key],'string',`${code}.${key}`);assert.ok(TEXT[code][key].trim());
  }
});

test('install action is on the first screen, before the hero and outside settings',()=>{
  const html=fs.readFileSync(new URL('../public/index.html',import.meta.url),'utf8');
  assert.equal((html.match(/id="installApp"/g)||[]).length,1);
  assert.ok(html.indexOf('id="pwaInstall"')<html.indexOf('<section class="hero"'));
  assert.ok(html.indexOf('id="pwaInstall"')<html.indexOf('id="settingsDialog"'));
});
