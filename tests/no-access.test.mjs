// Offline test of the "this page is not for you" message: one sentence, one way forward, never echoes the URL.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const base = fileURLToPath(new URL('../', import.meta.url));
const qa = createRequire(path.join(process.env.DELIVERY_QA_TOOLS || base, 'package.json'));
const esbuild = qa('esbuild');
const require = createRequire(path.join(base, 'package.json'));
const out = path.join(base, 'node_modules/.cache/no-access.cjs');
fs.mkdirSync(path.dirname(out), { recursive: true });
await esbuild.build({
  stdin: { contents: "export {noAccessMessage} from './src/lib/no-access';", resolveDir: base, loader: 'ts' },
  absWorkingDir: base, bundle: true, platform: 'node', format: 'cjs', outfile: out, tsconfig: path.join(base, 'tsconfig.json'), logLevel: 'silent',
});
const { noAccessMessage } = require(out);

const shop = noAccessMessage('customer', 'merchant', 'approved');
assert.equal(shop.title, 'หน้านี้สำหรับลูกค้า บัญชีนี้ใช้งานเป็นร้านค้า');
assert.deepEqual(shop.action, { href: '/merchant/orders', label: 'ไปหน้าของฉัน' }, 'a shop sent to /customer must not loop back to /customer');
assert.equal(noAccessMessage('admin', 'customer', null).title, 'หน้านี้สำหรับทีมงาน บัญชีนี้ใช้งานเป็นลูกค้า');
assert.deepEqual(noAccessMessage('login', 'driver', null), { title: 'หน้านี้ต้องเข้าด้วย LINE หรือรหัสผ่าน', action: { href: '/login', label: 'เข้าสู่ระบบอีกครั้ง' } });
for (const applied of [null, 'rejected']) {
  assert.deepEqual(noAccessMessage('merchant', 'customer', applied), { title: 'หน้านี้สำหรับร้านค้า บัญชีนี้ยังไม่ได้เปิดร้าน', action: { href: '/apply?kind=merchant', label: 'สมัครเปิดร้าน' } });
  assert.deepEqual(noAccessMessage('driver', 'customer', applied), { title: 'หน้านี้สำหรับไรเดอร์ บัญชีนี้ยังไม่ได้สมัครไรเดอร์', action: { href: '/apply?kind=driver', label: 'สมัครเป็นไรเดอร์' } });
}
assert.equal(noAccessMessage('merchant', 'customer', 'rejected').action.href, '/apply?kind=merchant');
// already applied (pending/suspended) -> no apply button, just the plain reason
assert.equal(noAccessMessage('merchant', 'customer', 'pending').title, 'หน้านี้สำหรับร้านค้า บัญชีนี้ใช้งานเป็นลูกค้า');
assert.equal(noAccessMessage('merchant', 'customer', 'suspended').action.href, '/customer');
for (const need of ['<b>x', undefined, 'toString', '__proto__']) {
  const m = noAccessMessage(need, 'customer', null);
  assert.equal(m.title, 'เปิดหน้านี้ไม่ได้', `need=${need}`);
  assert.deepEqual(m.action, { href: '/customer', label: 'ไปหน้าของฉัน' });
}
console.log('PASS no-access: plain reason, one button, typed-in values never shown');
