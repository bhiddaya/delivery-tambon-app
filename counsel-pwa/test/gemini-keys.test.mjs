import { test } from "node:test";
import assert from "node:assert/strict";
import { createKeyPicker } from "../src/gemini-keys.mjs";

test("คีย์ Gemini: ฟรีก่อน โควตาหมดใช้เสียเงิน 1 ชั่วโมง แล้วกลับมาฟรี", () => {
  let t = 0;
  const keys = createKeyPicker("FREE", "PAID", () => t);
  assert.equal(keys.current(), "FREE");
  assert.equal(keys.noteError("network closed"), false);
  assert.equal(keys.noteError("You exceeded your current quota"), true);
  assert.equal(keys.current(), "PAID");
  assert.equal(keys.noteError("RESOURCE_EXHAUSTED"), false); // สลับแล้ว ไม่ต้องสลับซ้ำ
  t += 3_600_001;
  assert.equal(keys.current(), "FREE");
  const freeOnly = createKeyPicker("FREE", "");
  assert.equal(freeOnly.noteError("429 quota"), false);
  assert.equal(freeOnly.current(), "FREE");
});

test("Paxa/ElevenLabs: เครดิตคีย์ฟรีหมด (402) ใช้คีย์เสียเงินทำงานเดิมซ้ำทันที แต่ 429 (ทำพร้อมกันไม่ได้) ไม่สลับ", async () => {
  const { createKeyPicker, isOutOfCredits } = await import("../src/gemini-keys.mjs");
  const { createPaxa } = await import("../src/paxa.mjs");
  const used = [];
  let freeStatus = 429;
  const fetchFn = async (url, init) => {
    const key = init.headers["x-api-key"];
    used.push(key);
    if (key === "free" && freeStatus) return { ok: false, status: freeStatus, text: async () => (freeStatus === 402 ? "insufficient credits" : "busy") };
    return { ok: true, arrayBuffer: async () => new ArrayBuffer(2) };
  };
  const synth = createPaxa(createKeyPicker("free", "paid", undefined, isOutOfCredits), fetchFn);
  await assert.rejects(synth("ก", "foithong"), /429/); // ไม่ใช่เครดิตหมด: ไม่ใช้คีย์เสียเงิน
  freeStatus = 402;
  assert.equal((await synth("ข", "foithong")).length, 2);
  assert.deepEqual(used, ["free", "free", "paid"]);
  assert.equal((await synth("ค", "foithong")).length, 2); // ช่วงนี้ใช้คีย์เสียเงินต่อ ไม่ลองคีย์ฟรีซ้ำ
  assert.equal(used.at(-1), "paid");
  const single = createPaxa("only", fetchFn); // คีย์เดียวแบบเดิมยังใช้ได้
  await single("ง", "foithong");
  assert.equal(used.at(-1), "only");
});
