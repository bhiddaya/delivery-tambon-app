// ค่าตั้งต้นของ counsel-pwa อ่านจาก environment ได้ทั้งหมด
import { readFile } from "node:fs/promises";

// เสียงที่เลือกได้ใน Gemini Live (ชื่อจาก prebuilt voices)
// ค่าเริ่มต้นเป็นเสียงผู้หญิง ตรวจเสียงจริงบนเครื่องก่อนใช้งาน
export const VOICES = {
  female: ["Kore", "Aoede", "Leda", "Zephyr"],
  male: ["Puck", "Charon", "Fenrir"],
};

// รหัสรายคน: ไฟล์ JSON { "รหัส": "ชื่อ" } อ่านใหม่ทุกครั้งที่มีคนเข้า เพิ่ม/ลบในไฟล์แล้วมีผลทันที ไม่ต้อง restart
// คืนชื่อเจ้าของรหัส หรือ null ถ้าไม่มีรหัสนี้ / ไฟล์อ่านไม่ได้
export async function findPerson(file, token) {
  if (typeof token !== "string" || !token) return null;
  try {
    const codes = JSON.parse(await readFile(file, "utf8"));
    return Object.hasOwn(codes, token) ? String(codes[token]) : null;
  } catch {
    return null;
  }
}

export function loadConfig(env = process.env) {
  const voice = env.LIVE_VOICE || "Kore";
  const allowed = [...VOICES.female, ...VOICES.male];
  return {
    port: Number(env.PORT || 8080),
    geminiApiKey: env.GEMINI_API_KEY || "",
    // คีย์แผนเสียเงิน: ใช้เมื่อคีย์ฟรีข้างบนติดโควตา (gemini-keys.mjs) ไม่ใส่ = ใช้แต่คีย์ฟรี
    geminiApiKeyPaid: env.GEMINI_API_KEY_PAID || "",
    // ตรวจชื่อโมเดลกับหน้า deprecations ของ Google ก่อนใช้งานจริง
    liveModel: env.LIVE_MODEL || "gemini-2.5-flash-native-audio-preview-12-2025",
    voice: allowed.includes(voice) ? voice : "Kore",
    // โทเค็นเชิญสำหรับทดสอบ ยังไม่ใช่การล็อกอินด้วย LINE
    inviteToken: env.INVITE_TOKEN || "",
    // รหัสเจ้าของ: เข้าหน้า NOVA (/nova) ได้ และใช้โหมดอื่นได้ด้วย
    ownerToken: env.OWNER_TOKEN || "",
    // กุญแจของ n8n (LINE OA บวรไทย) เรียก /api/line/answer
    lineToken: env.LINE_API_TOKEN || "",
    codesFile: env.CODES_FILE || "access/codes.json",
    dailyLimitPerToken: Number(env.DAILY_LIMIT || 30),
    // ผู้เยี่ยมชม (ไม่ใส่รหัส เช่น ลูกค้าที่กดจากริชเมนู LINE): จำนวนครั้งต่อวัน ต่อเครื่อง / ต่อ IP / รวมทุกคน และนาทีต่อครั้ง
    guestPerDevice: Number(env.GUEST_PER_DEVICE || 10),
    guestPerIp: Number(env.GUEST_PER_IP || 40),
    guestPerDay: Number(env.GUEST_PER_DAY || 300),
    guestMinutes: Number(env.GUEST_MINUTES || 15),
    // ค้นคำสอน: ครบทั้งสี่ค่าจึงเปิดเครื่องมือค้น
    cfAccountId: env.CF_ACCOUNT_ID || "",
    cfApiToken: env.CF_API_TOKEN || "",
    qdrantUrl: (env.QDRANT_URL || "http://qdrant:6333").replace(/\/$/, ""),
    qdrantReadKey: env.QDRANT_READ_KEY || "",
    // โหมดถามธรรมะ: Haiku เรียบเรียงคำตอบ (ใส่ OPENROUTER_API_KEY หรือ LLM_BRIDGE_URL + LLM_BRIDGE_SECRET)
    composeModel: env.COMPOSE_MODEL || "anthropic/claude-haiku-5.5",
    openrouterKey: env.OPENROUTER_API_KEY || "",
    llmBridgeUrl: env.LLM_BRIDGE_URL || "",
    llmBridgeSecret: env.LLM_BRIDGE_SECRET || "",
    // เสียง Paxa Labs ให้เลือก (ไม่ใส่ = มีแต่เสียง Gemini)
    paxaApiKey: env.PAXA_API_KEY || "",
    // คีย์เสียเงิน (ไม่ใส่ก็ได้): ใช้เมื่อเครดิตของคีย์ฟรีหมด ทั้ง Paxa และ ElevenLabs (กติกาเจ้าของ 1 ธ.ค. 2569)
    paxaApiKeyPaid: env.PAXA_API_KEY_PAID || "",
    // iApp (หูและปากภาษาไทย) ใช้ในหน้า /lab
    iappApiKey: env.IAPP_API_KEY || "",
    elevenApiKey: env.ELEVENLABS_API_KEY || "",
    elevenApiKeyPaid: env.ELEVENLABS_API_KEY_PAID || "",
    sonioxApiKey: env.SONIOX_API_KEY || "", // หูและปากโหมดธรรมะ (ทดลอง รหัสเจ้าของ, soniox.mjs) ไม่มี = ระบบเดิม
    // ตารางคำอ่าน "คำอ่านสำหรับเสียง" ใน n8n (workflow rDVjIL66VJ4ywXRe) ตั้งเป็นค่าว่างเพื่อปิด
    pronounceUrl: env.PRONOUNCE_URL ?? "http://n8n:5678/webhook/pronounce-words",
    // ข้อความที่ใช้ตอบเมื่อพบสัญญาณวิกฤต
    crisisMessage:
      "ถ้าคุณกำลังคิดทำร้ายตัวเองหรือไม่อยากอยู่ต่อ กรุณาโทร 1323 สายด่วนสุขภาพจิต หรือ 1669 ถ้าเป็นเหตุฉุกเฉินตอนนี้",
    // ผู้ใช้เลือกภาษาอื่นที่ไม่ใช่ไทย
    crisisMessageEn:
      "If you are thinking about hurting yourself or do not want to go on, please call 1323 (Thailand mental health hotline) now, or 1669 if this is an emergency.",
  };
}
