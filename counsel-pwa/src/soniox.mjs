// Soniox เป็นหูและปากของโหมดธรรมะ (ทดลอง 4 ธ.ค. 2569 เฉพาะรหัสเจ้าของ)
// หู: ฟังสดทาง WebSocket หน้าเว็บบอกพูดจบ (utterance_end) -> finalize -> โทเค็น <fin> = ได้คำถามครบ
// ปาก: อ่านทาง WebSocket ได้เสียงแรกใน ~0.7 วินาที สร้างเร็วกว่าเวลาจริง (วัด 4 ธ.ค.: เสียง 30.5 วินาที สร้าง 25.5 วินาที)
// (แบบ REST ต้องรอทั้งไฟล์ ~10 วินาทีต่อเสียง 12 วินาที จึงไม่ใช้)
import WebSocket from "ws";
import { splitForSpeech } from "./paxa.mjs";
import { fixSpelling } from "./pronounce.mjs";

const STT_URL = "wss://stt-rt.soniox.com/transcribe-websocket";
const TTS_URL = "wss://tts-rt.soniox.com/tts-websocket";
const auth = (apiKey) => ({ headers: { Authorization: `Bearer ${apiKey}` } });
const opened = (ws) =>
  new Promise((ok, fail) => {
    ws.once("open", ok);
    ws.once("error", fail);
  });

// คืน { feed(base64 pcm 16 kHz), finish(), close() } เมื่อต่อสำเร็จ; ต่อไม่ได้ = reject
export async function createSonioxEar({ apiKey, lang = null, terms = [], onText, onError = () => {}, WebSocketImpl = WebSocket, keepaliveMs = 10_000 }) {
  const ws = new WebSocketImpl(STT_URL, auth(apiKey));
  await opened(ws);
  const put = (data) => ws.readyState === 1 && ws.send(data);
  put(JSON.stringify({
    model: "stt-rt-v6",
    audio_format: "pcm_s16le",
    sample_rate: 16000,
    num_channels: 1,
    language_hints: [lang || "th"],
    ...(terms.length ? { context: { terms } } : {}),
  }));
  let words = "";
  let done = false;
  const stop = (why) => {
    if (done) return;
    done = true;
    clearInterval(tick);
    if (why) onError(why);
  };
  // หน้าเว็บส่งเสียงเฉพาะตอนพูด: เงียบเกิน 20 วินาที Soniox ตัดสาย จึงส่ง keepalive เป็นระยะ
  const tick = setInterval(() => put(JSON.stringify({ type: "keepalive" })), keepaliveMs);
  ws.on("message", (raw) => {
    let d;
    try {
      d = JSON.parse(String(raw));
    } catch {
      return;
    }
    if (d.error_code) return stop(d.error_message || d.error_type || `Soniox ${d.error_code}`);
    for (const t of d.tokens || []) {
      if (!t.is_final) continue;
      if (t.text === "<fin>") {
        const text = words.trim();
        words = "";
        if (text) onText(fixSpelling(text)); // Soniox ส่ง "ดําริ" (นิคหิต+สระอา) ทดสอบ 5 ธ.ค.: แก้เป็นสระอำตัวเดียวก่อนแสดงและส่งต่อ
      } else if (!/^<\w+>$/.test(t.text)) words += t.text;
    }
  });
  ws.on("close", () => stop("Soniox ปิดการฟัง"));
  ws.on("error", (e) => stop(e.message));
  return {
    feed: (b64) => put(Buffer.from(b64, "base64")),
    finish: () => put(JSON.stringify({ type: "finalize" })),
    close: () => {
      stop(null);
      ws.close();
    },
  };
}

// หู Soniox ของ NOVA บน PC (/api/stt): เสียงหนึ่งประโยค pcm 16 kHz -> ข้อความ (เจ้าของสั่ง 5 ธ.ค. 2569 "เพิ่ม หู soniox ใน nova pc")
// ส่งเสียงทั้งหมด แล้ว finalize รอข้อความชุดแรก
// ponytail: ประโยคที่ไม่มีเสียงพูด Soniox ไม่ส่งข้อความ จึงรอจนครบ waitMs แล้วคืน "" (เสียงที่ PC ตัดมาเป็นช่วงที่พูดอยู่แล้ว)
export async function sonioxTranscribe({ apiKey, pcm, lang = null, terms = [], WebSocketImpl = WebSocket, waitMs = 6_000 }) {
  let ear = null;
  try {
    return await new Promise((resolve, reject) => {
      const timer = setTimeout(() => resolve(""), waitMs);
      const done = (fn) => (v) => (clearTimeout(timer), fn(v));
      createSonioxEar({ apiKey, lang, terms, WebSocketImpl, onText: done(resolve), onError: done((why) => reject(new Error(why))) }).then((e) => {
        ear = e;
        for (let at = 0; at < pcm.length; at += 64_000) e.feed(pcm.subarray(at, at + 64_000).toString("base64"));
        e.finish();
      }, done(reject));
    });
  } finally {
    ear?.close();
  }
}

