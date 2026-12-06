// Offline test of grant -> mode rules (no database, no browser).
import assert from 'node:assert/strict';
import fs from 'node:fs';
import path from 'node:path';
import { createRequire } from 'node:module';
import { fileURLToPath } from 'node:url';
const base = fileURLToPath(new URL('../', import.meta.url));
const qa = createRequire(path.join(process.env.DELIVERY_QA_TOOLS || base, 'package.json'));
const esbuild = qa('esbuild');
const require = createRequire(path.join(base, 'package.json'));
const out = path.join(base, 'node_modules/.cache/grants.cjs');
fs.mkdirSync(path.dirname(out), { recursive: true });
await esbuild.build({
  stdin: { contents: "export * from './src/lib/grants';", resolveDir: base, loader: 'ts' },
  absWorkingDir: base, bundle: true, platform: 'node', format: 'cjs', outfile: out, tsconfig: path.join(base, 'tsconfig.json'), logLevel: 'silent',
});
const { modesFor, pickMode, grantStatus, isOwner, modeHome, MODE_LABEL } = require(out);
const g = (kind, status) => ({ id: kind, kind, status, reason: null, created_at: 'x', approved_at: null });

assert.deepEqual(modesFor([]), ['customer']);
assert.deepEqual(modesFor([g('merchant', 'pending'), g('driver', 'approved')]), ['customer', 'merchant', 'driver']);
assert.deepEqual(modesFor([g('merchant', 'suspended')]), ['customer', 'merchant']);
assert.deepEqual(modesFor([g('merchant', 'rejected')]), ['customer']);
assert(modesFor([g('staff', 'approved')]).includes('team'));
assert(!modesFor([g('staff', 'pending')]).includes('team'));
assert(modesFor([g('owner', 'approved')]).includes('team'));
assert(!modesFor([g('owner', 'pending')]).includes('team'));

const both = [g('merchant', 'approved'), g('driver', 'approved')];
assert.equal(pickMode('driver', both), 'driver');
assert.equal(pickMode('team', [g('merchant', 'approved')]), 'merchant');
assert.equal(pickMode(undefined, [g('staff', 'approved')]), 'customer');
assert.equal(pickMode('<b>', []), 'customer');
assert.equal(pickMode(undefined, both), 'merchant');
assert.equal(pickMode(undefined, [g('driver', 'pending')]), 'driver');

assert.equal(grantStatus([g('driver', 'pending')], 'driver'), 'pending');
assert.equal(grantStatus([], 'driver'), null);
assert.equal(isOwner([g('owner', 'approved')]), true);
assert.equal(isOwner([g('owner', 'suspended')]), false);
assert.equal(modeHome('merchant'), '/merchant/orders');
assert.deepEqual(MODE_LABEL, { customer: 'ลูกค้า', merchant: 'ร้านค้า', driver: 'ไรเดอร์', team: 'ทีมงาน' });
console.log('PASS grants: modes come from grant status, saved mode only if still allowed');
