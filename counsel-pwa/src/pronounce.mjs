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
let lower = {}; // คำตัวพิมพ์เล็ก -> คำอ่าน (buildPattern เติม)
let words = { ...PRONOUNCE };
let pattern = buildPattern(words);

// คำยาวก่อน: "อนิยต" ต้องแทนก่อน "นิยต" ที่อยู่ข้างใน
// คำของภาษาอื่นใส่ในตารางได้ด้วยตัวอักษรของภาษานั้น ("Paṭiccasamuppāda" -> คำอ่านสำหรับเสียงอังกฤษ)
// คำไทยอยู่แต่ในข้อความไทย คำอังกฤษอยู่แต่ในข้อความอังกฤษ จึงได้คำอ่านตามภาษาที่พูดเอง ตัวพิมพ์เล็ก/ใหญ่ถือเป็นคำเดียวกัน
function buildPattern(map) {
  lower = Object.fromEntries(Object.entries(map).map(([w, r]) => [w.normalize("NFC").toLowerCase(), r]));
  const keys = Object.keys(lower)
    .sort((a, b) => b.length - a.length)
    .map((w) => w.replace(/[.*+?^${}()|[\]\\]/g, "\\$&"));
  return keys.length ? new RegExp(keys.join("|"), "giu") : null;
}
const THAI = /[฀-๿]/;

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

// คำไทยยาวตั้งแต่ LONG_WORD ตัวอักษรแทนได้เลยไม่ต้องตรงขอบคำ: ตัวตัดคำไม่รู้จักศัพท์บาลียาว ๆ แล้วตัดผิดที่
// (30 พ.ย. 2569 "หลักปฏิจจสมุปบาทอธิบาย" ถูกตัดเป็น ปฏิ|จจ|สมุ|ปบา|ทอ|ธิ|บาย จึงไม่ถูกแทน) คำยาวแบบนี้ไม่บังเอิญซ่อนในคำอื่น
// คำสั้น (กรรม ธรรม ฌาน) และคำภาษาอื่น (มีช่องว่างคั่นคำ: "Buddha" ไม่แทนใน "Buddhism") ยังต้องตรงขอบคำ
const LONG_WORD = 6;

// ข้อความสำหรับเครื่องสังเคราะห์เสียง: ใช้คำอ่านติดกันไม่มีขีด ("อะนิยะตะโพธิสัตว์")
export const sayWords = (text) => {
  const t = String(text).normalize("NFC");
  if (!pattern) return t;
  let edges = null;
  return t.replace(pattern, (w, at) => {
    const said = lower[w.toLowerCase()].replace(/-/g, "");
    // คำยาวติดคำถัดไป เสียงอ่านพยางค์ข้ามคำ (5 ธ.ค. 2569 "พระไตรปิฎกระบุ" อ่าน กระ ติดกัน): เว้นวรรคคั่นเมื่อคำถัดไปขึ้นต้นด้วยพยัญชนะ/สระหน้า
    const gap = /[ก-ฮเ-ไ]/.test(t[at + w.length] || "") ? " " : "";
    if (w.length >= LONG_WORD && THAI.test(w)) return said + gap;
    edges ??= wordEdges(t);
    if (!(edges.has(at) && edges.has(at + w.length))) return w;
    // คำสั้นเว้นวรรคเฉพาะคำที่คำอ่านเหมือนตัวสะกด (ใส่ในตารางเพื่อคั่นคำอย่างเดียว เช่น ต้นหน 5 ธ.ค.) คำสั้นอื่นคงเดิม ไม่ให้เสียงหยุดถี่
    return said === w ? said + gap : said;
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

// คำที่สะกดผิด: แก้ทั้งตอนค้นเจอ (pickSources ใน teachings.mjs: ต้นฉบับสแกน/พิมพ์ผิด)
// และคำตอบของ Haiku ก่อนแสดงและอ่าน (finishAnswer ใน compose.mjs) เพิ่มคำใหม่ที่นี่ แล้ว deploy
const SPELLING = [
  [/หดหู(?![่-๋])/g, "หดหู่"], // เจ้าของแก้ 28 พ.ย. 2569 (หนังสือ "สัจจะชีวิต ภาค 2" พิมพ์ "จิตหดหู") เสียงอ่านเป็น หด-หู
  [/ํา/g, "ำ"], // นิคหิต+สระอา (ทําวัตร ค่ํา) -> สระอำ ตัวเดียว (ข้อความจากการแปลง PDF)
  [/เจตโสอ?ภินิโรปนา/g, "เจตโส อภินิโรปนา"], // เจ้าของแจ้ง 5 ธ.ค. 2569: Haiku เขียน "เจตโสภินิโรปนา" (ขาด อ) ต้นฉบับแยกสองคำ
];
export const fixSpelling = (text) => SPELLING.reduce((t, [re, to]) => t.replace(re, to), String(text));

// ตัวสะกดเฉพาะเสียง ElevenLabs (createEleven ใน paxa.mjs ใช้หลังตารางคำอ่าน): คำที่ ElevenLabs อ่านผิดแต่ Paxa อ่านถูก
// ใส่ในตารางไม่ได้เพราะตารางใช้กับทุกเสียง (5 ธ.ค. 2569 เจ้าของฟังแล้ว: ElevenLabs อ่าน "ต้นหน" เป็น ต้นหง "ต้นฮ๋น" ผ่าน
// แต่ Paxa อ่าน "ต้นฮ๋น" เป็น ต้นหัน) ไม่แทนเมื่อมีสระ/วรรณยุกต์ตามมา ("ต้นหนาว" คงเดิม)
const ELEVEN_SPELLING = [[/ต้นหน(?![ะ-ฺ็-๎])/g, "ต้นฮ๋น"]];
export const elevenSay = (text) => ELEVEN_SPELLING.reduce((t, [re, to]) => t.replace(re, to), String(text));

