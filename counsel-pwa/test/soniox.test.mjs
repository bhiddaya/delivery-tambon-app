import { test } from "node:test";
import assert from "node:assert/strict";
import { EventEmitter } from "node:events";
import { createSonioxEar, sonioxSpeak, sonioxTranscribe, SONIOX_VOICES, SONIOX_MENU, pickSonioxVoice, sonioxGender, sonioxVoiceFrom, withHistory, standaloneQuestion } from "../src/soniox.mjs";

// WebSocket ปลอม: จำ header ที่ส่งมาและทุกเฟรมที่ส่งออก
class FakeWS extends EventEmitter {
  constructor(url, opts) {
    super();
    Object.assign(this, { url, opts, sent: [], readyState: 0 });
    FakeWS.last = this;
    setImmediate(() => ((this.readyState = 1), this.emit("open")));
  }
  send(d) {
    this.sent.push(d);
    if (FakeWS.onSend) FakeWS.onSend(this, d);
  }
  close() {
    if (this.readyState === 3) return;
    this.readyState = 3;
    this.emit("close");
  }
  reply(obj) {
    this.emit("message", Buffer.from(JSON.stringify(obj)), false);
  }
}
const json = (frames) => frames.filter((f) => typeof f === "string").map((f) => JSON.parse(f));
const ear = (opts = {}) => {
  const got = { texts: [], errors: [] };
  return createSonioxEar({ apiKey: "k", WebSocketImpl: FakeWS, onText: (t) => got.texts.push(t), onError: (e) => got.errors.push(e), ...opts }).then((e) => ({ e, got, ws: FakeWS.last }));
};

test("ear sends auth header and config first", async () => {
  const { e, ws } = await ear({ terms: ["ญาณ"] });
  assert.equal(ws.url, "wss://stt-rt.soniox.com/transcribe-websocket");
  assert.equal(ws.opts.headers.Authorization, "Bearer k");
  assert.deepEqual(JSON.parse(ws.sent[0]), {
    model: "stt-rt-v6", audio_format: "pcm_s16le", sample_rate: 16000, num_channels: 1, language_hints: ["th"], context: { terms: ["ญาณ"] },
  });
  e.close();
  const en = await ear({ lang: "en" });
  assert.deepEqual(JSON.parse(en.ws.sent[0]).language_hints, ["en"]);
  en.e.close();
});

test("feed sends binary, finish sends finalize, <fin> delivers the final words once", async () => {
  const { e, got, ws } = await ear();
  e.feed("AAA=");
  assert.ok(Buffer.isBuffer(ws.sent[1]));
  e.finish();
  assert.deepEqual(JSON.parse(ws.sent[2]), { type: "finalize" });
  ws.reply({ tokens: [{ text: "สวัส", is_final: true }, { text: "ดี", is_final: false }] });
  ws.reply({ tokens: [{ text: "ดี", is_final: true }, { text: "<fin>", is_final: true }] });
  assert.deepEqual(got.texts, ["สวัสดี"]);
  ws.reply({ tokens: [{ text: "<fin>", is_final: true }] }); // เสียงรบกวนล้วน: ไม่มีคำ ไม่เรียก
  assert.deepEqual(got.texts, ["สวัสดี"]);
  e.close();
  assert.deepEqual(got.errors, []); // ปิดเองไม่ใช่ข้อผิดพลาด
});

test("error frame or unexpected close reports one error", async () => {
  const a = await ear();
  a.ws.reply({ error_code: 402, error_type: "payment_required", error_message: "no credit", tokens: [] });
  a.ws.close();
  assert.deepEqual(a.got.errors, ["no credit"]);
  const b = await ear();
  b.ws.close();
  assert.equal(b.got.errors.length, 1);
});

test("keepalive is sent while connected and stops after close", async () => {
  const { e, ws } = await ear({ keepaliveMs: 20 });
  await new Promise((r) => setTimeout(r, 60));
  assert.ok(json(ws.sent).some((f) => f.type === "keepalive"));
  e.close();
  const n = ws.sent.length;
  await new Promise((r) => setTimeout(r, 50));
  assert.equal(ws.sent.length, n);
});

test("speak streams audio in order and resolves after every part ends", async () => {
  FakeWS.onSend = (ws, d) => {
    const m = JSON.parse(d);
    if (!m.text_end) return;
    setImmediate(() => {
      ws.reply({ audio: Buffer.from([1, 2, 3]).toString("base64"), audio_end: false, stream_id: m.stream_id }); // คี่: เก็บไบต์ท้ายไว้ต่อชิ้นถัดไป
      ws.reply({ audio: Buffer.from([4]).toString("base64"), audio_end: true, stream_id: m.stream_id });
      ws.reply({ terminated: true, stream_id: m.stream_id });
    });
  };
  const chunks = [];
  await sonioxSpeak({ apiKey: "k", text: "ก ".repeat(30), voice: "Bayu", lang: "th", maxChars: 20, onAudio: (b) => chunks.push([...b]), WebSocketImpl: FakeWS });
  const ws = FakeWS.last;
  FakeWS.onSend = null;
  assert.equal(ws.url, "wss://tts-rt.soniox.com/tts-websocket");
  assert.equal(ws.opts.headers.Authorization, "Bearer k");
  const frames = json(ws.sent);
  assert.deepEqual(frames[0], { model: "tts-rt-v2", language: "th", voice: "Bayu", audio_format: "pcm_s16le", sample_rate: 24000, stream_id: "s0" });
  const texts = frames.filter((f) => "text" in f);
  assert.ok(texts.length >= 2, "long text goes in several streams");
  assert.equal(texts.map((f) => f.text).join(""), "ก ".repeat(30));
  assert.ok(chunks.every((c) => c.length % 2 === 0));
  assert.deepEqual(chunks.slice(0, 2), [[1, 2], [3, 4]]);
  assert.equal(ws.readyState, 3);
});

