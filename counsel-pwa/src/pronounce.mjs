// คำอ่านเฉพาะ (ศัพท์บาลี/ธรรมะ) ที่เสียงอ่านผิด ที่เดียวใช้ทุกที่:
//   เสียง Paxa/ElevenLabs: แทนคำในข้อความก่อนสังเคราะห์ (sayable ใน paxa.mjs)
//   เสียง Gemini (เว็บ และ NOVA บน PC ผ่าน /config.json): เปลี่ยนตัวสะกดในข้อความที่ส่งให้ Gemini อ่าน
//   (ทดสอบแล้ว บอกคำอ่านใน system prompt Gemini พูดคำอธิบายคำอ่านออกมาด้วย "อนิยต อ่านว่า อะ-นิ-ยะ-ตะ")
// เพิ่มคำใหม่ที่นี่ แล้ว deploy: คำ -> คำอ่านแยกพยางค์ด้วยขีด
export const PRONOUNCE = {
  อนิยต: "อะ-นิ-ยะ-ตะ", // เจ้าของแก้ 25 พ.ย. 2569: "อนิยตโพธิสัตว์ อ่านว่า อะ นิ ยะ ตะ โพธิสัตว์"
  นิยต: "นิ-ยะ-ตะ", // คู่กัน (นิยตโพธิสัตว์) อ่านแบบเดียวกัน
};

// คำอ่านที่ใช้จริง = PRONOUNCE + ตาราง "คำอ่านสำหรับเสียง" ใน n8n (startPronounceSync) ตารางชนะเมื่อคำซ้ำ
// เพิ่มคำใหม่ที่ตารางใน n8n ได้เลย ไม่ต้อง deploy (แอปดึงทุกชั่วโมง)
let words = { ...PRONOUNCE };
let pattern = buildPattern(words);

// คำยาวก่อน: "อนิยต" ต้องแทนก่อน "นิยต" ที่อยู่ข้างใน
function buildPattern(map) {
  const keys = Object.keys(map)
    .sort((a, b) => b.length - a.length)
    .map((w) => w.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  return keys.length ? new RegExp(keys.join("|"), "g") : null;
}

// คำอ่านชุดที่ใช้อยู่ (ส่งให้ NOVA บน PC ทาง /config.json)
export const pronounceWords = () => words;

export function setPronounce(extra) {
  const clean = {};
  for (const [w, r] of Object.entries(extra || {})) {
    if (typeof r === "string" && w.trim() && r.trim()) clean[w.trim()] = r.trim();
  }
  words = { ...PRONOUNCE, ...clean };
  pattern = buildPattern(words);
  return Object.keys(words).length;
}

// แทนเฉพาะเมื่อคำนั้นอยู่ครบทั้งคำ (ขอบคำตรงกับที่ตัวตัดคำภาษาไทยตัด) ไม่แทนกลางคำยาว:
// ถ้ามี กรรม -> กำ คำว่า "กรรมการ" ต้องไม่กลายเป็น "กำการ"
const segmenter = new Intl.Segmenter("th", { granularity: "word" });
function wordEdges(text) {
  const edges = new Set([0, text.length]);
  for (const s of segmenter.segment(text)) edges.add(s.index).add(s.index + s.segment.length);
  return edges;
}

// คำยาวตั้งแต่ LONG_WORD ตัวอักษรแทนได้เลยไม่ต้องตรงขอบคำ: ตัวตัดคำไม่รู้จักศัพท์บาลียาว ๆ แล้วตัดผิดที่
// (30 พ.ย. 2569 "หลักปฏิจจสมุปบาทอธิบาย" ถูกตัดเป็น ปฏิ|จจ|สมุ|ปบา|ทอ|ธิ|บาย จึงไม่ถูกแทน) คำยาวแบบนี้ไม่บังเอิญซ่อนในคำอื่น
// คำสั้น (กรรม ธรรม ฌาน) ยังต้องตรงขอบคำ ไม่ให้ "กรรมการ" กลายเป็น "กำการ"
const LONG_WORD = 6;

// ข้อความสำหรับเครื่องสังเคราะห์เสียง: ใช้คำอ่านติดกันไม่มีขีด ("อะนิยะตะโพธิสัตว์")
export const sayWords = (text) => {
  const t = String(text);
  if (!pattern) return t;
  let edges = null;
  return t.replace(pattern, (w, at) => {
    if (w.length >= LONG_WORD) return words[w].replace(/-/g, "");
    edges ??= wordEdges(t);
    return edges.has(at) && edges.has(at + w.length) ? words[w].replace(/-/g, "") : w;
  });
};

// ดึงตารางคำอ่านจาก n8n ตอนเริ่มและทุกชั่วโมง ดึงไม่ได้ใช้ชุดเดิมต่อ (เสียงไม่หยุด) -> promise ของรอบแรก
// syncPronounceNow(): ดึงทันทีหลังเพิ่มคำในตาราง (POST /api/pronounce/reload) ไม่ต้องรีสตาร์ตเซิร์ฟเวอร์
// (29 พ.ย. 2569 รีสตาร์ตเพื่อโหลดคำใหม่ระหว่างเจ้าของใช้ NOVA: ถามแล้วเงียบ เพราะค้นคำสอนและเสียงล้มพร้อมกัน)
let loadNow = async () => Object.keys(words).length;
export const syncPronounceNow = () => loadNow();
export function startPronounceSync(url, fetchFn = fetch, everyMs = 3_600_000) {
  const load = async () => {
    try {
      const res = await fetchFn(url, { signal: AbortSignal.timeout(10_000) });
      if (!res.ok) throw new Error(`HTTP ${res.status}`);
      const count = setPronounce((await res.json()).words);
      console.log(`pronounce: ${count} คำ`);
      return count;
    } catch (e) {
      console.error("pronounce sync failed:", e.message);
      return Object.keys(words).length;
    }
  };
  loadNow = load;
  setInterval(load, everyMs).unref();
  return load();
}

// คำที่คลังคำสอนสะกดผิดมาจากต้นฉบับ (สแกน/พิมพ์ผิด): แก้ตอนค้นเจอ (pickSources ใน teachings.mjs)
// Haiku จึงเห็นคำที่ถูก ทั้งเว็บ NOVA และ LINE เพิ่มคำใหม่ที่นี่ แล้ว deploy
const SPELLING = [
  [/หดหู(?![่-๋])/g, "หดหู่"], // เจ้าของแก้ 28 พ.ย. 2569 (หนังสือ "สัจจะชีวิต ภาค 2" พิมพ์ "จิตหดหู") เสียงอ่านเป็น หด-หู
  [/ํา/g, "ำ"], // นิคหิต+สระอา (ทําวัตร ค่ํา) -> สระอำ ตัวเดียว (ข้อความจากการแปลง PDF)
];
export const fixSpelling = (text) => SPELLING.reduce((t, [re, to]) => t.replace(re, to), String(text));

