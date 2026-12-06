// Offline interaction tests. All database, account and navigation calls are mocks.
// Install isolated test tools and run as documented in docs/46-DELIVERY-REBUILD.md.
import assert from 'node:assert/strict';
import path from 'node:path';
import fs from 'node:fs';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const base = fileURLToPath(new URL('../', import.meta.url));
const projectRequire = createRequire(path.join(base, 'package.json'));
const toolRequire = process.env.DELIVERY_QA_TOOLS ? createRequire(path.join(process.env.DELIVERY_QA_TOOLS, 'package.json')) : projectRequire;
const { JSDOM } = toolRequire('jsdom');
const esbuild = toolRequire('esbuild');
const React = projectRequire(base + '/node_modules/react');
const cache = base + '/node_modules/.cache/rebuilt-ui.cjs';
const dom = new JSDOM('<div id="root"></div>', { url: 'https://example.test/customer' });
global.localStorage = dom.window.localStorage; global.sessionStorage = dom.window.sessionStorage; global.IntersectionObserver = class { observe() {} disconnect() {} }; global.window = dom.window; global.document = dom.window.document; global.IS_REACT_ACT_ENVIRONMENT = true;
Object.defineProperty(global, 'navigator', { value: dom.window.navigator, configurable: true });
const { createRoot } = projectRequire(base + '/node_modules/react-dom/client');
window.scrollTo = () => {}; // jsdom ไม่มี (ปุ่ม ดูตะกร้า เลื่อนขึ้นบนสุด)
window.HTMLDialogElement.prototype.showModal = function () { this.open = true; };
window.HTMLDialogElement.prototype.close = function () { this.open = false; this.dispatchEvent(new window.Event('close')); };
const profile = { id: 'user', role: 'customer', tambon_id: 'area', full_name: 'ผู้ทดสอบจำลอง', is_test: false, approved: true, line_user_id: 'mock-only', phone: '66812345678', suspended_at: null };
const shop = { id: 'shop', profile_id: 'user', tambon_id: 'area', name: 'ร้านจำลอง', category: 'อาหาร', is_open: true, hours_enabled: false, opening_hours: null, is_test: false, address: 'บ้านเลขที่จำลอง' };
const item = { id: 'rice', merchant_id: 'shop', name: 'ข้าวผัด', price: 45, is_available: true, is_hidden: false, photo_url: null };
const area = { id: 'area', name: 'ตำบลจำลอง', slug: 'mock-area', is_active: true, intake_blocked: false, delivery_fee_base: null, delivery_fee_per_km: null };
const order = { id: 123, customer_id: 'user', tambon_id: 'area', merchant_id: 'shop', driver_id: null, type: 'food', status: 'pending', is_test: false, items_subtotal: 45, delivery_fee: 20, price: 65, pickup: 'ร้านจำลอง', dropoff: 'บ้านผู้รับจำลอง', note: null, created_at: new Date().toISOString(), updated_at: new Date().toISOString(), delivered_at: null, payment_method: 'เงินสดปลายทาง' };
let state;
function setup(overrides = {}) {
  state = { tables: structuredClone({ profiles: [profile], merchants: [shop], menu_items: [item], tambons: [area], orders: [], order_items: [], drivers: [{ profile_id: 'user', vehicle_type: 'motorcycle', is_online: true }], settlements: [], admin_scopes: [], tambon_board_posts: [], ...overrides }), calls: [], fail: false, race: false };
  const db = {
    from(table) { return new Query(table); },
    async rpc(name,args) {
      state.calls.push({rpc:name,args});
      if(name==='shop_is_open') return {data:state.tables.merchants[0]?.is_open??false,error:null};
      if(name==='shop_has_pin') return {data:!state.noPin,error:null};
      if(name==='estimate_delivery_fee') return {data:{ok:true,fee:25,distance_km:1},error:null};
      if(name==='start_customer_profile'||name==='apply_for_grant'||name==='decide_grant') return {data:state.rpcResult?.[name]??{ok:true},error:null};
      if(name==='customer_shops') {
        if(state.fail) return {data:null,error:{message:'simulated offline'}};
        const live=state.tables.tambons.filter(t=>t.is_active&&!t.intake_blocked), show=m=>({id:m.id,name:m.name,category:m.category,tambon_id:m.tambon_id,is_open:m.is_open});
        if(args.p_lat!==undefined) {
          const near=state.tables.merchants.filter(m=>m.is_open&&m.lat!=null&&live.some(t=>t.id===m.tambon_id)).map(m=>({m,km:globalThis.__ui.spot.distanceKm({lat:args.p_lat,lng:args.p_lng},{lat:m.lat,lng:m.lng})})).filter(x=>x.km<=15).sort((a,b)=>a.km-b.km);
          return {data:{ok:true,shops:near.map(x=>({...show(x.m),has_pin:true,distance_km:Math.round(x.km*10)/10,fee:25}))},error:null};
        }
        const tambon=live.find(t=>t.slug===args.p_tambon);
        return {data:{ok:true,shops:tambon?state.tables.merchants.filter(m=>m.tambon_id===tambon.id).map(m=>({...show(m),has_pin:m.lat!=null,distance_km:null,fee:25})):[]},error:null};
      }
      if(name==='register_line_customer') return {data:{ok:true},error:null};
      if(name==='partner_order_action') {
        if(state.race) return {data:{ok:false},error:null};
        const o=state.tables.orders.find(o=>o.id===args.p_order_id);
        if(o) { o.status=args.p_action==='deliver'?'delivered':args.p_action==='pickup'?'in_progress':'accepted'; o.driver_id='user'; }
        return {data:{ok:true},error:null};
      }
      if(name==='customer_food_review') { state.quote={token:'qa-token',items:args.p_items.map(i=>({id:i.id,name:'ข้าวผัด',qty:i.qty,price:45})),items_total:args.p_items.reduce((n,i)=>n+i.qty*45,0),delivery_fee:20,point:{lat:13,lng:100,label:'บ้านเดิม'}};state.quote.grand_total=state.quote.items_total+20;return {data:{ok:true,view:'review',quote:state.quote},error:null}; }
      if(name==='customer_food_confirm') { if (!state.tables.orders.some(o=>o.id===321)) state.tables.orders.push({...order,id:321}); if(state.loseConfirm) { state.loseConfirm=false; return {data:null,error:{message:'lost response'}}; } return {data:{ok:true,view:'confirmed',order_id:321},error:null}; }
      return {data:null,error:null};
    },
    functions: { invoke: () => new Promise(() => {}) }, // Opn QR never answers offline: the card stays on its loading text
    channel() { const channel = { on() { return channel; }, subscribe() {} }; return channel; },
    removeChannel() { return Promise.resolve(); },
    auth: { async signOut() { return { error: null }; }, async getUser() { global.__deliveryTest.getUserCalls = (global.__deliveryTest.getUserCalls ?? 0) + 1; return { data: { user: global.__deliveryTest.user ?? null } }; } },
  };
  global.__deliveryTest = { profile, user: { id: 'user' }, db, shopId: 'shop', pathname: '/customer', noSession: false };
}
class Query {
  constructor(table) { this.table = table; this.filters = []; this.singleRow = false; this.operation = 'read'; this.fields = '*'; this.maximum = Infinity; }
  select(fields = '*', options = {}) { this.fields = fields; this.head = options.head; return this; }
  eq(field, value) { this.filters.push(row => row[field] === value); (this.conditions ??= []).push(['eq', field, value]); return this; }
  in(field, values) { this.filters.push(row => values.includes(row[field])); return this; }
  is(field, value) { this.filters.push(row => row[field] == value); (this.conditions ??= []).push(['is', field, value]); return this; }
  not(field, op, value) { if (op === 'is') this.filters.push(row => row[field] != value); (this.conditions ??= []).push(['not', field, op, value]); return this; }
  neq(field, value) { this.filters.push(row => row[field] !== value); return this; }
  or() { return this; }
  gte(field, value) { this.filters.push(row => row[field] >= value); return this; }
  order() { return this; }
  limit(n) { this.maximum = n; return this; }
  maybeSingle() { this.singleRow = true; return this; }
  single() { this.singleRow = true; return this; }
  update(patch) { this.operation = 'update'; this.patch = patch; return this; }
  insert(patch) { this.operation = 'insert'; this.patch = patch; return this; }
  then(resolve, reject) {
    try {
      state.calls.push({ table: this.table, operation: this.operation, patch: this.patch, conditions: this.conditions, fields: this.fields });
      if (state.fail) return Promise.resolve({ data: null, error: { message: 'simulated offline' } }).then(resolve, reject);
      let rows = (state.tables[this.table] ?? []).filter(row => this.filters.every(filter => filter(row))).slice(0, this.maximum);
      if (this.operation === 'update') {
        if (state.race && this.table === 'orders') rows = [];
        else rows.forEach(row => Object.assign(row, this.patch));
      }
      if (this.operation === 'insert') { rows = [{ ...this.patch, id: 'new-menu' }]; state.tables[this.table].push(...rows); }
      return Promise.resolve({ data: this.head ? null : this.singleRow ? rows[0] ?? null : rows, count: rows.length, error: null }).then(resolve, reject);
    } catch (error) { return Promise.reject(error).then(resolve, reject); }
  }
}
let root, host;
const setup2NoSession = () => { global.__deliveryTest.noSession = true; };
const settle = () => React.act(async () => { await new Promise(r => setTimeout(r, 5)); });
async function mount(Component, props = {}) {
  host = document.getElementById('root'); root = createRoot(host);
  await React.act(async () => root.render(React.createElement(Component, props)));
}
async function mountDriver() { global.__deliveryTest.grants ??= [{ id: 'g', kind: 'driver', status: 'approved', reason: null, created_at: '2026-12-01T00:00:00Z', approved_at: null }]; await mount(globalThis.__ui.DriverWorkspace); }
async function unmount() { await React.act(async () => root.unmount()); }
async function click(button) { assert(button, 'button exists'); await React.act(async () => button.click()); }
function button(text) { return [...host.querySelectorAll('button')].find(b => b.textContent.includes(text)); }
async function value(element, text) {
  const proto = element.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : element.tagName === 'SELECT' ? window.HTMLSelectElement.prototype : window.HTMLInputElement.prototype;
  Object.getOwnPropertyDescriptor(proto, 'value').set.call(element, text);
  await React.act(async () => element.dispatchEvent(new window.Event(element.tagName === 'SELECT' ? 'change' : 'input', { bubbles: true })));
}
(async () => {
  fs.mkdirSync(path.dirname(cache), { recursive: true });
  await esbuild.build({
    stdin: { contents: `export {default as JobSound} from './src/components/JobSound'; export {default as QuickFoodOrder} from './src/components/QuickFoodOrder'; export {default as RegisterCustomer} from './src/app/liff/register/page'; export {default as OrderHome} from './src/rebuilt/OrderHome'; export {LiffBaseProvider} from './src/lib/liff-base'; export {default as MerchantWorkspace} from './src/rebuilt/MerchantWorkspace'; export {default as MerchantOrders} from './src/rebuilt/MerchantOrders'; export {default as DriverWorkspace} from './src/rebuilt/DriverWorkspace'; export {default as CustomerOrders} from './src/rebuilt/CustomerOrders'; export {default as AdminOverview} from './src/rebuilt/AdminOverview'; export {default as ServiceRequest} from './src/rebuilt/ServiceRequest'; export {default as AppShell} from './src/components/AppShell'; export {default as AccountPage} from './src/app/account/page'; export {default as Onboarding} from './src/app/onboarding/page'; export {default as ApplyForm} from './src/app/apply/ApplyForm'; export {default as ApprovalsPage} from './src/app/admin/approvals/page'; export {default as PeoplePage} from './src/app/admin/people/page'; export {default as SettingsPage} from './src/app/admin/settings/page'; export * as spot from './src/rebuilt/customer-spot';`, resolveDir: base, loader: 'tsx' },
    absWorkingDir: base, bundle: true, platform: 'node', format: 'cjs', outfile: cache, tsconfig: base + '/tsconfig.json', external: ['react', 'react/jsx-runtime'],
    plugins: [{ name: 'offline-only', setup(build) {
      build.onResolve({ filter: /^@\/lib\/(supabase\/client|session-context|use-line-session)$|^@\/components\/LiffProvider$/ }, args => ({ path: args.path, namespace: 'mock' }));
      build.onResolve({ filter: /^next\/(navigation|link|image)$/ }, args => ({ path: args.path, namespace: 'mock' }));
      build.onLoad({ filter: /.*/, namespace: 'mock' }, args => {
        let contents;
        if (args.path.endsWith('supabase/client')) contents = 'export const createClient=()=>globalThis.__deliveryTest.db;';
        else if (args.path.endsWith('session-context')) contents = 'export const useSession=()=>({profile:globalThis.__deliveryTest.profile,email:globalThis.__deliveryTest.email??null,viewAs:globalThis.__deliveryTest.viewAs,grants:globalThis.__deliveryTest.grants??[]}); export const useOptionalSession=()=>globalThis.__deliveryTest.noSession?null:useSession();';
        else if (args.path.endsWith('LiffProvider')) contents = 'const liff=()=>{const t=globalThis.__deliveryTest;return {status:t.liffStatus??"ready",isLoggedIn:t.liffLoggedIn??true,isInClient:Boolean(t.inClient),profile:{displayName:"QA"},login(){t.liffLogin=true},logout(){t.liffLogout=true}}}; export const useLiff=liff; export default function LiffProvider({children}){return children}';
        else if (args.path.endsWith('use-line-session')) contents = 'import {useLiff} from "@/components/LiffProvider"; export const useLineSession=(enabled=true)=>{const t=globalThis.__deliveryTest;t.lineEnabled=enabled;const liff=useLiff();return {ready:enabled&&liff.status==="ready"&&liff.isLoggedIn,profile:t.profile,error:"",liff}};';
        else if (args.path === 'next/navigation') contents = 'export const useParams=()=>({id:globalThis.__deliveryTest.shopId}); export const usePathname=()=>globalThis.__deliveryTest.pathname; export const useSearchParams=()=>new URLSearchParams(globalThis.__deliveryTest.search??""); export const useRouter=()=>({push:(v)=>{globalThis.__deliveryTest.next=v},replace:(v)=>{globalThis.__deliveryTest.next=v},refresh:()=>{}});';
        else if (args.path === 'next/link') contents = 'import React from "react"; export default function Link({children,...props}){return React.createElement("a",props,children)}';
        else contents = 'import React from "react"; export default function Image({fill,unoptimized,sizes,...props}){return React.createElement("img",props)}';
        return { contents, loader: 'js', resolveDir: base };
      });
    } }],
  });
  const ui = projectRequire(cache); globalThis.__ui = ui;
  localStorage.clear(); localStorage.setItem('bowon.tambon', 'mock-area'); setup(); await mount(ui.OrderHome); await settle();
  assert(host.textContent.includes('ร้านจำลอง')); assert(host.textContent.includes('ข้าวผัด'));
  await value(host.querySelector('input[type="search"]'), 'ข้าวผัด'); assert(host.querySelector('a[href="/shop/shop"]'));
  await value(host.querySelector('input[type="search"]'), 'ไม่พบแน่นอน'); assert(host.textContent.includes('ไม่พบ'));
  await value(host.querySelector('input[type="search"]'), ''); assert(host.textContent.includes('ร้านจำลอง')); await unmount();
  console.log('PASS customer home: tambon shops, menu search, no-match and reset');

  setup({ tambons: [{ ...area, is_active: false }] }); await mount(ui.OrderHome); await settle();
  assert(host.querySelector('[role="status"]').textContent.includes('เตรียมเปิดบริการ'));
  assert(host.querySelector('a[href="/customer/orders"]'));
  assert(host.querySelector('a[href="/customer/parcel"]'));
  assert(host.querySelector('a[href="/customer/ride"]'));
  assert(!state.calls.some(c => c.table && c.operation !== 'read')); localStorage.clear(); await unmount();

  setup({ orders: [order], order_items: [{ id: 1, order_id: 123, name: 'ข้าวผัด', qty: 1, price: 45 }] });
  global.__deliveryTest.profile = { ...profile, role: 'merchant' }; await mount(ui.MerchantOrders);
  assert(host.textContent.includes('ออเดอร์ #123'));
  assert(!host.querySelector('a[href="/merchant/earnings"]'), 'orders page no longer repeats the menu links');
  assert(button('แตะเพื่อเปิดเสียงแจ้งเตือนงานใหม่'), 'sound card is the first thing a shop sees');
  assert([...host.querySelectorAll('summary')].some(x => x.textContent.includes('ตัวกรอง')), 'filters are folded');
  const merchantRead = state.calls.find(c => c.table === 'orders');
  assert(merchantRead.conditions.some(c => c[0] === 'eq' && c[1] === 'merchant_id' && c[2] === 'shop'));
  assert(!state.calls.some(c => c.operation !== 'read')); await unmount();
  console.log('PASS closed-area message, customer shortcuts and merchant order workspace with shop scope');


  setup({ orders: [{ ...order, status: 'delivered' }] }); await mount(ui.CustomerOrders);
  assert(host.textContent.includes('ไม่มีออเดอร์ในตัวกรองนี้'));
  await value(host.querySelector('select'), 'all'); assert(host.textContent.includes('ออเดอร์') && host.textContent.includes('#123')); assert(host.querySelector('details')); await unmount();
  console.log('PASS own order filters and expandable details');

  setup(); global.__deliveryTest.profile = { ...profile, role: 'merchant' }; await mount(ui.MerchantWorkspace);
  // แถวเมนู: ปุ่ม มีของ ↔ หมด แตะเดียว · เอาออก (ไม่ขายแล้ว) = ซ่อนจากร้าน แต่เก็บประวัติ
  await click(button('มีของ')); assert(state.calls.some(c => c.table === 'menu_items' && c.patch?.is_available === false && c.conditions?.some(([, f, v]) => f === 'merchant_id' && v === 'shop')));
  await click(button('เอาออก (ไม่ขายแล้ว)')); assert(state.calls.some(c => c.table === 'menu_items' && c.patch?.is_hidden === true));
  await click(button('เพิ่มเมนู'));
  const fields = host.querySelectorAll('form input'); await value(fields[0], 'น้ำสมุนไพร'); await value(fields[1], '20');
  await React.act(async () => host.querySelector('form').dispatchEvent(new window.Event('submit', { bubbles: true, cancelable: true })));
  assert(state.calls.some(c => c.table === 'menu_items' && c.operation === 'insert' && c.patch.merchant_id === 'shop' && c.patch.price === 20)); await unmount();
  console.log('PASS merchant mutations on mock data: availability, archive and add with store ownership');

  setup({ orders: [{ ...order }] }); global.__deliveryTest.profile = { ...profile, role: 'driver' }; state.race = true; await mountDriver();
  await click(button('รับงานนี้')); assert(host.textContent.includes('อัปเดตไม่สำเร็จ'));
  const claim = state.calls.find(c => c.rpc === 'partner_order_action');
  assert.equal(claim.args.p_action,'accept_driver'); assert.equal(claim.args.p_order_id,123); assert(claim.args.p_action_id); await unmount();
  setup({ orders: [{ ...order, driver_id: 'user', status: 'in_progress' }] }); global.__deliveryTest.profile = { ...profile, role: 'driver' }; await mountDriver();
  await click(button('ส่งสำเร็จแล้ว')); assert(!state.calls.some(c => c.patch?.status === 'delivered'));
  await click(button('ยืนยันส่งสำเร็จ')); assert(state.calls.some(c => c.rpc==='partner_order_action' && c.args.p_action==='deliver'));
  assert(!state.calls.some(c => c.table === 'drivers' && c.patch && ('today_jobs' in c.patch || 'today_earn' in c.patch)), 'delivery never overwrites finance counters'); await unmount();
  console.log('PASS rider race handling, delivery confirmation and no financial-counter writes');

  // หน้าร้าน LIFF แบบ LINE MAN: ปุ่ม + ใส่ตะกร้า → − จำนวน + · แถบ ดูตะกร้า → หน้าตะกร้า สรุปยอดและค่าส่ง
  sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder);
  const addRice = () => click(host.querySelector('[aria-label="ใส่ ข้าวผัด ลงตะกร้า"]'));
  const riceQty = () => host.querySelector('[aria-label="จำนวน ข้าวผัด"]')?.textContent;
  assert(!button('ดูตะกร้า'));
  await addRice(); assert.equal(riceQty(), '1'); assert(button('ดูตะกร้า').textContent.includes('45 บาท'));
  await click(host.querySelector('[aria-label="เพิ่ม ข้าวผัด"]')); assert.equal(riceQty(), '2');
  await click(host.querySelector('[aria-label="ลด ข้าวผัด"]')); await click(host.querySelector('[aria-label="ลด ข้าวผัด"]')); assert.equal(riceQty(), undefined); assert(!button('ดูตะกร้า'));
  await addRice(); await click(host.querySelector('[aria-label="เพิ่ม ข้าวผัด"]')); await click(host.querySelector('[aria-label="ลด ข้าวผัด"]'));
  assert.equal(state.calls.filter(c=>c.rpc?.startsWith('customer_food')).length,0,'edits stay local');
  await click(button('ดูตะกร้า')); assert(!host.textContent.includes('รวมชำระ'));
  await click(button('สรุปยอดและค่าส่ง · 1 ชิ้น')); assert(host.textContent.includes('รวมชำระ')); assert(host.textContent.includes('65 บาท')); assert(host.textContent.includes('บ้านเดิม'));
  assert(!state.calls.some(c=>c.rpc==='customer_food_confirm'));
  await click(button('ยืนยันสั่งและแสดง QR')); assert(state.calls.some(c=>c.rpc==='customer_food_confirm')); assert(host.textContent.includes('ออเดอร์ #321')); await unmount();
  // no browser user -> login page (not /register)
  sessionStorage.clear(); setup(); global.__deliveryTest.user=null; await mount(ui.QuickFoodOrder); await settle(); await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง')); assert.equal(global.__deliveryTest.next,'/login?next=%2Fshop%2Fshop'); assert(!state.calls.some(c=>c.rpc==='customer_food_review')); await unmount();
  // signed in but no profile row -> onboarding
  sessionStorage.clear(); setup({ profiles: [] }); await mount(ui.QuickFoodOrder); await settle(); await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง')); assert(global.__deliveryTest.next.startsWith('/onboarding?next=')); assert(!state.calls.some(c=>c.rpc==='customer_food_review')); await unmount();
  // profile without phone: ask in the cart, validate, save before review, never send to /register
  sessionStorage.clear(); setup({ profiles: [{ ...profile, phone: null, tambon_id: null }] }); await mount(ui.QuickFoodOrder); await settle(); await addRice(); await click(button('ดูตะกร้า'));
  { const phone=[...host.querySelectorAll('label')].find(l=>l.textContent.includes('เบอร์โทรให้ร้านและไรเดอร์ติดต่อ'))?.querySelector('input[type="tel"]'); assert(phone,'phone field in the cart');
    await value(phone,'123'); await click(button('สรุปยอดและค่าส่ง')); assert(host.textContent.includes('เบอร์โทรไม่ถูกต้อง')); assert(!state.calls.some(c=>c.table==='profiles'&&c.operation==='update')); assert(!state.calls.some(c=>c.rpc==='customer_food_review'));
    await value(phone,'081-234-5678'); await click(button('สรุปยอดและค่าส่ง'));
    const upd=state.calls.findIndex(c=>c.table==='profiles'&&c.operation==='update'), rev=state.calls.findIndex(c=>c.rpc==='customer_food_review');
    assert(upd>=0&&state.calls[upd].patch.phone==='0812345678'); assert(state.calls[upd].conditions.some(c=>c[0]==='eq'&&c[1]==='id'&&c[2]==='user')); assert(rev>upd,'phone saved before review');
    assert(!String(global.__deliveryTest.next??'').endsWith('/register')); } await unmount();
  // line_login_required -> explain, link to /account
  sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder); await settle(); await addRice(); await click(button('ดูตะกร้า')); { const rpc=global.__deliveryTest.db.rpc; global.__deliveryTest.db.rpc=async(n,a)=>n==='customer_food_review'?{data:{ok:false,error:'line_login_required'},error:null}:rpc(n,a); }
  await click(button('สรุปยอดและค่าส่ง')); assert(host.textContent.includes('สั่งได้เมื่อผูก LINE กับบัญชีนี้')); assert(host.querySelector('a[href="/account"]')); await unmount();
  // back link is /delivery outside /llp
  sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder); await settle(); assert(host.querySelector('a[href="/delivery"]')?.textContent.includes('ร้านทั้งหมด')); await unmount();
  // I2: the device spot from the home page is the drop-off; shops of other tambons open too
  { const goReview = async () => { await mount(ui.QuickFoodOrder); await settle(); await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง')); };
    sessionStorage.clear(); localStorage.clear(); localStorage.setItem('bowon.spot', JSON.stringify({ lat: 13, lng: 100, accuracy: 20, at: Date.now() })); setup(); await goReview();
    const rv = state.calls.find(c => c.rpc === 'customer_food_review'); assert(rv, 'reviewed'); assert.equal(rv.args.p_point.lat, 13); assert.equal(rv.args.p_point.label, 'ตำแหน่งที่เลือกไว้'); await unmount(); localStorage.clear();
    sessionStorage.clear(); setup(); await goReview(); assert.equal(state.calls.find(c => c.rpc === 'customer_food_review').args.p_point, null, 'no spot -> no point sent'); await unmount();
    sessionStorage.clear(); setup({ merchants: [{ ...shop, id: 'shop2', name: 'ร้านต่างตำบล', tambon_id: 'second' }], menu_items: [{ ...item, id: 'rice2', merchant_id: 'shop2' }] }); global.__deliveryTest.shopId = 'shop2'; await mount(ui.QuickFoodOrder); await settle();
    assert(host.textContent.includes('ร้านต่างตำบล'), 'a shop from another tambon opens'); await unmount();
    // I4 · in LINE: the LINE token decides, the browser user is never asked
    sessionStorage.clear(); setup(); global.__deliveryTest.inClient = true; await goReview();
    assert(state.calls.some(c => c.rpc === 'customer_food_review'), 'in LINE reaches the review'); assert.equal(global.__deliveryTest.getUserCalls ?? 0, 0, 'auth.getUser never called in LINE'); assert.equal(global.__deliveryTest.lineEnabled, true); await unmount();
    // /llp outside LINE, not logged in: LIFF login, nothing pushed
    sessionStorage.clear(); setup(); global.__deliveryTest.liffLoggedIn = false; await mount(ui.LiffBaseProvider, { base: '/llp', children: React.createElement(ui.QuickFoodOrder) }); await settle(); await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง'));
    assert.equal(global.__deliveryTest.liffLogin, true); assert.equal(global.__deliveryTest.next, undefined, 'nothing pushed'); assert(!state.calls.some(c => c.rpc === 'customer_food_review')); assert.equal(global.__deliveryTest.getUserCalls ?? 0, 0); await unmount();
    // outside LINE on the web: the LINE exchange is switched off (the hook is mocked, so the flag it receives is the signal)
    sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder); await settle(); assert.equal(global.__deliveryTest.lineEnabled, false, 'no LINE token exchange on the web'); await unmount();
    // LIFF still loading: no push, wait message
    sessionStorage.clear(); setup(); global.__deliveryTest.inClient = true; global.__deliveryTest.liffStatus = 'loading'; await goReview();
    assert.equal(global.__deliveryTest.next, undefined, 'nothing pushed while LIFF loads'); assert(host.textContent.includes('รอการตรวจบัญชีสักครู่')); assert(!state.calls.some(c => c.rpc === 'customer_food_review')); await unmount();
    // llp not-in-client onboarding keeps /llp
    sessionStorage.clear(); setup({ profiles: [] }); global.__deliveryTest.inClient = true; global.__deliveryTest.profile = null; await mount(ui.LiffBaseProvider, { base: '/llp', children: React.createElement(ui.QuickFoodOrder) }); await settle(); await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง'));
    assert.equal(global.__deliveryTest.next, '/onboarding?next=' + encodeURIComponent('/llp/shop/shop')); await unmount(); }
  // payment step: slip card by default, Opn QR when the gateway is on
  for (const [gateway, expected, absent] of [[undefined, 'โอนแล้ว แนบรูปสลิป', 'กำลังสร้าง QR พร้อมเพย์…'], ['opn', 'กำลังสร้าง QR พร้อมเพย์…', 'โอนแล้ว แนบรูปสลิป']]) {
    if (gateway) process.env.NEXT_PUBLIC_PAYMENT_GATEWAY = gateway; else delete process.env.NEXT_PUBLIC_PAYMENT_GATEWAY;
    sessionStorage.clear(); setup({ orders: [order], tambons: [{ ...area, settlement_promptpay_id: '0812345678' }] }); sessionStorage.setItem('quick-food:shop', JSON.stringify({ orderId: 123 })); await mount(ui.QuickFoodOrder); await settle();
    assert(host.textContent.includes('ออเดอร์ #123')); assert(host.textContent.includes(expected), 'payment step for gateway ' + gateway); assert(!host.textContent.includes(absent), 'only one payment step for gateway ' + gateway); await unmount();
  }
  delete process.env.NEXT_PUBLIC_PAYMENT_GATEWAY;
  console.log('PASS shop page session: login/onboarding redirects, phone in cart, LINE-link error, back link, payment step');
  console.log('PASS quick LINE checkout: silent immediate edits, explicit summary, shipping, saved point, explicit confirm and first-customer signup redirect');

  sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder);
  await addRice(); await click(button('ดูตะกร้า')); await click(button('สรุปยอดและค่าส่ง'));
  state.loseConfirm=true; await click(button('ยืนยันสั่งและแสดง QR'));
  assert(host.textContent.includes('กดซ้ำได้')); assert.equal(state.tables.orders.length,1);
  const token=state.calls.find(c=>c.rpc==='customer_food_confirm').args.p_token;
  await unmount(); await mount(ui.QuickFoodOrder); await click(button('ดูตะกร้า')); assert(button('ยืนยันสั่งและแสดง QR'));
  await click(button('ยืนยันสั่งและแสดง QR'));
  assert.equal(state.tables.orders.length,1); assert.equal(state.calls.filter(c=>c.rpc==='customer_food_review').length,1);
  assert(state.calls.filter(c=>c.rpc==='customer_food_confirm').every(c=>c.args.p_token===token));
  assert(host.textContent.includes('ออเดอร์ #321')); await unmount();
  console.log('PASS lost confirm response: reload preserves quote token and retries without another review/order');

  sessionStorage.clear(); setup({ menu_items: [{ ...item, is_available: false }] }); await mount(ui.QuickFoodOrder);
  assert(host.querySelector('[aria-label="ใส่ ข้าวผัด ลงตะกร้า"]').disabled); assert(host.textContent.includes('หมดชั่วคราว')); await addRice(); assert.equal(riceQty(), undefined); await unmount();
  // ร้านปิด: ลองใส่ตะกร้าได้ แต่ปุ่มสรุปยอดกดไม่ได้
  sessionStorage.clear(); setup({ merchants: [{ ...shop, is_open: false }] }); await mount(ui.QuickFoodOrder);
  assert(host.textContent.includes('ปิดอยู่')); await addRice(); await click(button('ดูตะกร้า')); assert(button('ร้านปิดอยู่ · ยังสั่งไม่ได้').disabled); await unmount();
  // ร้านยังไม่ปักหมุด: คิดค่าส่งไม่ได้ จึงใส่ตะกร้าไม่ได้เลย
  sessionStorage.clear(); setup(); state.noPin = true; await mount(ui.QuickFoodOrder);
  assert(host.textContent.includes('ยังสั่งไม่ได้ ร้านยังไม่ได้ปักหมุด')); assert(host.querySelector('[aria-label="ใส่ ข้าวผัด ลงตะกร้า"]').disabled); await addRice(); assert.equal(riceQty(), undefined); await unmount();
  sessionStorage.clear(); setup(); await mount(ui.QuickFoodOrder); await addRice(); await click(host.querySelector('[aria-label="เพิ่ม ข้าวผัด"]'));
  await unmount(); await mount(ui.QuickFoodOrder); assert.equal(riceQty(), '2');
  await click(host.querySelector('[aria-label="ลด ข้าวผัด"]')); await click(host.querySelector('[aria-label="ลด ข้าวผัด"]')); assert.equal(riceQty(), undefined); assert(host.querySelector('[aria-label="ใส่ ข้าวผัด ลงตะกร้า"]')); await unmount();
  console.log('PASS menu row feedback: sold-out/closed/no-pin guards, saved quantities and decrement to zero brings back the add button');

  setup(); global.__deliveryTest.profile=null; await mount(ui.RegisterCustomer);
  const signupFields=host.querySelectorAll('form input'); await value(signupFields[0],'ลูกค้าทดสอบ'); await value(signupFields[1],'0812345678');
  await React.act(async()=>host.querySelector('form').dispatchEvent(new window.Event('submit',{bubbles:true,cancelable:true})));
  const signup=state.calls.find(c=>c.rpc==='register_line_customer'); assert(signup,host.textContent); assert.equal(signup.args.p_name,'ลูกค้าทดสอบ'); assert.equal(signup.args.p_tambon_id,'area'); assert(!('role' in signup.args)); assert.equal(global.__deliveryTest.next,'/liff'); await unmount();
  setup(); await mount(ui.RegisterCustomer); assert.equal(global.__deliveryTest.next,'/liff'); await unmount();
  console.log('PASS customer signup: name/phone/area submission, no role escalation and complete returning customer skips form');

  const played=[];
  global.AudioContext=class {
    state='running'; currentTime=0; destination={};
    async resume() { this.state='running'; } async close() { this.state='closed'; }
    createGain() { return {gain:{setValueAtTime(){},exponentialRampToValueAtTime(){}},connect(){},disconnect(){}}; }
    createDynamicsCompressor() { return {threshold:{},knee:{},ratio:{},attack:{},release:{},connect(){},disconnect(){}}; }
    createOscillator() { const tone={frequency:{value:0},connect(){},disconnect(){},start(at){this.at=at;},stop(at){this.stopped=at===undefined;}};played.push(tone);return tone; }
  };
  const wakeLocks=[],vibrations=[];
  Object.defineProperty(navigator,'wakeLock',{configurable:true,value:{request:async kind=>{const lock={kind,released:false,release:async()=>{lock.released=true;}};wakeLocks.push(lock);return lock;}}});
  Object.defineProperty(navigator,'vibrate',{configurable:true,value:pattern=>{vibrations.push(pattern);return true;}});
  let visibility='visible'; Object.defineProperty(document,'visibilityState',{configurable:true,get:()=>visibility});
  localStorage.clear(); setup(); await mount(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1]});
  assert.equal(played.length,0,'opening jobs never autoplays');
  assert(button('แตะเพื่อเปิดเสียงแจ้งเตือนงานใหม่'),'one big tap-to-enable button');
  await value(host.querySelector('select'),'chime');
  const settingsInputs=host.querySelectorAll('input[type="number"]');
  await value(settingsInputs[0],'4');await value(settingsInputs[1],'3');await value(settingsInputs[2],'5');
  await click(button('ทดลองเสียง')); assert.equal(played.length,40); assert(played[10].at>8,'five-second gap between three-second rounds');
  await click(button('หยุดเสียงรอบนี้')); assert(played.every(t=>t.stopped));
  await React.act(async()=>root.render(React.createElement(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1,2]})));
  assert.equal(played.length,80,'one new job rings');
  await React.act(async()=>root.render(React.createElement(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1,2]})));
  assert.equal(played.length,80,'same jobs do not ring twice');
  await React.act(async()=>root.render(React.createElement(ui.JobSound,{scope:'shop-user',streamScope:'other-filter',kind:'merchant',ids:[1,2,3]})));
  assert.equal(played.length,80,'changing filter does not announce older jobs');
  visibility='hidden';await React.act(async()=>document.dispatchEvent(new window.Event('visibilitychange')));assert(played.every(t=>t.stopped));await unmount();
  await mount(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1,2]});assert.equal(host.querySelector('input[type="number"]').value,'4');assert(button('เริ่มฟังเสียงงานใหม่'));await unmount();
  await mount(ui.JobSound,{scope:'rider-user',kind:'driver',ids:[1]});assert.equal(host.querySelector('select').value,'voice');assert.equal(host.querySelector('input[type="number"]').value,'3');await unmount();visibility='visible';
  // tap anywhere resumes sound that was enabled before; the screen is held awake while enabled; the phone buzzes with each ring
  assert(vibrations.length>=2,'ringing vibrates');assert(wakeLocks.some(l=>l.kind==='screen'),'screen is kept on while sound is enabled');
  assert.equal(localStorage.getItem('job-sound:on:merchant:shop-user'),'1');
  await mount(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1,2]});
  assert(button('แตะ 1 ครั้งเพื่อเริ่มฟังเสียงงานใหม่'),'remembered: asks for one tap anywhere');const before=played.length;
  await React.act(async()=>document.body.dispatchEvent(new window.Event('pointerdown',{bubbles:true})));
  assert(host.textContent.includes('เปิดอยู่'),'one tap anywhere re-enables sound');assert.equal(played.length,before,'re-enabling is silent');
  await click(button('ปิดเสียงงานใหม่'));assert.equal(localStorage.getItem('job-sound:on:merchant:shop-user'),null,'turning off forgets');
  assert(wakeLocks.every(l=>l.released),'screen lock released when sound is off');await unmount();
  // owner's read-only "view as": every control in the page is disabled except the sound card, which moves into the fieldset's legend
  global.__deliveryTest.viewAs=true;
  await React.act(async()=>{root=createRoot(host);root.render(React.createElement('fieldset',{disabled:true},React.createElement('legend',null,React.createElement('div',{id:'sound-slot'})),React.createElement('button',{id:'other'},'อื่น'),React.createElement(ui.JobSound,{scope:'shop-user',kind:'merchant',ids:[1]})));});
  await React.act(async()=>{});
  assert(host.querySelector('#other').matches(':disabled'),'view-as keeps the page read-only');
  const slotButton=button('เริ่มฟังเสียงงานใหม่')||button('แตะเพื่อเปิดเสียง');
  assert(slotButton&&host.querySelector('#sound-slot').contains(slotButton)&&!slotButton.matches(':disabled'),'sound card is usable while viewing as someone else');
  await unmount();global.__deliveryTest.viewAs=false;
  console.log('PASS custom job sound: rounds/duration/gaps, device preferences, role tones, new jobs only, stop and hidden-page cleanup');


  localStorage.setItem('bowon.tambon', 'mock-area'); setup(); state.fail = true; await mount(ui.OrderHome); assert(host.querySelector('[role="alert"]')); assert(!host.textContent.includes('ยังไม่มีร้านเปิด')); state.fail = false; await click(button('ลองอีกครั้ง')); assert(host.textContent.includes('ร้านจำลอง')); localStorage.clear(); await unmount();
  setup({ tambons: [area, { ...area, id: 'second', name: 'ตำบลที่สอง' }], admin_scopes: [{ profile_id: 'user', tambon_id: null }] }); global.__deliveryTest.profile = { ...profile, role: 'customer' }; await mount(ui.AdminOverview); assert(host.textContent.includes('ตำบลที่สอง'), 'central team sees every tambon'); assert(host.textContent.includes('ยังไม่ตั้งค่าส่ง 2 ตำบล')); assert(host.textContent.includes('0 บาท')); await unmount();
  setup(); await mount(ui.ServiceRequest, { type: 'parcel' }); assert(button('ตรวจรายละเอียด').disabled); const addresses = host.querySelectorAll('textarea'); await value(addresses[0], 'ร้านจำลอง จุดรับ'); await value(addresses[1], 'บ้านจำลอง จุดส่ง'); await React.act(async () => host.querySelector('form').dispatchEvent(new window.Event('submit', { bubbles: true, cancelable: true }))); assert(host.querySelector('a[href*="line.me"]')); assert(!state.calls.some(c => c.operation === 'insert')); await unmount();
  setup(); await mount(ui.AppShell, { role: 'customer', children: React.createElement('h1', null, 'ทดสอบเนื้อหา') }); await click(host.querySelector('[aria-label="เปิดเมนูทั้งหมด"]')); assert(host.querySelector('dialog').open); await click(host.querySelector('[aria-label="ปิดเมนู"]')); assert(!host.querySelector('dialog').open); await unmount();
  setup(); global.__deliveryTest.profile = { ...profile, role: 'merchant', approved: false }; global.__deliveryTest.email = 'shop@example.test'; global.__deliveryTest.grants = [{ id: 'g', kind: 'merchant', status: 'pending', reason: null, created_at: '2026-12-03T05:00:00Z', approved_at: null }]; await mount(ui.AccountPage); assert(host.textContent.includes('ร้านค้า: รออนุมัติ')); assert(host.querySelector('a[href="/account/cashbook"]'), 'cashbook moved into the account page'); assert(button('ออกจากระบบ'), 'sign-out lives on the account page'); await unmount();
  setup(); global.__deliveryTest.profile = { ...profile, role: 'customer', line_user_id: 'U-qa' }; global.__deliveryTest.email = 'qa-account@line.invalid'; await mount(ui.AccountPage); { const heads = [...host.querySelectorAll('p')].map(p => p.textContent.trim()); assert(heads.includes('ตั้งเบอร์และรหัสผ่าน'), 'LINE-only customer gets the phone backup card'); assert(!heads.includes('รหัสผ่าน'), 'no change-password card without a password'); } global.__deliveryTest.email = undefined; await unmount();
  setup(); await mount(ui.AppShell, { role: 'customer', children: null }); { const nav = host.querySelector('nav[aria-label="เมนูมือถือ"]'); assert.equal(nav.querySelectorAll('a').length, 3); assert(!nav.querySelector('button'), 'customer has no more button'); assert(!host.querySelector('a[href="/account/cashbook"]')); } await unmount();
  setup(); global.__deliveryTest.profile = { ...profile, role: 'admin' }; await mount(ui.AppShell, { role: 'admin', children: null }); { const nav = host.querySelector('nav[aria-label="เมนูมือถือ"]'); assert.deepEqual([...nav.querySelectorAll('a')].map(a => a.getAttribute('href')), ['/admin', '/admin/orders', '/admin/people']); assert(nav.querySelector('button').textContent.includes('เพิ่มเติม')); assert(!host.querySelector('a[href="/admin/workspace"]')); assert(!host.querySelector('a[href="/admin/accounts"]')); assert(host.textContent.includes('ทีมงาน')); } await unmount();
  // ---- mode switch (บัญชีเดียวหลายงาน) ----
  {
    const g = (kind, status) => ({ id: kind, kind, status, reason: null, created_at: '2026-01-01', approved_at: null });
    const clearCookie = () => { document.cookie = 'bowon_mode=; path=/; max-age=0'; };
    clearCookie(); setup(); global.__deliveryTest.grants = []; await mount(ui.AppShell, { role: 'customer', children: null }); assert(!host.querySelector('[aria-label="สลับโหมด"]'), 'single mode hides switch'); await unmount();
    clearCookie(); setup(); global.__deliveryTest.grants = [g('merchant', 'approved'), g('driver', 'pending')]; await mount(ui.AppShell, { role: 'customer', children: null });
    { const sw = host.querySelector('[aria-label="สลับโหมด"]'); assert(sw, 'switch shown'); assert(sw.textContent.includes('ลูกค้า ▾')); await click(sw);
      const link = h => host.querySelector(`[role="menu"] a[href="${h}"]`);
      assert.equal(link('/delivery').textContent.trim(), 'ลูกค้า'); assert.equal(link('/merchant/orders').textContent.trim(), 'ร้านของฉัน (ร้านจำลอง)'); assert.equal(link('/driver').textContent.trim(), 'งานไรเดอร์ · รออนุมัติ'); assert(!link('/admin'), 'no team entry without staff/owner'); } await unmount();
    clearCookie(); setup(); global.__deliveryTest.grants = [g('driver', 'approved')]; global.__deliveryTest.profile = { ...profile, role: 'driver' }; await mount(ui.AppShell, { role: 'driver', children: null }); assert(document.cookie.includes('bowon_mode=driver'), 'mode remembered'); await unmount();
    clearCookie(); setup(); global.__deliveryTest.grants = [g('owner', 'approved'), g('merchant', 'approved')]; await mount(ui.AppShell, { role: 'merchant', children: null });
    { const nav = host.querySelector('nav[aria-label="เมนูมือถือ"]'); assert.deepEqual([...nav.querySelectorAll('a')].map(a => a.getAttribute('href')), ['/merchant/orders', '/merchant', '/merchant/earnings', '/account']); assert(!host.querySelector('a[href^="/admin"]:not([role="menuitem"])'), 'owner in shop mode sees no admin menu'); } await unmount();
    clearCookie(); document.cookie = 'bowon_mode=driver; path=/'; setup(); global.__deliveryTest.grants = [g('merchant', 'approved'), g('driver', 'approved')]; await mount(ui.AppShell, { role: 'driver', remember: false, children: null }); assert(document.cookie.includes('bowon_mode=driver'), 'account page keeps remembered mode'); assert(host.querySelector('[aria-label="สลับโหมด"]').textContent.includes('ไรเดอร์ ▾')); await unmount();
    clearCookie(); setup(); global.__deliveryTest.grants = [g('merchant', 'approved'), g('driver', 'approved')]; await mount(ui.AppShell, { role: 'merchant', remember: false, children: null }); assert(!document.cookie.includes('bowon_mode'), 'account page never writes the cookie'); await unmount();
    clearCookie(); document.cookie = 'bowon_mode=driver; path=/'; setup(); global.__deliveryTest.grants = [g('merchant', 'approved'), g('driver', 'approved')]; await mount(ui.AppShell, { role: 'merchant', children: null }); assert(document.cookie.includes('bowon_mode=merchant'), 'normal page still remembers'); await unmount();
    clearCookie(); setup(); global.__deliveryTest.grants = [g('driver', 'approved')]; global.__deliveryTest.viewAs = true; await mount(ui.AppShell, { role: 'driver', children: null }); assert(!document.cookie.includes('bowon_mode'), 'view-as writes no cookie'); await unmount(); delete global.__deliveryTest.viewAs;
  }
  console.log('PASS retry, admin setup warning, service request review and mobile menu controls');

  // ---- location first (spec 2.1): nearby shops from every tambon; the pin becomes the drop-off ----
  const gps = ok => Object.defineProperty(navigator, 'geolocation', { configurable: true, value: { getCurrentPosition(resolve, reject) { if (ok) resolve({ coords: { latitude: 13, longitude: 100, accuracy: 20 } }); else reject({ code: 1, PERMISSION_DENIED: 1, message: 'denied' }); } } });
  const picker = () => [...host.querySelectorAll('label')].find(l => l.textContent.includes('เลือกตำบลที่จะสั่ง'))?.querySelector('select');
  const second = { ...area, id: 'second', slug: 'second-area', name: 'ตำบลที่สอง' };
  const nearShops = [{ ...shop, lat: 13.01, lng: 100 }, { ...shop, id: 'shop2', tambon_id: 'second', name: 'ร้านตำบลที่สอง', lat: 13.002, lng: 100 }, { ...shop, id: 'shop3', name: 'ร้านไกล', lat: 14, lng: 100 }, { ...shop, id: 'shop4', name: 'ร้านไม่มีหมุด', lat: null, lng: null }];
  const spotJson = JSON.stringify({ lat: 13, lng: 100, accuracy: 20, at: Date.now() });
  localStorage.clear();
  { const km = ui.spot.distanceKm({ lat: 13, lng: 100 }, { lat: 14, lng: 100 }); assert(km > 110.7 && km < 111.7, `1 degree of latitude is about 111 km, got ${km}`); }
  localStorage.setItem('bowon.spot', '{bad'); assert.equal(ui.spot.readSpot(), null);
  localStorage.setItem('bowon.spot', JSON.stringify({ lat: 95, lng: 100, accuracy: null })); assert.equal(ui.spot.readSpot(), null);
  localStorage.setItem('bowon.spot', spotJson); assert.deepEqual(ui.spot.readSpot(), { lat: 13, lng: 100, accuracy: 20 });

  // signed-out visitor with a saved location: one rpc, no direct merchants read, shop links go to /shop/<id>
  localStorage.clear(); localStorage.setItem('bowon.spot', spotJson); setup({ tambons: [area, second], merchants: nearShops }); setup2NoSession(); await mount(ui.OrderHome); await settle();
  { const t = host.textContent; assert(t.includes('ร้านใกล้คุณ')); assert(t.indexOf('ร้านตำบลที่สอง') < t.indexOf('ร้านจำลอง'), 'nearest shop first, across tambons'); assert(!t.includes('ร้านไกล'), 'beyond 15 km hidden'); assert(!t.includes('ร้านไม่มีหมุด'), 'shop without a pin is not in the nearby list'); assert(t.includes('1.1 กม. · ค่าส่งประมาณ 25 บาท')); }
  assert(host.querySelector('a[href="/shop/shop2"]')); assert(button('เปลี่ยนตำแหน่ง') && button('เลือกตามตำบลแทน'));
  assert.deepEqual(state.calls.find(c => c.rpc === 'customer_shops').args, { p_lat: 13, p_lng: 100 });
  assert(!state.calls.some(c => c.table === 'merchants'), 'shops come only from the rpc'); assert(!state.calls.some(c => c.table === 'profiles' && c.operation !== 'read'), 'location never written to the account');
  assert(!state.calls.some(c => c.table === 'orders'), 'no orders read without a session'); assert(!host.querySelector('a[href="/customer/parcel"]'));
  await click(button('เลือกตามตำบลแทน')); await settle(); assert.equal(localStorage.getItem('bowon.spot'), null); assert(picker()); await unmount();

  // inside LLP the shop links stay in /llp
  localStorage.clear(); localStorage.setItem('bowon.spot', spotJson); setup({ tambons: [area, second], merchants: nearShops });
  await mount(ui.LiffBaseProvider, { base: '/llp', children: React.createElement(ui.OrderHome) }); await settle();
  assert(host.querySelector('a[href="/llp/shop/shop2"]')); assert(!host.querySelector('a[href="/shop/shop2"]')); await unmount();

  // no location and no tambon: nothing listed, location button and picker offered
  localStorage.clear(); gps(true); setup({ tambons: [area, second], merchants: nearShops }); global.__deliveryTest.profile = { ...profile, tambon_id: null }; await mount(ui.OrderHome); await settle();
  assert(button('ใช้ตำแหน่งตอนนี้'), 'location button first'); assert(picker(), 'tambon picker as fallback'); assert(!state.calls.some(c => c.rpc === 'customer_shops'));
  await click(button('ใช้ตำแหน่งตอนนี้')); await settle();
  assert.equal(JSON.parse(localStorage.getItem('bowon.spot')).lat, 13); assert(host.textContent.includes('ร้านตำบลที่สอง')); await unmount();

  localStorage.clear(); gps(false); setup({ tambons: [area, second], merchants: nearShops }); global.__deliveryTest.profile = { ...profile, tambon_id: null }; await mount(ui.OrderHome); await settle();
  await click(button('ใช้ตำแหน่งตอนนี้')); await settle();
  assert([...host.querySelectorAll('[role="status"]')].some(e => e.textContent.includes('เลือกตำบลแทน')), 'denied location says so'); assert(picker(), 'picker still offered');
  await value(picker(), 'second-area'); await settle();
  assert.deepEqual(state.calls.filter(c => c.rpc === 'customer_shops').at(-1).args, { p_tambon: 'second-area' });
  assert.equal(localStorage.getItem('bowon.tambon'), 'second-area'); assert(host.textContent.includes('ร้านตำบลที่สอง')); assert(!host.textContent.includes('ร้านจำลอง')); await unmount();

  // a ?t= link: the tambon is used and remembered
  localStorage.clear(); dom.window.history.pushState({}, '', '/delivery?t=second-area'); setup({ tambons: [area, second], merchants: nearShops }); setup2NoSession(); await mount(ui.OrderHome); await settle();
  assert.deepEqual(state.calls.find(c => c.rpc === 'customer_shops').args, { p_tambon: 'second-area' }); assert.equal(localStorage.getItem('bowon.tambon'), 'second-area'); assert(host.textContent.includes('ร้านตำบลที่สอง'));
  dom.window.history.pushState({}, '', '/customer'); localStorage.clear(); await unmount();

  // nothing within 15 km
  localStorage.clear(); localStorage.setItem('bowon.spot', spotJson); setup({ tambons: [area, second], merchants: [nearShops[2]] }); await mount(ui.OrderHome); await settle();
  assert(host.textContent.includes('ยังไม่มีร้านเปิดในระยะ 15 กม.')); assert(button('เลือกตามตำบลแทน')); localStorage.clear(); await unmount();

  console.log('PASS nearby shops from every tambon and tambon fallback');
  // ---- rider shares location while online (spec 2.1) ----
  { const realSet = global.setInterval, realClear = global.clearInterval; const timers = [], cleared = [];
    global.setInterval = (fn, ms) => { timers.push({ fn, ms }); return timers.length; }; global.clearInterval = id => { cleared.push(id); };
    let seen = 'visible'; Object.defineProperty(document, 'visibilityState', { configurable: true, get: () => seen });
    gps(true); setup({ drivers: [{ profile_id: 'user', vehicle_type: 'motorcycle', is_online: false }] }); global.__deliveryTest.profile = { ...profile, role: 'driver' }; await mountDriver();
    const patches = () => state.calls.filter(c => c.table === 'drivers' && c.operation === 'update').map(c => c.patch);
    const fixes = () => patches().filter(p => p.lat === 13).length;
    await click(button('เปิดพร้อมรับงาน')); await settle();
    { const online = patches().findIndex(p => p.is_online === true), located = patches().findIndex(p => p.lat === 13); assert(online >= 0 && located > online, 'going online sends the location right after'); }
    const ping = timers.findIndex(t => t.ms === 120000); assert(ping >= 0, 'pings every two minutes while online');
    const before = fixes();
    await React.act(async () => { timers[ping].fn(); }); await settle(); assert.equal(fixes(), before + 1, 'the interval sends the location');
    seen = 'hidden'; await React.act(async () => { timers[ping].fn(); }); await settle(); assert.equal(fixes(), before + 1, 'no ping while the screen is hidden');
    seen = 'visible'; await click(button('ออนไลน์ · กดพักงาน')); await settle();
    assert(timers.every((t, i) => t.ms !== 120000 || cleared.includes(i + 1)), 'going offline stops every ping');
    await unmount(); global.setInterval = realSet; global.clearInterval = realClear; }
  console.log('PASS rider location goes out on going online and every two minutes while the screen is on');
  // ---- rider job list: the database picks the jobs, the web sorts them by distance ----
  { const job = (id, extra) => ({ ...order, id, tambon_id: 'other', required_vehicle_type: null, ...extra });
    setup({ drivers: [{ profile_id: 'user', vehicle_type: 'motorcycle', is_online: true, lat: 13, lng: 100 }], orders: [job(901, { pickup_lat: 13.1, pickup_lng: 100 }), job(902), job(903, { pickup_lat: 13.01, pickup_lng: 100 })] });
    global.__deliveryTest.profile = { ...profile, role: 'driver' }; await mountDriver(); await settle();
    const text = host.textContent, at = id => text.indexOf(`#${id}`);
    assert(at(903) >= 0 && at(903) < at(901) && at(901) < at(902), 'nearest first, unmeasurable last');
    assert(text.includes('1.1 กม.') && text.includes('11.1 กม.'), 'distance shown on the card');
    const pendingQuery = state.calls.find(c => c.table === 'orders' && c.conditions?.some(([, f, v]) => f === 'status' && v === 'pending'));
    assert(pendingQuery, 'pending query ran'); assert(!pendingQuery.conditions.some(([, f]) => f === 'tambon_id'), 'no tambon filter: the database decides what the rider sees');
    await unmount(); }
  console.log('PASS rider waiting jobs sorted by distance without a tambon filter');
  // ---- final review fixes: each check names the finding it pins ----
  { const misses = [], check = (ok, msg) => { if (!ok) misses.push(msg); };
    const fresh = JSON.stringify({ lat: 13, lng: 100, accuracy: 20, at: Date.now() });
    // 1. view-as must not write the owner's location into the rider's record
    { const realSet = global.setInterval, timers = []; global.setInterval = (fn, ms) => { timers.push(ms); return 99; };
      setup(); global.__deliveryTest.profile = { ...profile, role: 'driver' }; global.__deliveryTest.viewAs = true; await mountDriver(); await settle();
      check(!timers.includes(120000), 'view-as never sends the owner location into the rider record');
      await unmount(); global.__deliveryTest.viewAs = false; global.setInterval = realSet; }
    // 2. signing out forgets the device location, so the next person on this phone does not get it
    localStorage.clear(); localStorage.setItem('bowon.spot', fresh); setup(); await mount(ui.AccountPage); await click(button('ออกจากระบบ')); await settle();
    check(localStorage.getItem('bowon.spot') === null, 'signing out forgets the device location'); await unmount();
    // 3a. a location saved hours ago is not used
    localStorage.setItem('bowon.spot', JSON.stringify({ lat: 13, lng: 100, accuracy: 20, at: Date.now() - 4 * 3600e3 })); check(ui.spot.readSpot() === null, 'a location older than three hours is not used');
    localStorage.setItem('bowon.spot', JSON.stringify({ lat: 13, lng: 100, accuracy: 20 })); check(ui.spot.readSpot() === null, 'a location with no time is not used');
    localStorage.setItem('bowon.spot', JSON.stringify({ lat: 13, lng: 100, accuracy: 20, at: Date.now() - 60e3 })); check(ui.spot.readSpot()?.lat === 13, 'a fresh location is used');
    // 4. nearby list skips shops in tambons that are not open yet or have paused orders
    { const closed = { ...area, id: 'closed', slug: 'closed-area', name: 'ตำบลยังไม่เปิด', is_active: false }, paused = { ...area, id: 'paused', slug: 'paused-area', name: 'ตำบลพักรับ', intake_blocked: true };
      localStorage.clear(); localStorage.setItem('bowon.spot', fresh);
      setup({ tambons: [area, closed, paused], merchants: [{ ...shop, lat: 13.01, lng: 100 }, { ...shop, id: 'shopC', tambon_id: 'closed', name: 'ร้านตำบลยังไม่เปิด', lat: 13.001, lng: 100 }, { ...shop, id: 'shopP', tambon_id: 'paused', name: 'ร้านตำบลพักรับ', lat: 13.002, lng: 100 }] });
      await mount(ui.OrderHome); await settle();
      const t = host.textContent; check(t.includes('ร้านจำลอง') && !t.includes('ร้านตำบลยังไม่เปิด') && !t.includes('ร้านตำบลพักรับ'), 'nearby list skips shops in tambons that cannot take orders');
      check(state.calls.some(c => c.rpc === 'customer_shops'), 'the nearby list comes from the rpc, which skips closed and paused tambons');
      localStorage.clear(); await unmount(); }
    assert.deepEqual(misses, [], 'final review findings'); }
  console.log('PASS final review fixes: view-as read only, sign-out forgets location, stale pins dropped, closed tambons hidden');

  // Task 9: one signup path, shop/rider form, my-permissions card
  {
    const fill = async (label, text) => value([...host.querySelectorAll('label')].find(l => l.textContent.includes(label)).querySelector('input,select'), text);
    const gps2 = ok => Object.defineProperty(navigator, 'geolocation', { configurable: true, value: { getCurrentPosition(resolve, reject) { if (ok) resolve({ coords: { latitude: 13, longitude: 100, accuracy: 20 } }); else reject({ code: 1, message: 'denied' }); } } });
    const settle2 = () => React.act(async () => { await new Promise(r => setTimeout(r, 5)); });
    const grant = (kind, status, extra = {}) => ({ id: kind, kind, status, reason: null, created_at: '2026-12-03T05:00:00Z', approved_at: null, ...extra });
    // onboarding: LINE account starts at once without asking for a name
    setup(); global.__deliveryTest.profile = null; global.__deliveryTest.user = { id: 'u1', email: 'x@line.invalid', app_metadata: { line_user_id: 'U1' }, user_metadata: { line_display_name: 'สมชาย' } };
    state.tables.profiles = []; await mount(ui.Onboarding); await settle2();
    { const c = state.calls.find(c => c.rpc === 'start_customer_profile'); assert(c, 'LINE account starts a profile'); assert(!('p_full_name' in (c.args ?? {})), 'LINE name is used, none sent'); }
    assert(!host.querySelector('input'), 'no name field for LINE'); assert.equal(global.__deliveryTest.next, '/'); await unmount();
    // onboarding: email account sees one name field, no role or tambon choice
    setup(); global.__deliveryTest.profile = null; global.__deliveryTest.user = { id: 'u2', email: 'a@example.test', app_metadata: {}, user_metadata: {} }; state.tables.profiles = [];
    await mount(ui.Onboarding); await settle2();
    assert([...host.querySelectorAll('label')].some(l => l.textContent.includes('ชื่อที่ให้ร้านและไรเดอร์เรียก'))); assert(!host.querySelector('select')); assert(!state.calls.some(c => c.rpc === 'start_customer_profile'));
    // line_taken shows the message and a login link
    state.rpcResult = { start_customer_profile: { ok: false, error: 'line_taken' } };
    await fill('ชื่อที่ให้ร้านและไรเดอร์เรียก', 'สมหญิง'); await click(host.querySelector('button[type="submit"]')); await settle2();
    assert(host.textContent.includes('บัญชี LINE นี้ผูกกับบัญชีอื่นแล้ว เข้าสู่ระบบด้วย LINE แทน')); assert(host.querySelector('a[href="/login"]'));
    assert.equal(state.calls.find(c => c.rpc === 'start_customer_profile').args.p_full_name, 'สมหญิง'); await unmount();
    // apply: shop needs a pin
    setup(); global.__deliveryTest.search = 'kind=merchant'; global.__deliveryTest.grants = []; gps2(true); await mount(ui.ApplyForm); await settle2();
    assert(button('ส่ง').disabled, 'submit waits for the pin'); assert(!host.textContent.includes('ปักหมุดแล้ว'));
    await click(button('ปักหมุดร้านจากตำแหน่งตอนนี้')); assert(host.textContent.includes('ปักหมุดแล้ว')); assert(host.querySelector('a[href*="google.com/maps"]'));
    await fill('ชื่อร้าน', 'ร้านป้าแดง'); await fill('ประเภท', 'อาหารตามสั่ง'); await fill('ที่อยู่ร้าน', '1 หมู่ 2'); await fill('ตำบล', 'area');
    assert(!button('ส่ง').disabled); await click(button('ส่ง')); await settle2();
    { const c = state.calls.find(c => c.rpc === 'apply_for_grant'); assert.equal(c.args.p_kind, 'merchant'); assert.equal(c.args.p_details.lat, 13); assert.equal(c.args.p_details.tambon_id, 'area'); assert.equal(c.args.p_details.name, 'ร้านป้าแดง'); }
    assert.equal(global.__deliveryTest.next, '/account');
    state.rpcResult = { apply_for_grant: { ok: false, error: 'no_pin' } }; global.__deliveryTest.next = undefined; await click(button('ส่ง')); await settle2();
    assert(host.textContent.includes('ต้องปักหมุดร้านก่อนส่ง')); assert.equal(global.__deliveryTest.next, undefined); await unmount();
    // apply: GPS refused
    setup(); global.__deliveryTest.search = 'kind=merchant'; gps2(false); await mount(ui.ApplyForm); await settle2(); await click(button('ปักหมุดร้านจากตำแหน่งตอนนี้'));
    assert(host.querySelector('[role="status"]').textContent.includes('เปิดตำแหน่งไม่ได้ ยืนที่ร้านแล้วลองใหม่')); assert(button('ส่ง').disabled); await unmount();
    // apply: rider sends vehicle and plate
    setup(); global.__deliveryTest.search = 'kind=driver'; await mount(ui.ApplyForm); await settle2();
    await fill('ยานพาหนะ', 'motorcycle'); await fill('ทะเบียน', 'กข 1234'); await fill('ตำบล', 'area'); await click(button('ส่ง')); await settle2();
    { const c = state.calls.find(c => c.rpc === 'apply_for_grant'); assert.equal(c.args.p_kind, 'driver'); assert.equal(c.args.p_details.vehicle_type, 'motorcycle'); assert.equal(c.args.p_details.plate_number, 'กข 1234'); } await unmount();
    // apply: no kind shows two big choices
    setup(); global.__deliveryTest.search = ''; await mount(ui.ApplyForm); assert(host.querySelector('a[href="/apply?kind=merchant"]').textContent.includes('อยากเปิดร้าน')); assert(host.querySelector('a[href="/apply?kind=driver"]').textContent.includes('อยากเป็นไรเดอร์')); await unmount();
    // account card
    setup(); global.__deliveryTest.grants = [grant('merchant', 'pending'), grant('driver', 'rejected', { reason: 'เอกสารไม่ครบ' })]; await mount(ui.AccountPage);
    for (const t of ['ร้านค้า: รออนุมัติ (ส่ง 3 ธ.ค.)', '✓ ลูกค้า', 'ไรเดอร์: ไม่ผ่าน (เอกสารไม่ครบ)']) assert(host.textContent.includes(t), t);
    assert(host.querySelector('a[href="/apply?kind=driver"]')); await unmount();
    setup(); global.__deliveryTest.grants = [grant('staff', 'approved'), grant('merchant', 'approved')]; await mount(ui.AccountPage);
    for (const t of ['✓ ทีมงาน', '✓ ร้านค้า']) assert(host.textContent.includes(t), t); assert(host.querySelector('a[href="/apply?kind=merchant"]') === null); assert(host.querySelector('a[href="/apply?kind=driver"]').textContent.includes('สมัครเป็นไรเดอร์')); await unmount();
    // driver suspended by grant even though profile.approved is true
    setup({ drivers: [{ profile_id: 'user', vehicle_type: 'motorcycle', is_online: false }] }); global.__deliveryTest.profile = { ...profile, role: 'driver', approved: true }; global.__deliveryTest.grants = [grant('driver', 'suspended', { reason: 'ร้องเรียน' })];
    await mountDriver(); await settle2(); assert(!button('เปิดพร้อมรับงาน') || button('เปิดพร้อมรับงาน').disabled, 'suspended grant cannot go online'); await unmount();
    // merchant banners
    setup(); global.__deliveryTest.grants = [grant('merchant', 'suspended', { reason: 'ร้องเรียน' })]; await mount(ui.MerchantWorkspace); await settle2(); assert(host.textContent.includes('ร้านถูกพักงาน: ร้องเรียน')); await unmount();
    setup(); global.__deliveryTest.grants = [grant('merchant', 'pending')]; await mount(ui.MerchantWorkspace); await settle2(); assert(host.textContent.includes('รอทีมงานอนุมัติร้าน')); await unmount();
    // open/close toggle follows the shop grant, not the profile mirror (approved here)
    const toggle = () => button('กดปิดร้าน') ?? button('กดเปิดขาย');
    for (const st of ['pending', 'suspended', 'rejected']) { setup(); global.__deliveryTest.grants = [grant('merchant', st)]; await mount(ui.MerchantWorkspace); await settle2(); assert(toggle().disabled, `toggle disabled for ${st} shop job`); await unmount(); }
    setup(); global.__deliveryTest.grants = [grant('merchant', 'approved')]; await mount(ui.MerchantWorkspace); await settle2(); assert(!toggle().disabled, 'toggle enabled for approved shop job'); await unmount();
    setup(); global.__deliveryTest.profile = { ...profile, suspended_at: '2026-12-01T00:00:00Z' }; global.__deliveryTest.grants = [grant('merchant', 'approved')]; await mount(ui.MerchantWorkspace); await settle2(); assert(toggle().disabled, 'toggle disabled when the account is suspended'); await unmount(); global.__deliveryTest.profile = profile;
    // onboarding keeps next through login
    dom.window.history.pushState({}, '', '/onboarding?next=%2Fapply%3Fkind%3Dmerchant');
    setup(); global.__deliveryTest.profile = null; global.__deliveryTest.user = null; await mount(ui.Onboarding); await settle2();
    assert.equal(global.__deliveryTest.next, '/login?next=' + encodeURIComponent('/onboarding?next=%2Fapply%3Fkind%3Dmerchant'), 'signed-out onboarding goes to login with next'); await unmount();
    dom.window.history.pushState({}, '', '/onboarding?next=https%3A%2F%2Fevil.invalid');
    setup(); global.__deliveryTest.profile = null; global.__deliveryTest.user = null; await mount(ui.Onboarding); await settle2();
    assert.equal(global.__deliveryTest.next, '/login', 'unsafe next is dropped'); await unmount();
    dom.window.history.pushState({}, '', '/customer'); global.__deliveryTest.user = null;
  }
  console.log('PASS one signup path, shop pin form, rider form and my-permissions card');

  // Task 10: approve and suspend each job separately
  {
    const settle3 = () => React.act(async () => { await new Promise(r => setTimeout(r, 5)); });
    const g = (id, kind, status, profile_id, profiles) => ({ id, kind, status, profile_id, reason: null, created_at: '2026-12-03T05:00:00Z', approved_at: null, profiles });
    const who = (id, name) => ({ id, full_name: name, phone: '0811111111', tambon_id: 'area', is_test: false });
    const team = [{ id: 'gs', kind: 'staff', status: 'approved', reason: null, created_at: '2026-12-01T00:00:00Z', approved_at: null }];
    const row = id => host.querySelector(`[data-grant="${id}"]`);
    const rowButton = (id, text) => [...row(id).querySelectorAll('button')].find(b => b.textContent.includes(text));
    const decides = () => state.calls.filter(c => c.rpc === 'decide_grant');
    // approvals page
    setup({
      role_grants: [g('g1', 'merchant', 'pending', 'p1', who('p1', 'เจ้าของหนึ่ง')), g('g2', 'merchant', 'pending', 'p2', who('p2', 'เจ้าของสอง')), g('g3', 'merchant', 'pending', 'user', who('user', 'ทีมงานเอง')), g('g4', 'driver', 'pending', 'p4', who('p4', 'ไรเดอร์สี่'))],
      merchants: [{ ...shop, id: 'm1', profile_id: 'p1', name: 'ร้านมีหมุด', lat: 13, lng: 100 }, { ...shop, id: 'm2', profile_id: 'p2', name: 'ร้านไม่มีหมุด', lat: null, lng: null }, { ...shop, id: 'm3', profile_id: 'user', name: 'ร้านของทีมงาน', lat: 13, lng: 100 }],
      drivers: [{ profile_id: 'p4', vehicle_type: 'motorcycle', plate_number: 'กข 1234' }],
    });
    global.__deliveryTest.grants = team; await mount(ui.ApprovalsPage); await settle3();
    assert(row('g1').textContent.includes('ร้านมีหมุด') && row('g1').textContent.includes('ปักหมุดแล้ว'));
    assert(!rowButton('g1', 'อนุมัติ').disabled, 'g1 can be approved');
    assert(row('g2').textContent.includes('ยังไม่ปักหมุด') && rowButton('g2', 'อนุมัติ').disabled, 'no pin, no approve');
    assert(row('g3').textContent.includes('อนุมัติของตัวเองไม่ได้') && row('g3').querySelectorAll('button').length === 0, 'own grant has no buttons');
    assert(row('g4').textContent.includes('กข 1234'), 'rider plate shown');
    assert(state.calls.some(c => c.table === 'role_grants' && String(c.fields).includes('role_grants_profile_id_fkey')), 'embed names the FK');
    await click(rowButton('g1', 'ไม่ผ่าน')); await click(rowButton('g1', 'ยืนยัน'));
    assert.equal(decides().length, 0, 'short reason sends nothing'); assert(row('g1').textContent.includes('ใส่เหตุผลอย่างน้อย 3 ตัวอักษร'));
    await click(rowButton('g1', 'ยกเลิก'));
    await click(rowButton('g1', 'อนุมัติ')); await settle3();
    assert.deepEqual(decides().map(c => c.args), [{ p_grant_id: 'g1', p_status: 'approved' }]);
    assert(!state.calls.some(c => c.table === 'profiles' && c.operation === 'update'), 'no profile approved flag any more');
    await unmount();
    // error map
    setup({ role_grants: [g('g1', 'merchant', 'pending', 'p1', who('p1', 'เจ้าของหนึ่ง'))], merchants: [{ ...shop, id: 'm1', profile_id: 'p1', lat: 13, lng: 100 }] });
    global.__deliveryTest.grants = team; state.rpcResult = { decide_grant: { ok: false, error: 'bad_transition' } }; await mount(ui.ApprovalsPage); await settle3();
    await click(rowButton('g1', 'อนุมัติ')); await settle3(); assert(row('g1').textContent.includes('สถานะเปลี่ยนไปแล้ว กดโหลดใหม่'));
    state.rpcResult = { decide_grant: { ok: false, error: 'not_found' } }; await click(rowButton('g1', 'อนุมัติ')); await settle3(); assert(row('g1').textContent.includes('ทำไม่สำเร็จ ลองใหม่')); await unmount();
    // people page: suspending the rider job leaves the shop job alone
    setup({
      profiles: [profile, { ...profile, id: 'r1', role: 'driver', full_name: 'ไรเดอร์หนึ่ง', approved: true, rating: 5 }],
      drivers: [{ profile_id: 'r1', vehicle_type: 'motorcycle', is_online: false }], merchants: [],
      role_grants: [{ id: 'gd', kind: 'driver', status: 'approved', profile_id: 'r1', reason: null }, { id: 'gm', kind: 'merchant', status: 'approved', profile_id: 'r1', reason: null }],
    });
    global.__deliveryTest.grants = team; await mount(ui.PeoplePage); await settle3();
    await click(button('ไรเดอร์ (')); assert(host.textContent.includes('พักทั้งบัญชี'), 'whole-account suspend kept');
    await click(rowButton('gd', 'พักงาน')); await value(row('gd').querySelector('textarea'), 'ไม่มาส่งงาน'); await click(rowButton('gd', 'ยืนยัน')); await settle3();
    assert.equal(decides().length, 1); assert.equal(decides()[0].args.p_grant_id, 'gd'); assert.equal(decides()[0].args.p_status, 'suspended'); assert.equal(decides()[0].args.p_reason, 'ไม่มาส่งงาน'); await unmount();
    // people page: a shop-mirror account holding both jobs is listed as a rider and only its driver grant changes
    setup({
      profiles: [profile, { ...profile, id: 'r2', role: 'merchant', full_name: 'สองงาน', approved: true, rating: 5 }],
      drivers: [{ profile_id: 'r2', vehicle_type: 'motorcycle', is_online: false }], merchants: [],
      role_grants: [{ id: 'gm2', kind: 'merchant', status: 'approved', profile_id: 'r2', reason: null }, { id: 'gd2', kind: 'driver', status: 'approved', profile_id: 'r2', reason: null }],
    });
    global.__deliveryTest.grants = team; await mount(ui.PeoplePage); await settle3();
    await click(button('ไรเดอร์ (1)')); assert(host.textContent.includes('สองงาน'), 'dual-job account is on the rider tab');
    assert(!row('gm2') || !row('gm2').textContent.includes('งานไรเดอร์'), 'shop grant not shown as rider job');
    await click(rowButton('gd2', 'พักงาน')); await value(row('gd2').querySelector('textarea'), 'ไม่มาส่งงาน'); await click(rowButton('gd2', 'ยืนยัน')); await settle3();
    assert.deepEqual(decides().map(c => [c.args.p_grant_id, c.args.p_status]), [['gd2', 'suspended']]); await unmount();
    // people page: status comes from each job's grant, not the legacy profile mirror
    {
      const rider = (id, name, extra = {}) => ({ ...profile, id, role: 'driver', full_name: name, approved: true, rating: 5, ...extra });
      const peopleWith = async (profiles, grants) => {
        setup({ profiles: [profile, ...profiles], drivers: profiles.map(p => ({ profile_id: p.id, vehicle_type: 'motorcycle', is_online: false })), merchants: [], role_grants: grants });
        global.__deliveryTest.grants = team; await mount(ui.PeoplePage); await settle3(); await click(button('ไรเดอร์ ('));
      };
      // suspended job: says ถูกพักงาน, never "ยังขาด: รออนุมัติ", and is not counted as waiting
      await peopleWith([rider('r3', 'พักงาน', { approved: false })], [{ id: 'gs3', kind: 'driver', status: 'suspended', profile_id: 'r3', reason: null }]);
      assert(row('gs3').textContent.includes('ถูกพักงาน')); assert(!host.textContent.includes('ยังขาด: รออนุมัติ'), 'no waiting gap after suspend'); assert(!host.textContent.includes('รออนุมัติ 1 ราย'), 'suspended job is not waiting'); await unmount();
      // rejected job: not listed as a rider, never "พร้อมรับงาน"
      await peopleWith([rider('r4', 'ไม่ผ่าน')], [{ id: 'gr4', kind: 'driver', status: 'rejected', profile_id: 'r4', reason: 'x' }]);
      assert(button('ไรเดอร์ (0)'), 'rejected rider is left out'); assert(!host.textContent.includes('✓ พร้อมรับงาน')); assert(!host.textContent.includes('รออนุมัติ 1 ราย')); await unmount();
      // pending job on an account whose mirror says approved: waiting banner counts it and the card is not ready
      await peopleWith([rider('r5', 'รออนุมัติ')], [{ id: 'gp5', kind: 'driver', status: 'pending', profile_id: 'r5', reason: null }]);
      assert(host.textContent.includes('รออนุมัติ 1 ราย'), 'pending grant is counted'); assert(host.textContent.includes('ยังขาด: รออนุมัติ')); assert(!host.textContent.includes('✓ พร้อมรับงาน')); await unmount();
      // approved job on an account-suspended profile is not ready
      await peopleWith([rider('r6', 'พักบัญชี', { suspended_at: '2026-12-01T00:00:00Z', suspended_reason: 'ร้องเรียน' })], [{ id: 'ga6', kind: 'driver', status: 'approved', profile_id: 'r6', reason: null }]);
      assert(host.textContent.includes('ถูกระงับ: ร้องเรียน')); assert(!host.textContent.includes('✓ พร้อมรับงาน')); await unmount();
      // overview: an account-suspended rider with an approved job is not counted active
      setup({ profiles: [profile, rider('r7', 'พักบัญชี', { suspended_at: '2026-12-01T00:00:00Z' }), rider('r8', 'ปกติ')], drivers: [{ profile_id: 'r7', vehicle_type: 'motorcycle', is_online: true }, { profile_id: 'r8', vehicle_type: 'motorcycle', is_online: true }], merchants: [],
        role_grants: [{ id: 'o7', kind: 'driver', status: 'approved', profile_id: 'r7' }, { id: 'o8', kind: 'driver', status: 'approved', profile_id: 'r8' }] });
      global.__deliveryTest.profile = { ...profile, role: 'customer' }; await mount(ui.AdminOverview); await settle3();
      assert(host.textContent.includes('ไรเดอร์ออนไลน์1/1'), 'only the normal rider counts'); await unmount(); global.__deliveryTest.profile = profile;
    }
    // settings: a superadmin profile without an owner grant gets no owner section
    setup({ tambons: [area] }); global.__deliveryTest.profile = { ...profile, role: 'superadmin' }; global.__deliveryTest.grants = team; await mount(ui.SettingsPage); await settle3();
    assert(button('บันทึกชื่อ') && !button('ปิดบริการ') && !button('เปิดบริการ'), 'no owner buttons without owner grant'); await unmount();
    setup({ tambons: [area] }); global.__deliveryTest.profile = { ...profile, role: 'customer' }; global.__deliveryTest.grants = [{ id: 'go', kind: 'owner', status: 'approved', reason: null, created_at: '2026-12-01T00:00:00Z', approved_at: null }]; await mount(ui.SettingsPage); await settle3();
    assert(button('ปิดบริการ'), 'owner grant shows the owner section'); await unmount();
    global.__deliveryTest.profile = profile;
  }
  console.log('PASS approve and suspend each job separately');
})().catch(error => { console.error(error); process.exitCode = 1; });