test("speak rejects on a stream error", async () => {
  FakeWS.onSend = (ws, d) => {
    const m = JSON.parse(d);
    if (m.text_end) setImmediate(() => (ws.reply({ stream_id: m.stream_id, error_code: 402, error_message: "no credit" }), ws.reply({ terminated: true, stream_id: m.stream_id })));
  };
  await assert.rejects(sonioxSpeak({ apiKey: "k", text: "สวัสดี", voice: "Linh", onAudio: () => {}, WebSocketImpl: FakeWS }), /no credit/);
  FakeWS.onSend = null;
});

test("voices: owner-approved list, random pick and gender", () => {
  assert.deepEqual(SONIOX_VOICES.female, ["Yuki"]);
  assert.equal(SONIOX_VOICES.male.length, 5);
  assert.equal(pickSonioxVoice(() => 0), "Yuki");
  assert.equal(pickSonioxVoice(() => 0.99), SONIOX_VOICES.male[4]);
  assert.equal(sonioxGender(SONIOX_VOICES.male[2]), "male");
  assert.equal(sonioxGender("Yuki"), "female");
  assert.equal(sonioxGender("Nobody"), null);
});

test("menu lists random + every voice; menu value picks that voice or random", () => {
  const ids = Object.keys(SONIOX_MENU);
  assert.equal(ids[0], "sx:random");
  assert.equal(ids.length, 1 + SONIOX_VOICES.female.length + SONIOX_VOICES.male.length);
  assert.equal(SONIOX_MENU["sx:Yuki"], "Soniox Yuki (หญิง)");
  assert.equal(sonioxVoiceFrom("sx:Kenji"), "Kenji");
  assert.equal(sonioxVoiceFrom("sx:random", () => 0), "Yuki");
  assert.equal(sonioxVoiceFrom("Charon", () => 0.99), SONIOX_VOICES.male[4]);
  assert.equal(sonioxVoiceFrom(undefined, () => 0), "Yuki");
});

test("withHistory keeps the last 2 turns before the new question", () => {
  assert.equal(withHistory("ศีลคืออะไร", []), "ศีลคืออะไร");
  const h = [{ q: "q1", a: "a1" }, { q: "q2", a: "a2" }, { q: "q3", a: "a3" }];
  const s = withHistory("ขยายความหน่อย", h);
  assert.doesNotMatch(s, /q1|a1/);
  assert.match(s, /q2[\s\S]*a2[\s\S]*q3[\s\S]*a3/);
  assert.ok(s.endsWith("คำถามล่าสุด: ขยายความหน่อย"));
});

test("standaloneQuestion rewrites a follow-up for search, falls back to the question", async () => {
  const sent = [];
  const chat = async ({ messages }) => (sent.push(messages), { choices: [{ message: { content: "สติปัฏฐาน 4 ข้อที่ 2 เวทนานุปัสสนา คืออะไร\nบรรทัดเกิน" } }] });
  const h = [{ q: "สติปัฏฐาน 4 คืออะไร", a: "กาย เวทนา จิต ธรรม" }];
  assert.equal(await standaloneQuestion("ขยายความข้อที่ 2", h, chat), "สติปัฏฐาน 4 ข้อที่ 2 เวทนานุปัสสนา คืออะไร");
  assert.match(JSON.stringify(sent[0]), /สติปัฏฐาน 4 คืออะไร[\s\S]*ขยายความข้อที่ 2/);
  assert.equal(await standaloneQuestion("ศีลคืออะไร", [], chat), "ศีลคืออะไร");
  assert.equal(sent.length, 1); // ไม่มีบทสนทนาก่อนหน้า: ไม่เรียก
  assert.equal(await standaloneQuestion("ขยายความ", h, async () => { throw new Error("down"); }), "ขยายความ");
  assert.equal(await standaloneQuestion("ขยายความ", h, null), "ขยายความ");
});

test("sonioxTranscribe: ส่งเสียงทั้งประโยค finalize แล้วคืนข้อความ (หู Soniox ของ NOVA PC)", async () => {
  FakeWS.onSend = (ws, d) => {
    if (typeof d === "string" && JSON.parse(d).type === "finalize") ws.reply({ tokens: [{ text: "สัมมา", is_final: true }, { text: "สังกัปปะ", is_final: true }, { text: "ดําริ", is_final: true }, { text: "<fin>", is_final: true }] });
  };
  try {
    const text = await sonioxTranscribe({ apiKey: "k", pcm: Buffer.alloc(150_000), terms: ["สังกัปปะ"], WebSocketImpl: FakeWS });
    assert.equal(text, "สัมมาสังกัปปะดำริ"); // สระอำสองตัวจาก Soniox -> ตัวเดียว
    const ws = FakeWS.last;
    assert.equal(ws.sent.filter((f) => Buffer.isBuffer(f)).reduce((n, f) => n + f.length, 0), 150_000); // เสียงครบ แบ่งส่งเป็นชิ้น
    assert.equal(ws.readyState, 3); // ปิดการเชื่อมต่อเมื่อได้ข้อความ
    // ไม่มีเสียงพูด: ไม่มีข้อความกลับ -> "" เมื่อครบเวลา
    FakeWS.onSend = null;
    assert.equal(await sonioxTranscribe({ apiKey: "k", pcm: Buffer.alloc(10), WebSocketImpl: FakeWS, waitMs: 20 }), "");
  } finally {
    FakeWS.onSend = null;
  }
});
