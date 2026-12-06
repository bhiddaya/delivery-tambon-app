import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const base=fileURLToPath(new URL('../',import.meta.url));
const require=createRequire(path.join(base,'package.json'));
const qa=createRequire(path.join(process.env.DELIVERY_QA_TOOLS||base,'package.json'));
const esbuild=qa('esbuild'),{JSDOM}=qa('jsdom'),React=require('react');
const dom=new JSDOM('<div id="root"></div>',{url:'https://example.test/liff/entry'});
const navigations=[];
global.document=dom.window.document;
global.window={document,location:{replace:p=>navigations.push(p),reload(){}},HTMLIFrameElement:dom.window.HTMLIFrameElement};
Object.defineProperty(global,'navigator',{value:dom.window.navigator,configurable:true});
global.IS_REACT_ACT_ENVIRONMENT=true;
const {createRoot}=require('react-dom/client');
const out=path.join(base,'node_modules/.cache/line-role-entry.cjs');fs.mkdirSync(path.dirname(out),{recursive:true});
await esbuild.build({stdin:{contents:"export {default as Entry} from './src/components/LineRoleEntry'; export {requireRole} from './src/lib/auth-guard'; export {lineEntryRole} from './src/lib/line-entry'; export {default as Home} from './src/app/page';",resolveDir:base,loader:'tsx'},absWorkingDir:base,bundle:true,platform:'node',format:'cjs',outfile:out,external:['react','react/jsx-runtime'],plugins:[{name:'auth-fixtures',setup(b){
 const names={'@/lib/use-line-session':'line','@/lib/supabase/client':'client','@/lib/supabase/server':'server','next/navigation':'nav','next/headers':'headers','next/link':'link'};
 b.onResolve({filter:/^(?:@\/lib\/(?:use-line-session|supabase\/(?:client|server))|next\/(?:navigation|headers|link))$/},a=>({path:names[a.path],namespace:'fixture'}));
 b.onLoad({filter:/.*/,namespace:'fixture'},a=>({loader:'js',contents:({
  line:'export const useLineSession=()=>globalThis.fixtureLine;',
  client:'export const createClient=()=>globalThis.fixtureClient;',
  server:'export const isSupabaseConfigured=()=>true; export const createClient=async()=>globalThis.fixtureServer;',
  nav:'export const redirect=p=>{throw new Error("REDIRECT:"+p)};',
  headers:'export const cookies=async()=>({get:()=>globalThis.fixtureCookie?{value:globalThis.fixtureCookie}:undefined});',
  link:'import React from "react";export default function Link({children,...p}){return React.createElement("a",p,children)}',
 })[a.path]}));
}}]});
const {Entry,requireRole,lineEntryRole,Home}=require(out);const host=document.getElementById('root');let root;
const tick=async()=>React.act(async()=>{await new Promise(r=>setTimeout(r,5));});
const mount=async requested=>{root=createRoot(host);await React.act(async()=>root.render(React.createElement(Entry,{requested})));await tick();};
const unmount=async()=>React.act(async()=>root.unmount());
let loginCalls,grantRows,grantError;
const GR=(kind,status='approved')=>({id:kind,kind,status,reason:null,created_at:'x',approved_at:null});
const STORED={superadmin:[GR('owner')],admin:[GR('staff')],merchant:[GR('merchant')],driver:[GR('driver')],customer:[]};
function setup(role='customer',rows=STORED[role]){
 navigations.length=0;loginCalls=0;grantRows=rows;grantError=null;
 global.fixtureLine={ready:true,profile:{id:'qa-account',role,approved:true,suspended_at:null},error:'',liff:{status:'ready',isLoggedIn:true,getIdToken:()=> 'verified-token-fixture',login:()=>loginCalls++,relogin(){}}};
 // the browser reads role_grants for the signed-in LINE account (RLS: own rows only)
 global.fixtureClient={from:t=>{assert.equal(t,'role_grants');return{select:()=>({eq:async(c,v)=>{assert.equal(c,'profile_id');assert.equal(v,'qa-account');return grantError?{data:null,error:grantError}:{data:grantRows,error:null}}})}}};
}
// auto: the saved-mode rule without a cookie -> shop > rider > customer; owner/team never picked for them
for(const [role,target] of [['superadmin','/customer'],['admin','/customer'],['merchant','/merchant/orders'],['driver','/driver'],['customer','/customer']]){
 setup(role);await mount('auto');assert.deepEqual(navigations,[target]);assert.equal(host.querySelectorAll('input[type="password"]').length,0);await unmount();
}
setup('customer',[GR('merchant','pending')]);await mount('merchant');assert.deepEqual(navigations,['/merchant/orders'],'a pending shop may open its page');await unmount();
// the owner has no shop or rider page of their own: those buttons open a real shop/rider's read-only page
setup('superadmin');await mount('merchant');assert.deepEqual(navigations,['/view-as?demo=merchant']);await unmount();
setup('superadmin');await mount('driver');assert.deepEqual(navigations,['/view-as?demo=driver']);await unmount();
setup('superadmin');await mount('admin');assert.deepEqual(navigations,['/admin']);await unmount();
setup('admin');await mount('admin');assert.deepEqual(navigations,['/admin']);await unmount();
// a button for a mode the account does not hold explains why (and links to /apply) instead of silently opening another page
for(const [role,requested,text] of [['customer','merchant','ยังไม่ได้เป็นร้านค้า'],['customer','driver','ยังไม่ได้เป็นไรเดอร์'],['customer','admin','ยังไม่ได้เป็นทีมงาน'],['driver','merchant','ยังไม่ได้เป็นร้านค้า'],['merchant','driver','ยังไม่ได้เป็นไรเดอร์'],['admin','merchant','ยังไม่ได้เป็นร้านค้า']]){
 setup(role);await mount(requested);assert.equal(navigations.length,0,role+' pressing '+requested);assert(host.textContent.includes(text));await unmount();
}
setup('customer',[GR('merchant','rejected')]);await mount('merchant');assert.equal(navigations.length,0,'rejected shop is not let in');await unmount();
setup('customer');await mount('merchant');assert(host.querySelector('a[href="/apply?kind=merchant"]'),'apply link opens the in-app form');assert(host.querySelector('a[href="/customer"]'),'link back to own home');await unmount();
setup('customer');await mount('driver');assert(host.querySelector('a[href="/apply?kind=driver"]'));await unmount();
setup('customer');await mount('customer');assert.deepEqual(navigations,['/customer']);await unmount();
setup('driver');await mount('driver');assert.deepEqual(navigations,['/driver']);await unmount();
console.log('PASS grants decide where LINE entry goes, without a password form');
setup('merchant');await mount('admin');assert.equal(navigations.length,0,'a shop without a staff grant never reaches /admin');await unmount();
setup('merchant');grantError={message:'offline'};await mount('driver');assert.equal(navigations.length,0);assert(host.querySelector('[role="alert"]'));await unmount();
console.log('PASS requested menu never grants a mode and a lookup failure fails closed');
setup('superadmin');fixtureLine.ready=false;fixtureLine.error='LINE verification rejected';await mount('admin');assert.equal(navigations.length,0);assert(host.querySelector('[role="alert"]'));await unmount();
setup('admin');fixtureLine.ready=false;await mount('admin');assert.equal(navigations.length,0);await unmount();
console.log('PASS unverified LINE and an unready exchange never continue a stale privileged browser account');
setup();fixtureLine.ready=false;fixtureLine.liff.isLoggedIn=false;await mount('auto');assert.equal(loginCalls,1);await unmount();
setup();fixtureLine.ready=false;fixtureLine.liff.getIdToken=()=>null;await mount('auto');assert(host.textContent.includes('อนุญาตผ่าน LINE'));assert.equal(navigations.length,0);await unmount();
setup();fixtureLine.profile=null;await mount('auto');assert.deepEqual(navigations,['/onboarding']);await unmount();
setup('admin');fixtureLine.profile.suspended_at='2026-10-14';await mount('admin');assert.deepEqual(navigations,['/account']);await unmount();
console.log('PASS initial consent, unknown and suspended accounts have explicit nonprivileged paths');
assert.equal(lineEntryRole('superadmin'),'admin');assert.equal(lineEntryRole('agent'),'admin');assert.equal(lineEntryRole('https://evil.invalid'),'auto');

