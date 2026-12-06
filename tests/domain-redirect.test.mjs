// Run: node --experimental-strip-types tests/domain-redirect.test.mjs
import assert from "node:assert/strict";
import { createRequire } from "node:module";
import config from "../next.config.ts";

const { pathToRegexp } = createRequire(import.meta.url)("next/dist/compiled/path-to-regexp");

const rules = await config.redirects();
const rule = rules.find(r => r.has?.some(h => h.type === "host" && h.value === "delivery-tambon-app-v3.vercel.app"));
assert.ok(rule, "old vercel.app address must redirect");
assert.equal(rule.destination, "https://www.borvornthai.com/:path");
assert.equal(rule.permanent, false, "temporary until the new address is proven");

// API routes stay on the old address: LINE and n8n call them and may not follow redirects.
const source = pathToRegexp(rule.source, [], { strict: true, sensitive: false, delimiter: "/" });
for (const page of ["/", "/delivery", "/t/test", "/liff/order"]) assert.ok(source.test(page), page);
for (const api of ["/api/line/webhook", "/api/public/tambons"]) assert.ok(!source.test(api), api);

// Moved pages: 308, after the old-address rule; API, LIFF entry points and shop pages never redirect.
assert.equal(rules[0], rule, "old-address rule stays first");
assert.ok(rules.some(r => r.source === "/apply-tambon" && r.destination === "/apply" && r.permanent === true && !r.has), "/apply-tambon -> /apply (308)");
for (const from of ["/liff", "/customer"]) assert.ok(rules.some(r => r.source === from && r.destination === "/delivery" && r.permanent === true && !r.has), `${from} -> /delivery (308)`);
const moved = rules.filter(r => !r.has).map(r => pathToRegexp(r.source, [], { strict: true, sensitive: false, delimiter: "/" }));
for (const keep of ["/api/line/webhook", "/liff/tree", "/liff/ref", "/liff/referral", "/liff/entry", "/llp", "/llp/shop/abc", "/t/test", "/apply", "/liff/register", "/llp/register", "/customer/orders"]) {
  assert.ok(!moved.some(re => re.test(keep)), `${keep} must not redirect`);
}

// The LIFF shop flow still sends people without phone/tambon to /register (liff or llp base); no rule may match it (moves in a later PR).
assert.ok(!rules.some(r => r.destination === "/onboarding"), "nothing redirects to /onboarding yet");
for (const link of ["/liff/register", "/llp/register"]) assert.ok(!rules.some(r => !r.has && pathToRegexp(r.source, [], { strict: true, sensitive: false, delimiter: "/" }).test(link)), `${link} reaches the register page`);

console.log("PASS old address redirects pages to www.borvornthai.com and leaves /api alone");
