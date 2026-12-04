import { test } from "node:test";
import assert from "node:assert/strict";
import { createChunker, createPaxa, keepSpaces, pcmChunks, thaiNumber, tidyThai } from "../src/paxa.mjs";

test("ข้อความของ Haiku เก็บช่องว่างไว้เป็นจุดเว้นหายใจ และอ่านตัวเลขเป็นคำ", () => {
  assert.equal(keepSpaces("จรณะ ๑๕ คือข้อปฏิบัติ  [S2] วิชชา ๘\nซึ่งเป็น"), "จรณะ สิบห้า คือข้อปฏิบัติ วิชชา แปด\nซึ่งเป็น"); // ขึ้นบรรทัด = จบประโยค คงไว้ให้ Paxa หยุด
  assert.equal(tidyThai("จรณะ ๑๕ คือ"), "จรณะ สิบห้า คือ"); // คำถอดเสียงของ Gemini: ลบช่องว่างกลางคำ แต่เว้นรอบตัวเลข
  assert.equal(keepSpaces("ที่เป็น “ปัญญา” แท้ ๆ (พตฐ. เล่ม ๙ ข้อ ๑๒๗ - ๑๓๘)"), "ที่เป็น ปัญญา แท้ๆ พตฐ. เล่ม เก้า ข้อ หนึ่งร้อยยี่สิบเจ็ด ถึง หนึ่งร้อยสามสิบแปด");
});

test("อ้างอิงที่เขียนติดกันถูกเว้นวรรค ไม่อ่านเป็นพืด", () => {
  assert.equal(keepSpaces("ปรากฏในพระไตรปิฎกเล่ม๙ข้อ๑๒๗"), "ปรากฏในพระไตรปิฎก เล่ม เก้า ข้อ หนึ่งร้อยยี่สิบเจ็ด");
  assert.equal(keepSpaces("หนังสือคนเหนือธรรมดาหน้า 11"), "หนังสือคนเหนือธรรมดา หน้า สิบเอ็ด");
  assert.equal(keepSpaces("ข้อปฏิบัติ ข้างหน้า"), "ข้อปฏิบัติ ข้างหน้า"); // ไม่ใช่อ้างอิง (ไม่มีเลขตาม) ไม่แตะ
});

test("ภาษาอื่นไม่แปลงตัวเลขเป็นคำไทย", () => {
  assert.equal(keepSpaces('The eight "vijja" are listed in chapter 9 (verse 127).'), "The eight vijja are listed in chapter 9 verse 127 .");
  assert.equal(keepSpaces("八种明 第9卷"), "八种明 第9卷");
  assert.equal(keepSpaces("Merit, or *puñña*, is **good**"), "Merit, or puñña, is good");
  assert.equal(keepSpaces("八明是佛教的“วิชชา ๘”（วิปัสสนาญาณ）"), "八明是佛教的 วิชชา ๘ （วิปัสสนาญาณ）"); // จีนปนบาลีไทย: ไม่แปลงเลขเป็นคำไทย
  assert.equal(keepSpaces("วิชชา ๘ (eight knowledges)"), "วิชชา แปด eight knowledges"); // ไทยเป็นหลัก: แปลงตามเดิม
});

test("อ่านตัวเลขเป็นคำไทย", () => {
  const cases = { 0: "ศูนย์", 1: "หนึ่ง", 11: "สิบเอ็ด", 21: "ยี่สิบเอ็ด", 101: "หนึ่งร้อยเอ็ด", 2538: "สองพันห้าร้อยสามสิบแปด", 1000000: "หนึ่งล้าน", 603775: "หกแสนสามพันเจ็ดร้อยเจ็ดสิบห้า" };
  for (const [n, words] of Object.entries(cases)) assert.equal(thaiNumber(n), words);
});

test("แบ่งคำถอดเสียงเป็นช่วง: ช่วงแรกสั้น ตัดที่ช่องว่าง ไม่ตัดกลางคำ ที่เหลือส่งตอนจบเทิร์น", () => {
  const parts = [];
  const c = createChunker((p) => parts.push(p), 10, 20);
  for (const w of ["สวัสดี ", "ครับ ", "วันนี้", " อากาศ", " ดีมาก", " เลย", " นะครับ", " ไปเที่ยว", " กันไหม"]) c.push(w);
  c.end();
  assert.equal(parts.join(""), "สวัสดี ครับ วันนี้ อากาศ ดีมาก เลย นะครับ ไปเที่ยว กันไหม");
  assert.ok(parts.length >= 3);
  assert.ok(parts[0].length < 20);
  assert.ok(parts.slice(1).every((p) => p.startsWith(" "))); // ตัดที่ช่องว่างเสมอ ไม่ตัดกลางคำ
  c.push("ทิ้ง");
  c.reset();
  c.end();
  assert.equal(parts.join(""), "สวัสดี ครับ วันนี้ อากาศ ดีมาก เลย นะครับ ไปเที่ยว กันไหม");
});

