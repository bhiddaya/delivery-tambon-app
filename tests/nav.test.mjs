// Offline test of the bottom menu: at most four buttons per role, plain role names, no tambon-agent pages.
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const base = fileURLToPath(new URL('../', import.meta.url));
const qa = createRequire(path.join(process.env.DELIVERY_QA_TOOLS || base, 'package.json'));
const esbuild = qa('esbuild');
const require = createRequire(path.join(base, 'package.json'));
const out = path.join(base, 'node_modules/.cache/nav.cjs');
fs.mkdirSync(path.dirname(out), { recursive: true });
await esbuild.build({
  stdin: { contents: "export {navFor} from './src/lib/nav'; export {ROLE_LABEL} from './src/lib/domain';", resolveDir: base, loader: 'ts' },
  absWorkingDir: base, bundle: true, platform: 'node', format: 'cjs', outfile: out, tsconfig: path.join(base, 'tsconfig.json'), logLevel: 'silent',
});
const { navFor, ROLE_LABEL } = require(out);
const roles = ['customer', 'merchant', 'driver', 'admin', 'superadmin'];

for (const r of roles) {
  const { main, more } = navFor(r);
  assert(main.length + (more.length ? 1 : 0) <= 4, `${r} has more than four bottom buttons`);
  for (const item of [...main, ...more]) {
    assert(!['/admin/workspace', '/admin/accounts', '/account/cashbook'].includes(item.href), `${r} still links ${item.href}`);
    assert(item.icon, `${r} ${item.href} has no icon`);
  }
}
assert.deepEqual(navFor('customer').main.map(i => i.label), ['สั่ง', 'ออเดอร์', 'บัญชี']);
assert.equal(navFor('customer').main[0].href, '/delivery');
assert.deepEqual(navFor('merchant').main.map(i => i.href), ['/merchant/orders', '/merchant', '/merchant/earnings', '/account']);
assert.deepEqual(navFor('driver').main.map(i => i.label), ['งาน', 'รายรับ', 'บัญชี']);
assert.deepEqual(navFor('admin').main.map(i => i.href), ['/admin', '/admin/orders', '/admin/people']);
assert.deepEqual(navFor('admin').more.map(i => i.href), ['/admin/approvals', '/admin/board', '/admin/tambon-page', '/admin/settings', '/admin/referrals', '/account']);
assert.equal(navFor('superadmin').more.at(-1).href, '/finance/cashbook');
assert(!navFor('admin').more.some(i => i.href === '/finance/cashbook'), 'team must not see project money');
assert.deepEqual(ROLE_LABEL, { customer: 'ลูกค้า', driver: 'ไรเดอร์', merchant: 'ร้านค้า', admin: 'ทีมงาน', superadmin: 'เจ้าของ' });
console.log('PASS nav: four buttons at most, plain role names, no tambon-agent pages');