let valid=true,rpcError=null;
// grants = role_grants rows of the signed-in account; others = other profiles by id, with their own grants
function server(grants=[],others={}){
 const profile={id:'qa-account',role:'customer'};
 const rowsFor=id=>id===profile.id?grants:(others[id]?.grants??[]);
 global.fixtureServer={auth:{getUser:async()=>({data:{user:{id:profile.id,email:null}}})},
  from:table=>({select:()=>table==='profiles'?{eq:(c,v)=>({maybeSingle:async()=>({data:v===profile.id?profile:(others[v]?.profile??null)})})}:{eq:async(c,v)=>{assert.equal(table,'role_grants');assert.equal(c,'profile_id');return{data:rowsFor(v),error:null}}}}),
  rpc:async name=>{assert.equal(name,'backoffice_session_valid');return{data:valid,error:rpcError}}};
}
const rejects=(role,need)=>assert.rejects(requireRole(role),new RegExp('REDIRECT:/no-access\\?need='+need));
server([GR('merchant','pending')]);assert.equal((await requireRole('merchant')).grants[0].kind,'merchant','pending shop opens its own page');
server([GR('merchant','suspended')]);assert.equal((await requireRole('merchant')).profile.id,'qa-account');
server([GR('merchant','rejected')]);await rejects('merchant','merchant');
server([]);await rejects('merchant','merchant');await rejects('driver','driver');
server([]);assert.equal((await requireRole('customer')).profile.id,'qa-account','customer needs only a profile');
server([GR('driver')]);assert.equal((await requireRole('driver')).profile.id,'qa-account');await rejects('merchant','merchant');
server([GR('staff')]);assert.equal((await requireRole('admin')).profile.id,'qa-account');
server([GR('staff','pending')]);await rejects('admin','admin');
server([GR('owner')]);assert.equal((await requireRole('admin')).profile.id,'qa-account','owner counts as team');
server([]);await rejects('admin','admin'); // central admin_scopes alone no longer opens /admin
server([GR('staff')]);await rejects('superadmin','superadmin');
server([GR('owner')]);assert.equal((await requireRole('superadmin')).profile.id,'qa-account');
server([GR('owner','suspended')]);await rejects('superadmin','superadmin');
for(const value of [false,null]){valid=value;server([GR('staff')]);await rejects('admin','login');}
valid=true;rpcError={message:'unavailable'};server([GR('staff')]);await rejects('admin','login');
rpcError=null;
// view-as: the viewer must be an owner and the target must hold the requested mode (customer needs only a profile)
global.fixtureCookie='shop-owner';
const shopOwner={profile:{id:'shop-owner',role:'merchant'},grants:[GR('merchant')]};
server([GR('owner')],{'shop-owner':shopOwner});{const r=await requireRole('merchant');assert.equal(r.viewAs,true);assert.equal(r.profile.id,'shop-owner');assert.equal(r.grants[0].kind,'merchant');}
server([GR('staff')],{'shop-owner':shopOwner});await rejects('merchant','merchant');
server([GR('owner')],{'shop-owner':{...shopOwner,grants:[]}});await rejects('merchant','merchant');
server([GR('owner')],{'shop-owner':shopOwner});await rejects('driver','driver');
server([GR('owner')],{'shop-owner':{profile:{id:'shop-owner'},grants:[]}});assert.equal((await requireRole('customer')).viewAs,true);
global.fixtureCookie=undefined;
// the entry page: the saved mode cookie wins when it is still allowed
const home=async(cookie,grants)=>{global.fixtureCookie=cookie;server(grants);try{await Home({searchParams:Promise.resolve({})});}catch(e){return e.message;}finally{global.fixtureCookie=undefined;}};
assert.equal(await home('driver',[GR('merchant'),GR('driver')]),'REDIRECT:/driver');
assert.equal(await home('team',[GR('merchant')]),'REDIRECT:/merchant/orders');
assert.equal(await home(undefined,[]),'REDIRECT:/customer');
console.log('PASS server guards read role grants and reject revoked, unknown or failed session checks');
