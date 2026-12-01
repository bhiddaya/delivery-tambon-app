// เมนูท่องเที่ยว SUPER VOICE ในแชท LINE (แบบ: docs/superpowers/specs/2026-12-01-tourist-voice-richmenu-design.md)
// ฟังก์ชันล้วน ทดสอบที่ counsel-pwa/test/tourist-menu.test.mjs แล้ววางในโหนด Code ของ sub-workflow "บวรไทย LINE – เมนูท่องเที่ยว"
// (ตัดคำว่า export ออกตอนวาง) และ isTouristEvent วางเป็นเงื่อนไขของโหนด "เมนูท่องเที่ยว?" ใน router l2E6ad3OTi9zsyMT
export const VOICE_LINK = "https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1&openExternalBrowser=1";
export const FOOD_LIFF = "https://liff.line.me/2011443365-RD1UinVM/liff";
const TOURIST_POSTBACK = /^(search=ask|menu=(all|world|thai))$/;
const ASK = /^ค้นหา\s+(\S[\s\S]*)$/; // "ค้นหา ร้านข้าวซอย..." (ไม่ใช่ปุ่ม ค้นหาสถานที่ ที่ไม่มีช่องว่าง)

function firstEvent(envelope) {
  return (((envelope || {}).body || {}).events || [])[0] || {};
}

// เงื่อนไขโหนด "เมนูท่องเที่ยว?" ใน router: จริง = ส่งเข้า sub-workflow นี้ ไม่ผ่านบริการเดิม
export function isTouristEvent(envelope) {
  const ev = firstEvent(envelope);
  if (ev.type === "postback") return TOURIST_POSTBACK.test(String((ev.postback || {}).data || ""));
  return ev.type === "message" && ASK.test(String((ev.message || {}).text || "").trim());
}

const say = (label, text) => ({ type: "message", label, text });
const post = (label, data) => ({ type: "postback", label, data, displayText: label });
const GROUPS = [
  ["🧳 เที่ยว", [post("ค้นหาทั่วไทย", "search=ask"), say("ที่เที่ยว/ร้านใกล้ฉัน", "ค้นหาสถานที่"), say("ตั๋วเดินทาง", "จองตั๋วเดินทาง"),
    say("แปลภาษา", "แปล"), say("อัตราแลกเปลี่ยน", "อัตราแลกเปลี่ยน")]],
  ["🏘️ ชุมชน", [{ type: "uri", label: "สั่งอาหาร", uri: FOOD_LIFF }, say("เรียกรถ", "เรียกรถ/ส่งคน"), say("จ้างรถการเกษตร", "จ้างรถการเกษตร"),
    say("แจ้งเรื่อง", "แจ้งเรื่อง"), say("ติดตามเรื่อง", "ติดตามเรื่อง")]],
  ["🤝 ปรึกษา", [post("ที่ปรึกษากฎหมาย", "legal=iapp"), say("ปรึกษาปัญหาชีวิต", "ปรึกษาปัญหาชีวิต"), say("ธรรมะ (พุทธยาน)", "เรียนพุทธยาน")]],
  ["📋 สมัครและอื่น ๆ", [say("สมัครใช้งาน", "สมัครใช้งาน"), say("สมัครงาน", "สมัครงาน"), say("จ่ายบิล", "จ่ายบิล"), say("จ่ายภาษี", "จ่ายภาษี"),
    say("เทียบราคา", "เทียบราคา"), say("คลิปสั้น", "คลิปสั้น"), say("ทำ ebook", "ทำ ebook"), post("English menu · 英文菜单", "menu=world")]],
];

export function allServicesFlex() {
  return {
    type: "flex",
    altText: "บริการทั้งหมดของบวรไทย",
    contents: {
      type: "carousel",
      contents: GROUPS.map(([title, actions]) => ({
        type: "bubble",
        size: "kilo",
        body: { type: "box", layout: "vertical", contents: [{ type: "text", text: title, weight: "bold", size: "lg", color: "#0d522d" }] },
        footer: { type: "box", layout: "vertical", spacing: "sm",
          contents: actions.map((action) => ({ type: "button", style: "primary", color: "#0d522d", height: "sm", action })) },
      })),
    },
  };
}

function searchPrompt() {
  return {
    type: "text",
    text: "🔎 ค้นหาทั่วไทย\nถามเรื่องที่เที่ยว ร้าน ที่พัก การเดินทาง อากาศ หรือข่าว ได้ทั้งพิมพ์และพูด\nพิมพ์ \"ค้นหา\" นำหน้า เช่น\nค้นหา ร้านข้าวซอยแถวนิมมาน\nค้นหา พรุ่งนี้ฝนตกที่ภูเก็ตไหม",
    quickReply: { items: [{ type: "action", action: { type: "uri", label: "กดพูดบนเว็บ", uri: VOICE_LINK } }] },
  };
}

// worldId = id ของเมนูต่างชาติ (ใส่หลังสร้างเมนู) ว่าง = ยังไม่เปิด
export function pickAction(envelope, worldId = "") {
  const ev = firstEvent(envelope);
  const base = { userId: String((ev.source || {}).userId || ""), replyToken: ev.replyToken || "", voice: !!ev.nlVoice };
  const data = ev.type === "postback" ? String((ev.postback || {}).data || "") : "";
  const asked = ev.type === "message" ? String((ev.message || {}).text || "").trim().match(ASK) : null;
  if (asked) return { action: "answer", question: asked[1].trim(), ...base, voice: !!(ev.message || {}).voice };
  if (data === "search=ask") {
    const q = String(ev.nlText || "").trim();
    return q ? { action: "answer", question: q, ...base } : { action: "reply", ...base, messages: [searchPrompt()] };
  }
  if (data === "menu=all") return { action: "reply", ...base, messages: [allServicesFlex()] };
  if (data === "menu=world") {
    if (!worldId) return { action: "none", ...base };
    return { action: "world", worldId, ...base, messages: [{ type: "text", text: "English menu is on. 已切换为英文菜单。\nกลับเมนูไทย: กดแถบ ภาษาไทย ด้านล่างเมนู" }] };
  }
  if (data === "menu=thai") return { action: "thai", ...base };
  if (base.userId && (ev.type === "follow" || ev.type === "message")) return { action: "langcheck", ...base };
  return { action: "none", ...base };
}

// คำตอบจาก POST /api/line/thailand -> ข้อมูลสำหรับตัวช่วย "ตอบพร้อมเสียง" (DRujoPqgXs4e7E72) ไม่มีคำตอบ = ขอโทษพร้อมลิงก์ ไม่เงียบ
export function answerMessages(resp, pick) {
  const text = String((resp || {}).text || "").trim() || `ตอนนี้ค้นหาไม่ได้ชั่วคราว ลองใหม่อีกครั้ง หรือกดพูดถามได้ที่ ${VOICE_LINK}`;
  return { replyToken: pick.replyToken, voice: !!pick.voice, messages: [{ type: "text", text: text.slice(0, 4900) }], speakText: text.slice(0, 500) };
}

// แจกเมนูตามภาษา LINE: เคยบันทึกแล้ว (เลือกเองหรือระบบเลือก) ไม่เปลี่ยน, ไม่ใช่ภาษาไทย = เมนูต่างชาติ, ไม่รู้ภาษา = เมนูไทย
export function menuForProfile({ saved, lang, worldId }) {
  if (saved || !worldId) return null;
  const l = String(lang || "").toLowerCase();
  return l && !l.startsWith("th") ? "world" : "thai";
}