// อ่านข้อความเป็นเสียง pcm_s16le 24 kHz ส่งทีละชิ้นให้ onAudio(Buffer) ระหว่างที่ยังสร้างอยู่
// Soniox สร้างได้ไม่เกิน 2 นาทีต่อ stream: ข้อความยาวแบ่งเป็นหลาย stream ทีละอันบนการเชื่อมต่อเดียว
export async function sonioxSpeak({ apiKey, text, voice, lang = "th", onAudio, WebSocketImpl = WebSocket, maxChars = 900 }) {
  const ws = new WebSocketImpl(TTS_URL, auth(apiKey));
  await opened(ws);
  let carry = Buffer.alloc(0); // ชิ้นเสียงความยาวคี่: เก็บไบต์ท้ายไว้ต่อชิ้นถัดไป ตัวอย่างเสียงไม่ขาดครึ่ง
  const stream = (part, id) =>
    new Promise((ok, fail) => {
      let error = null;
      const onMessage = (raw) => {
        const d = JSON.parse(String(raw));
        if (d.stream_id !== id) return;
        if (d.error_code) error = d.error_message || d.error_type || `Soniox ${d.error_code}`;
        if (d.audio) {
          const buf = Buffer.concat([carry, Buffer.from(d.audio, "base64")]);
          const even = buf.length - (buf.length % 2);
          carry = buf.subarray(even);
          if (even) onAudio(buf.subarray(0, even));
        }
        if (d.terminated) finish(error && new Error(error));
      };
      const onClose = () => finish(new Error("Soniox ปิดการอ่านกลางคัน"));
      const finish = (e) => {
        ws.off("message", onMessage);
        ws.off("close", onClose);
        e ? fail(e) : ok();
      };
      ws.on("message", onMessage);
      ws.on("close", onClose);
      ws.send(JSON.stringify({ model: "tts-rt-v2", language: lang, voice, audio_format: "pcm_s16le", sample_rate: 24000, stream_id: id }));
      ws.send(JSON.stringify({ text: part, text_end: true, stream_id: id }));
    });
  try {
    for (const [i, part] of splitForSpeech(text, maxChars, maxChars).entries()) await stream(part, `s${i}`);
  } finally {
    ws.close();
  }
}

// เสียงที่สุ่มใช้ (เจ้าของสั่ง "สุ่มเสียง ญ 5 ช 5") เลือกจากเสียงนุ่ม ช้า สำเนียงเอเชียใน tts-rt-v2
// เจ้าของฟังแล้ว (4 ธ.ค.): ชายผ่านทั้ง 5, หญิงผ่านแค่ Yuki "ยังไม่ต้องหาเสียงเพิ่ม"
export const SONIOX_VOICES = {
  female: ["Yuki"],
  male: ["Bayu", "Wahyu", "Minjun", "Kenji", "Haoran"],
};
const ALL = [...SONIOX_VOICES.female, ...SONIOX_VOICES.male];
export const pickSonioxVoice = (rand = Math.random) => ALL[Math.min(ALL.length - 1, Math.floor(rand() * ALL.length))];
export const sonioxGender = (name) =>
  SONIOX_VOICES.female.includes(name) ? "female" : SONIOX_VOICES.male.includes(name) ? "male" : null;
// เมนูเสียงบนหน้าเว็บ (เจ้าของสั่ง "เพิ่มในเมนู" 4 ธ.ค.): ค่า "sx:<ชื่อ>" และ "sx:random" = สุ่ม
export const SONIOX_MENU = Object.fromEntries([
  ["sx:random", "Soniox สุ่มเสียง"],
  ...SONIOX_VOICES.female.map((n) => [`sx:${n}`, `Soniox ${n} (หญิง)`]),
  ...SONIOX_VOICES.male.map((n) => [`sx:${n}`, `Soniox ${n} (ชาย)`]),
]);
// ค่าจากเมนู -> ชื่อเสียง; สุ่ม/เสียงของระบบอื่น/ค่าแปลก = สุ่ม
export const sonioxVoiceFrom = (value, rand) => {
  const name = String(value ?? "").replace(/^sx:/, "");
  return sonioxGender(name) ? name : pickSonioxVoice(rand);
};

// คำถามต่อเนื่อง ("ขยายความข้อที่ 2") ค้นคลังตรง ๆ ได้หนังสือผิดเรื่อง (วัด 4 ธ.ค.): ให้ Haiku เขียนเป็นคำถามที่เข้าใจได้เองก่อนค้น
// chat = createChat() ของ compose.mjs; ไม่มีบทสนทนาก่อนหน้า/ไม่มี chat/เรียกไม่สำเร็จ = ใช้คำถามเดิม
export async function standaloneQuestion(question, history, chat) {
  if (!history.length || !chat) return question;
  try {
    const json = await chat({
      max_tokens: 150,
      timeout: 8000,
      messages: [{
        role: "user",
        content: `${withHistory(question, history)}\n\nเขียนคำถามล่าสุดใหม่เป็นคำถามเดียวที่เข้าใจได้เองโดยไม่ต้องอ่านบทสนทนาก่อนหน้า ใช้ภาษาเดียวกับคำถาม ตอบเฉพาะคำถามบรรทัดเดียว`,
      }],
    });
    return String(json.choices[0].message.content).trim().split("\n")[0].trim() || question;
  } catch {
    return question;
  }
}

// ไม่มี Gemini Live คอยจำบทสนทนา: ใส่ 2 รอบล่าสุดไว้หน้าคำถาม ให้ Haiku ตอบคำถามต่อเนื่อง ("ขยายความหน่อย") ได้
export function withHistory(question, history) {
  const last = history.slice(-2);
  if (!last.length) return question;
  return [...last.map((h) => `ผู้ใช้ถามก่อนหน้า: ${h.q}\nตอบไปว่า: ${h.a}`), `คำถามล่าสุด: ${question}`].join("\n\n");
}
