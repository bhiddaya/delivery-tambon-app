import { test } from "node:test";
import assert from "node:assert/strict";
import { createFx } from "../src/fx.mjs";

const BODY = {
  result: "success",
  time_last_update_utc: "Mon, 01 Dec 2026 00:00:01 +0000",
  rates: { THB: 1, USD: 0.03, CNY: 0.2, EUR: 0.025, JPY: 4.5, GBP: 0.022, KRW: 40 },
};
const okFetch = (calls) => async (url) => {
  calls.push(url);
  return { ok: true, json: async () => BODY };
};

test("converts THB base to THB per unit", async () => {
  const fx = createFx({ fetchFn: okFetch([]) });
  const r = await fx.rates();
  assert.equal(r.thbPer.USD, 33.33);
  assert.equal(r.thbPer.JPY, 0.2222); // ต่ำกว่า 1 บาท เก็บ 4 ตำแหน่ง ไม่งั้น KRW 0.0236 กลายเป็น 0.03
  assert.equal(r.thbPer.KRW, 0.025);
  assert.deepEqual(Object.keys(r.thbPer), ["USD", "CNY", "EUR", "JPY", "GBP", "KRW"]);
  assert.equal(r.stale, false);
  assert.equal(r.at, "Mon, 01 Dec 2026 00:00:01 +0000");
});

test("caches for an hour", async () => {
  const calls = [];
  let t = 0;
  const fx = createFx({ fetchFn: okFetch(calls), now: () => t });
  await fx.rates();
  t = 3_599_000;
  await fx.rates();
  assert.equal(calls.length, 1);
  assert.match(calls[0], /^https:\/\/open\.er-api\.com\/v6\/latest\/THB$/);
});

test("source down serves cached rates", async () => {
  let t = 0;
  let down = false;
  const fetchFn = async () => {
    if (down) throw new Error("network down");
    return { ok: true, json: async () => BODY };
  };
  const fx = createFx({ fetchFn, now: () => t });
  const first = await fx.rates();
  down = true;
  t = 3_700_000;
  const second = await fx.rates();
  assert.deepEqual(second.thbPer, first.thbPer);
  assert.equal(second.stale, true);
});

test("no data at all throws", async () => {
  const fx = createFx({ fetchFn: async () => ({ ok: false, status: 503, json: async () => ({}) }) });
  await assert.rejects(fx.rates());
});
