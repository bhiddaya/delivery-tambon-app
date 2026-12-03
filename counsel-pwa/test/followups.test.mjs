import { test } from "node:test";
import assert from "node:assert/strict";
import { createFollowups, isQuestion, parseFollowups } from "../src/followups.mjs";
import { createKeyPicker } from "../src/gemini-keys.mjs";

test("short sounds are not questions; real questions are", () => {
  assert.equal(isQuestion("ครับ"), false);
  assert.equal(isQuestion("はい。"), false);
  assert.equal(isQuestion("[laughs]"), false);
  assert.equal(isQuestion("ราคาทองวันนี้เท่าไหร่"), true);
});

test("parse keeps 3 distinct short questions, rejects junk", () => {
  assert.deepEqual(parseFollowups('["ก?","ข?","ข?","ค?"]'), ["ก?", "ข?", "ค?"]);
  assert.deepEqual(parseFollowups("```json\n[\"a\", \"b\"]\n```"), ["a", "b"]);
  assert.deepEqual(parseFollowups("no json"), []);
  assert.deepEqual(parseFollowups('["only one"]'), []);
});

test("asks in the screen language, tries the next model, skips interpret mode", async () => {
  const calls = [];
  const fetchFn = async (url, init) => {
    calls.push({ url, body: JSON.parse(init.body) });
    if (calls.length === 1) return new Response(JSON.stringify({ error: { message: "gone" } }), { status: 404 });
    return new Response(JSON.stringify({ candidates: [{ content: { parts: [{ text: '["What to eat?","Where to stay?","How to get there?"]' }] } }] }));
  };
  const suggest = createFollowups({ keys: createKeyPicker("free", ""), fetchFn, models: ["m1", "m2"] });
  const items = await suggest("Is it raining in Phuket tomorrow?", { mode: "search", lang: "en" });
  assert.deepEqual(items, ["What to eat?", "Where to stay?", "How to get there?"]);
  assert.match(calls[1].url, /m2:generateContent/);
  assert.match(calls[1].body.systemInstruction.parts[0].text, /in English\./);
  assert.deepEqual(await suggest("แปลประโยคนี้ให้หน่อยนะ", { mode: "interpret", lang: "th" }), []);
  assert.equal(calls.length, 2);
});

test("sends the answer and the first question so follow-ups stay on the subject", async () => {
  let body;
  const fetchFn = async (url, init) => {
    body = JSON.parse(init.body);
    return new Response(JSON.stringify({ candidates: [{ content: { parts: [{ text: '["ก?","ข?","ค?"]' }] } }] }));
  };
  const suggest = createFollowups({ keys: createKeyPicker("free", ""), fetchFn, models: ["m1"] });
  await suggest("ควรซื้อทองเก็บไว้ช่วงนี้ไหม", { mode: "search", lang: "th", answer: "ทองแท่งบาทละ 45,000 [S1] บาท", first: "ราคาทองวันนี้เท่าไหร่" });
  const user = body.contents[0].parts[0].text;
  assert.match(user, /started with: ราคาทองวันนี้เท่าไหร่/);
  assert.match(user, /Answer: ทองแท่งบาทละ 45,000 บาท/);
  assert.match(body.systemInstruction.parts[0].text, /exact subject.*started with/);
  await suggest("ราคาทองวันนี้เท่าไหร่", { mode: "search", lang: "th", first: "ราคาทองวันนี้เท่าไหร่" });
  assert.doesNotMatch(body.contents[0].parts[0].text, /started with|Answer:/);
});
