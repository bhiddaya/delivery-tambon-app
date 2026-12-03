// คำถามต่อเนื่อง 3 ข้อเหนือช่องพิมพ์ (แบบเดียวกับ NOVA บน PC): Gemini แบบข้อความ คีย์ฟรีก่อน หมดแล้วจึงใช้คีย์เสียเงิน
// ภาษา = ภาษาหน้าจอที่หน้าเว็บส่งมา (หูถอดเสียงสั้นเป็นภาษาอื่นได้ จึงไม่ยึดภาษาของคำถาม)
import { withKeys } from "./gemini-keys.mjs";
import { LANGS } from "./compose.mjs";

const GEMINI = "https://generativelanguage.googleapis.com/v1beta/models";
const TOPIC = {
  search: "places, travel, food, prices, weather and everyday life in Thailand",
  counsel: "the user's life problem, gently, one step further",
  dhamma: "studying the Buddha's teachings, the next step in learning",
  nova: "the same topic, one step further",
};

// เสียงสั้น/หัวเราะที่หูถอดมา (ครับ, はい, [laughs]) ไม่ใช่คำถาม: ไม่ตั้งคำถามต่อ
export const isQuestion = (text) => (String(text || "").replace(/\[[^\]]*\]/g, "").match(/[\p{L}\p{N}]/gu) || []).length >= 6;

export function parseFollowups(text) {
  const match = String(text || "").match(/\[[\s\S]*\]/);
  let items;
  try {
    items = JSON.parse(match?.[0] || "");
  } catch {
    return [];
  }
  const out = [];
  for (const item of Array.isArray(items) ? items : []) {
    const q = typeof item === "string" ? item.trim() : "";
    if (q && q.length <= 70 && !out.includes(q)) out.push(q);
  }
  return out.length >= 2 ? out.slice(0, 3) : [];
}

export function createFollowups({ keys, fetchFn = fetch, models = ["gemini-3.1-flash-lite", "gemini-3.5-flash"] }) {
  const once = (model, system, question) =>
    withKeys(keys, async (key) => {
      const res = await fetchFn(`${GEMINI}/${model}:generateContent`, {
        method: "POST",
        headers: { "x-goog-api-key": key, "content-type": "application/json" },
        body: JSON.stringify({
          systemInstruction: { parts: [{ text: system }] },
          contents: [{ role: "user", parts: [{ text: question }] }],
          generationConfig: { responseMimeType: "application/json" },
        }),
        signal: AbortSignal.timeout(15_000),
      });
      const body = await res.json().catch(() => ({}));
      if (!res.ok) throw new Error(`Gemini ${model} HTTP ${res.status}: ${String(body.error?.message || "").slice(0, 100)}`);
      return (body.candidates?.[0]?.content?.parts || []).map((p) => p.text || "").join("");
    });
  return async function suggest(question, { mode, lang }) {
    const q = String(question || "").trim().slice(0, 500);
    if (!isQuestion(q) || !TOPIC[mode]) return [];
    const language = (LANGS[lang] || LANGS.th)[2];
    const system =
      `Suggest 3 short follow-up questions the user might ask next after this question, about ${TOPIC[mode]}. ` +
      `Write them as the user would ask, in ${language}. Reply only with a JSON array of 3 strings, each under 40 characters.`;
    for (const model of models) {
      try {
        const items = parseFollowups(await once(model, system, q));
        if (items.length) return items;
      } catch (e) {
        console.error("followups:", e.message);
      }
    }
    return [];
  };
}
