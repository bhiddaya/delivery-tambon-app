import { test } from "node:test";
import assert from "node:assert/strict";
import { rescueSilentSearch } from "../src/silent-search.mjs";

const setup = (answer = { text: "ดอยสุเทพ https://x.test/a ม่อนแจ่ม", fallback: false }) => {
  const asked = [];
  const sent = [];
  const callbacks = { onTurnComplete: () => {} };
  const rescue = rescueSilentSearch(callbacks, { ask: async (q) => (asked.push(q), answer), sendText: (t) => sent.push(t) });
  return { callbacks, rescue, asked, sent, flush: () => new Promise((r) => setTimeout(r, 0)) };
};

test("searched then silent: searches itself once and hands the result to Gemini without links", async () => {
  const { callbacks, asked, sent, flush } = setup();
  callbacks.onUserText("แนะนำที่เที่ยว");
  callbacks.onUserText("ในเชียงใหม่หน่อย");
  callbacks.onSearched();
  callbacks.onTurnComplete();
  await flush();
  assert.deepEqual(asked, ["แนะนำที่เที่ยวในเชียงใหม่หน่อย"]);
  assert.match(sent[0], /ดอยสุเทพ/);
  assert.doesNotMatch(sent[0], /https?:/);
  callbacks.onSearched(); // เทิร์นที่ตอบผลค้นเงียบอีก: ไม่กู้ซ้ำ
  callbacks.onTurnComplete();
  await flush();
  assert.equal(asked.length, 1);
});

test("no rescue when Gemini spoke, did not search, was interrupted, or heard only a short sound", async () => {
  for (const run of [
    (c) => (c.onSearched(), c.onAudio("x")),
    (c) => (c.onSearched(), c.onBotText("ครับ")),
    () => {},
    (c) => (c.onSearched(), c.onInterrupted()),
  ]) {
    const { callbacks, asked, flush } = setup();
    callbacks.onUserText("ราคาทองวันนี้เท่าไหร่");
    run(callbacks);
    callbacks.onTurnComplete();
    await flush();
    assert.equal(asked.length, 0);
  }
  const { callbacks, asked, flush } = setup();
  callbacks.onUserText("ครับ");
  callbacks.onSearched();
  callbacks.onTurnComplete();
  await flush();
  assert.equal(asked.length, 0);
});

test("typed question is used; failed search asks Gemini to answer from what it knows", async () => {
  const { callbacks, rescue, asked, sent, flush } = setup({ text: "ค้นหาไม่ได้ชั่วคราว", fallback: true });
  rescue.typed("พรุ่งนี้ฝนตกที่ภูเก็ตไหม");
  callbacks.onSearched();
  callbacks.onTurnComplete();
  await flush();
  assert.deepEqual(asked, ["พรุ่งนี้ฝนตกที่ภูเก็ตไหม"]);
  assert.match(sent[0], /จากความรู้ที่มี/);
  assert.doesNotMatch(sent[0], /ค้นหาไม่ได้ชั่วคราว/);
});
