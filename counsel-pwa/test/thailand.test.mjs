import { test } from "node:test";
import assert from "node:assert/strict";
import { createThailandAsk, VOICE_LINK } from "../src/thailand.mjs";
import { SEARCH_TEXT_PROMPT, todayTh } from "../src/prompts.mjs";

const answer = (...texts) => ({ ok: true, status: 200, json: async () => ({ candidates: [{ content: { parts: texts.map((text) => ({ text })) } }] }) });
const fail = (status) => ({ ok: false, status, json: async () => ({ error: { message: `HTTP ${status}` } }) });

test("sends google search tool and system prompt", async () => {
  const calls = [];
  const fetchFn = async (url, init) => {
    calls.push({ url, init, body: JSON.parse(init.body) });
    return answer("ร้าน **ข้าวซอยแม่สาย** ", "อยู่แถวนิมมาน");
  };
  const { ask } = createThailandAsk({ keys: "k-free", fetchFn });
  const r = await ask("ร้านข้าวซอยแถวนิมมาน");
  assert.deepEqual(r, { text: "ร้าน ข้าวซอยแม่สาย อยู่แถวนิมมาน", fallback: false });
  assert.equal(calls.length, 1);
  assert.match(calls[0].url, /\/models\/gemini-3\.8-flash:generateContent$/);
  assert.equal(calls[0].init.headers["x-goog-api-key"], "k-free");
  assert.deepEqual(calls[0].body.tools, [{ google_search: {} }]);
  assert.ok(calls[0].body.systemInstruction.parts[0].text.startsWith(SEARCH_TEXT_PROMPT + todayTh().slice(0, 12)));
  assert.equal(calls[0].body.contents[0].parts[0].text, "ร้านข้าวซอยแถวนิมมาน");
});

test("next model on 404", async () => {
  const urls = [];
  const fetchFn = async (url) => {
    urls.push(url);
    return urls.length === 1 ? fail(404) : answer("ตอบได้");
  };
  const r = await createThailandAsk({ keys: "k", fetchFn }).ask("อากาศเชียงใหม่วันนี้");
  assert.equal(r.text, "ตอบได้");
  assert.equal(urls.length, 2);
  assert.match(urls[1], /gemini-3\.7-flash/);
});

test("quota on every model returns fallback", async () => {
  const r = await createThailandAsk({ keys: "k", fetchFn: async () => fail(429) }).ask("ที่เที่ยวบางแสน");
  assert.equal(r.fallback, true);
  assert.ok(r.text.includes("https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1&openExternalBrowser=1"));
  assert.equal(VOICE_LINK, "https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1&openExternalBrowser=1");
});

test("empty question rejected", async () => {
  await assert.rejects(createThailandAsk({ keys: "k", fetchFn: async () => answer("x") }).ask("   "));
});

test("today is the Thai date, not UTC (05:55 on 4 Dec in Thailand is still 3 Dec in UTC)", () => {
  const line = todayTh(new Date("2026-12-03T22:55:00Z"));
  assert.match(line, /4 ธันวาคม/);
  assert.match(line, /05:55/);
});