test("ขอเสียง pcm 24 kHz ด้วย x-api-key และส่งทีละงาน", async () => {
  const calls = [];
  let running = 0;
  let maxRunning = 0;
  const fetchFn = async (url, init) => {
    running++;
    maxRunning = Math.max(maxRunning, running);
    calls.push({ url, headers: init.headers, body: JSON.parse(init.body) });
    await new Promise((r) => setTimeout(r, 20));
    running--;
    return { ok: true, arrayBuffer: async () => new Uint8Array([1, 2, 3, 4]).buffer };
  };
  const synth = createPaxa("pk", fetchFn);
  const [a, b] = await Promise.all([synth("หนึ่ง", "khanomkrok"), synth("สอง", "foithong")]);
  assert.equal(maxRunning, 1); // แผนฟรีทำได้ทีละงาน
  assert.equal(calls[0].url, "https://api.paxalabs.com/v1/tts");
  assert.equal(calls[0].headers["x-api-key"], "pk");
  assert.deepEqual(calls[0].body, { text: "หนึ่ง", voice: "khanomkrok", model: "paxa-tts-flash-v2", format: "pcm", sample_rate: 24000 });
  assert.equal(a.length, 4);
  assert.equal(b.length, 4);
});

test("งานที่ล้มไม่ทำให้คิวค้าง", async () => {
  let n = 0;
  const fetchFn = async () => (++n === 1 ? { ok: false, status: 429 } : { ok: true, arrayBuffer: async () => new ArrayBuffer(2) });
  const synth = createPaxa("pk", fetchFn);
  await assert.rejects(synth("ก", "foithong"), /HTTP 429/);
  assert.equal((await synth("ข", "foithong")).length, 2);
});

test("ตัดช่องว่างกลางคำไทยจากคำถอดเสียง และแบ่ง pcm ทีละ 1 วินาที", () => {
  assert.equal(tidyThai("เข้าใจ เลย ว่า  การหงุดหงิด กับ คนในบ้าน OK นะ"), "เข้าใจเลยว่าการหงุดหงิดกับคนในบ้าน OK นะ");
  assert.equal(tidyThai("ลองดูนะ [S110, P1] การมีเพื่อน"), "ลองดูนะการมีเพื่อน");
  const parts = [];
  const c = createChunker((p) => parts.push(p), 5, 5);
  for (const w of ["ลอง ดูนะ ", "[S110,", " P1]", " การมี", " เพื่อน"]) c.push(w);
  c.end();
  assert.ok(parts.every((p) => (p.match(/\[/g) || []).length === (p.match(/\]/g) || []).length)); // ไม่ตัดกลางวงเล็บ
  const chunks = pcmChunks(Buffer.alloc(100000));
  assert.deepEqual(chunks.map((c) => Buffer.from(c, "base64").length), [48000, 48000, 4000]);
});

test("ความเร็วพูด: จำกัด 0.7-1.2 ขั้นละ 0.05 ค่าแปลกเป็น 1", async () => {
  const { speedOf } = await import("../src/paxa.mjs");
  assert.deepEqual([0.5, 0.72, 1, 1.13, 2, "x", undefined].map((v) => speedOf(v).toFixed(2)), ["0.70", "0.70", "1.00", "1.15", "1.20", "1.00", "1.00"]);
});

test("คำอ่านเฉพาะ: อนิยต/นิยต เปลี่ยนเป็นตัวสะกดตามเสียงก่อนอ่าน", async () => {
  const { sayWords } = await import("../src/pronounce.mjs");
  const { sayable } = await import("../src/paxa.mjs");
  assert.equal(sayWords("ขั้นที่ 3 คืออนิยตโพธิสัตว์ ต่างจากนิยตโพธิสัตว์"), "ขั้นที่ 3 คืออะนิยะตะโพธิสัตว์ ต่างจากนิยะตะโพธิสัตว์");
  assert.match(sayable("อนิยตโพธิสัตว์"), /อะนิยะตะโพธิสัตว์/);
});

