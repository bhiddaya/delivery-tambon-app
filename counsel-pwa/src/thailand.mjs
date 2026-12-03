// "ค้นหาทั่วไทย" ในแชท LINE (ปุ่มเมนูไทย และคำพูด/ข้อความที่ระบบภาษาธรรมชาติส่งมา): Gemini แบบข้อความ + Google Search
// n8n เรียก POST /api/line/thailand ไม่มีคำตอบเลย (โควตาหมดทุกรุ่น เน็ตล่ม) = ตอบขอโทษพร้อมลิงก์กดพูดบนเว็บ ไม่เงียบ
import { withKeys } from "./gemini-keys.mjs";
import { SEARCH_TEXT_PROMPT, todayTh } from "./prompts.mjs";

export const VOICE_LINK = "https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1&openExternalBrowser=1";
const FALLBACK = `ตอนนี้ค้นหาไม่ได้ชั่วคราว ลองใหม่อีกครั้ง หรือกดพูดถามได้ที่ ${VOICE_LINK}`;
const GEMINI = "https://generativelanguage.googleapis.com/v1beta/models";

export function createThailandAsk({ keys, fetchFn = fetch, models = ["gemini-3.8-flash", "gemini-3.7-flash", "gemini-3.5-flash", "gemini-3.1-flash-lite"] }) {
  const once = (model, question) =>
    withKeys(keys, async (key) => {
      const res = await fetchFn(`${GEMINI}/${model}:generateContent`, {
        method: "POST",
        headers: { "x-goog-api-key": key, "content-type": "application/json" },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: SEARCH_TEXT_PROMPT + todayTh() }] },
          contents: [{ role: "user", parts: [{ text: question }] }],
          tools: [{ google_search: {} }],
        }),
        signal: AbortSignal.timeout(40_000),
      });
      const body = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(`Gemini ${model} HTTP ${res.status}: ${String(body.error?.message || "").slice(0, 100)}`);
      const text = (body.candidates?.[0]?.content?.parts || []).map((p) => p.text || "").join("").replace(/\*+/g, "").trim();
      if (!text) throw new Error(`Gemini ${model} ไม่มีคำตอบ`);
      return text;
    });
  return {
    async ask(question) {
      const q = String(question || "").trim().slice(0, 1000);
      if (!q) throw new Error("ไม่มีคำถาม");
      for (const model of models) {
        try {
          return { text: await once(model, q), fallback: false };
        } catch (e) {
          console.error("thailand:", e.message); // รุ่นถัดไป (404 รุ่นปิด, 429 โควตา, เน็ต)
        }
      }
      return { text: FALLBACK, fallback: true };
    },
  };
}