test("ตารางคำอ่านจาก n8n: รวมกับคำเดิม คำยาวก่อน ดึงไม่ได้ใช้ชุดเดิมต่อ", async () => {
  const { sayWords, setPronounce, startPronounceSync, pronounceWords } = await import("../src/pronounce.mjs");
  const table = { words: { ฌาน: "ชาน", ปฐมฌาน: "ปะ-ถม-มะ-ชาน", เสีย: 5 } };
  await startPronounceSync("http://n8n/webhook/pronounce-words", async () => ({ ok: true, json: async () => table }));
  assert.equal(sayWords("ปฐมฌาน และฌาน กับอนิยต"), "ปะถมมะชาน และชาน กับอะนิยะตะ");
  assert.equal(pronounceWords().เสีย, undefined); // ค่าที่ไม่ใช่ข้อความถูกข้าม
  await startPronounceSync("http://n8n/webhook/pronounce-words", async () => ({ ok: false, status: 500 }));
  assert.equal(sayWords("ฌาน"), "ชาน"); // ดึงไม่ได้ ใช้ชุดเดิมต่อ
  setPronounce({}); // คืนค่าเดิมให้ test อื่น
  assert.equal(sayWords("ฌาน"), "ฌาน");
});

test("แทนเฉพาะทั้งคำ: กรรม -> กำ ไม่ทำให้ กรรมการ/ธรรมชาติ เพี้ยน แต่คำผสมที่ตัดได้ยังแทน", async () => {
  const { sayWords, setPronounce } = await import("../src/pronounce.mjs");
  setPronounce({ กรรม: "กำ", ธรรม: "ทำ", ฌาน: "ชาน", ทุติยฌาน: "ทุ-ติ-ยะ-ชาน" });
  assert.equal(sayWords("กรรมการ ผลของกรรม ธรรมชาติ"), "กรรมการ ผลของกำ ธรรมชาติ");
  assert.equal(sayWords("ทุติยฌาน และฌาน"), "ทุติยะชาน และชาน");
  // ศัพท์บาลียาวที่ตัวตัดคำตัดผิดที่ (ติดคำถัดไป) ยังแทนได้
  setPronounce({ ปฏิจจสมุปบาท: "ปะ-ติ-จะ-สะ-หมุ-ปะ-บาท", กรรม: "กำ" });
  // คำยาวติดคำถัดไป: เว้นวรรคคั่น (เสียงไม่อ่านพยางค์ข้ามคำ) แต่ไม่คั่นหน้าสระหลัง/ช่องว่างที่มีอยู่แล้ว
  assert.equal(sayWords("หลักปฏิจจสมุปบาทอธิบายกรรมการ"), "หลักปะติจะสะหมุปะบาท อธิบายกรรมการ");
  setPronounce({ ไตรปิฎก: "ไตร-ปิ-ฎก" });
  assert.equal(sayWords("พระไตรปิฎกระบุว่า ในพระไตรปิฎก เล่ม"), "พระไตรปิฎก ระบุว่า ในพระไตรปิฎก เล่ม");
  assert.equal(sayWords("ไตรปิฎกะ"), "ไตรปิฎกะ");
  // คำสั้นที่คำอ่านเหมือนตัวสะกด (ใส่ไว้คั่นคำ) เว้นวรรค คำสั้นที่เปลี่ยนคำอ่านไม่เว้นวรรค
  setPronounce({ ต้นหน: "ต้น-หน", มรรค: "มัก", "เจตโส อภินิโรปนา": "เจ-ตะ-โส อะ-พิ-นิ-โร-ปะ-นา" });
  assert.equal(sayWords("ต้นหนกับต้นกล จากต้นหน ก็ไม่รู้"), "ต้นหน กับต้นกล จากต้นหน ก็ไม่รู้");
  assert.equal(sayWords("มรรคมีองค์ 8"), "มักมีองค์ 8");
  assert.equal(sayWords("อัปปนาและเจตโส อภินิโรปนาเป็นต้นกล"), "อัปปนาและเจตะโส อะพินิโรปะนา เป็นต้นกล");
  setPronounce({});
});

test("คำสะกดผิดจากต้นฉบับ: หดหู -> หดหู่ (ไม่ซ้ำวรรณยุกต์) และ ํา -> ำ แก้ตอนค้นเจอ", async () => {
  const { fixSpelling } = await import("../src/pronounce.mjs");
  const { pickSources } = await import("../src/teachings.mjs");
  assert.equal(fixSpelling("จิตหดหู เข้าสู่ หดหู่แล้ว ทําวัตร"), "จิตหดหู่ เข้าสู่ หดหู่แล้ว ทำวัตร");
  assert.equal(fixSpelling("อัปปนาและเจตโสภินิโรปนา เจตโสอภินิโรปนา เจตโส อภินิโรปนา"), "อัปปนาและเจตโส อภินิโรปนา เจตโส อภินิโรปนา เจตโส อภินิโรปนา");
  const { finishAnswer } = await import("../src/compose.mjs");
  assert.equal(finishAnswer("ส่วนอัปปนาและเจตโสภินิโรปนาเป็นต้นกล", []).text, "ส่วนอัปปนาและเจตโส อภินิโรปนาเป็นต้นกล"); // คำตอบของ Haiku ก็แก้
  const [s] = pickSources([{ points: [{ id: 1, payload: { type: "book", book: "ก", text: "จิตหดหู", cite: "ค่ํา" } }] }], [1, 0, 0]);
  assert.deepEqual([s.text, s.cite], ["จิตหดหู่", "ค่ำ"]);
});

test("เสียง wav ของ Gemini TTS: เอาเฉพาะก้อน data ไม่เอาก้อน C2PA ท้ายไฟล์ (เสียงช็อต)", async () => {
  const { wavPcm } = await import("../src/paxa.mjs");
  const chunk = (id, body) => Buffer.concat([Buffer.from(id, "latin1"), Buffer.from(new Uint32Array([body.length]).buffer), body]);
  const pcm = Buffer.from([1, 0, 2, 0, 3, 0]);
  const fmt = chunk("fmt ", Buffer.alloc(16));
  const body = Buffer.concat([Buffer.from("WAVE"), fmt, chunk("data", pcm), chunk("C2PA", Buffer.alloc(9, 0x7f))]);
  const wav = Buffer.concat([Buffer.from("RIFF"), Buffer.from(new Uint32Array([body.length]).buffer), body]);
  assert.deepEqual([...wavPcm(wav)], [...pcm]);
  assert.deepEqual([...wavPcm(pcm)], [...pcm]); // pcm ล้วน (รุ่นเก่า) คืนตามเดิม
});

test("คำอ่านตามภาษา: คำอังกฤษในตารางแทนเฉพาะข้อความอังกฤษ ทั้งคำ ไม่สนตัวพิมพ์", async () => {
  const { sayWords, setPronounce } = await import("../src/pronounce.mjs");
  setPronounce({ "Paṭiccasamuppāda": "pa-tich-cha-sa-mup-paa-da", Buddha: "bud-dah", ปฏิจจสมุปบาท: "ปะ-ติ-จะ-สะ-หมุ-ปะ-บาท" });
  assert.equal(sayWords("What is paṭiccasamuppāda? The Buddha, not Buddhism."), "What is patichchasamuppaada? The buddah, not Buddhism.");
  assert.equal(sayWords("Paṭiccasamuppāda"), "patichchasamuppaada"); // ā แบบแยกเครื่องหมาย (NFD) ก็จับได้
  assert.equal(sayWords("หลักปฏิจจสมุปบาทอธิบาย"), "หลักปะติจะสะหมุปะบาท อธิบาย");
  setPronounce({});
});

test("ข้อความบนจอ: คำอ่านที่ Gemini พูดตามเปลี่ยนกลับเป็นตัวสะกดจริง คำอ่านสั้นไม่แตะ", async () => {
  const { makeUnsay } = await import("../public/unsay.js");
  const unsay = makeUnsay({ ปฏิจจสมุปบาท: "ปะ-ติ-จะ-สะ-หมุ-ปะ-บาท", กรรม: "กำ", Nibbāna: "nib-baa-na" });
  assert.equal(unsay("หลักปะติจะ สะหมุปะบาท กำลังพูดถึงกรรม"), "หลักปฏิจจสมุปบาท กำลังพูดถึงกรรม");
  assert.equal(unsay("Nibbaana is peace"), "Nibbāna is peace");
  assert.equal(makeUnsay({})("เดิม"), "เดิม");
});

test("ElevenLabs อ่าน ต้นหน ด้วยตัวสะกด ต้นฮ๋น (เจ้าของฟังแล้ว 5 ธ.ค.) ส่วน Paxa ยังได้ ต้นหน", async () => {
  const { createEleven } = await import("../src/paxa.mjs");
  const { elevenSay } = await import("../src/pronounce.mjs");
  assert.equal(elevenSay("ต้นหน กับต้นกล ต้นหนาว ต้นหนุน"), "ต้นฮ๋น กับต้นกล ต้นหนาว ต้นหนุน");
  let sent = null;
  const fakeFetch = async (_url, opts) => {
    sent = JSON.parse(opts.body).text;
    return { ok: true, arrayBuffer: async () => new ArrayBuffer(4) };
  };
  await createEleven("k", fakeFetch)("ต้นหน กับต้นกล", "v");
  assert.equal(sent, "ต้นฮ๋น กับต้นกล");
  assert.doesNotMatch(keepSpaces("ต้นหน กับต้นกล"), /ฮ๋น/); // Paxa ไม่เปลี่ยน
});
