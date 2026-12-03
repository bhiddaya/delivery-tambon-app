// คำถามต่อเนื่อง 3 ข้อเหนือช่องพิมพ์ (แบบเดียวกับ NOVA บน PC): Gemini แบบข้อความ คีย์ฟรีก่อน หมดแล้วจึงใช้คีย์เสียเงิน
// ภาษา = ภาษาหน้าจอที่หน้าเว็บส่งมา (หูถอดเสียงสั้นเป็นภาษาอื่นได้ จึงไม่ยึดภาษาของคำถาม)
import { withKeys } from "./gemini-keys.mjs";
import { LANGS } from "./compose.mjs";

const GEMINI = "https://generativelanguage.googleapis.com/v1beta/models";
// บริบทของโหมดเท่านั้น ไม่ใช่หัวข้อ (เดิมเป็นหัวข้อ คำถามต่อเนื่องจึงหลุดไปเรื่องเที่ยว/ราคา เจ้าของแจ้ง 4 ธ.ค. 69)
const TOPIC = {
  search: "a search assistant for everyday life in Thailand",
  counsel: "gentle counselling about the user's life problem",
  dhamma: "studying the Buddha's teachings",
  nova: "a general assistant",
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
  return async function suggest(question, { mode, lang, answer = "", first = "" }) {
    const q = String(question || "").trim().slice(0, 500);
    if (!isQuestion(q) || !TOPIC[mode]) return [];
    const language = (LANGS[lang] || LANGS.th)[2];
    const start = String(first || "").trim().slice(0, 300);
    const said = String(answer || "").replace(/\s*\[[^\]]*\]/g, "").trim().slice(0, 1500);
    const chat = [
      start && start !== q ? `The conversation started with: ${start}` : "",
      `Question: ${q}`,
      said ? `Answer: ${said}` : "",
    ].filter(Boolean).join("\n");
    const system =
      `The user is talking to ${TOPIC[mode]}. Suggest 3 short follow-up questions the user would naturally ask next. ` +
      `Every one must stay on the exact subject of the question${start && start !== q ? " and of the question the conversation started with" : ""} ` +
      `(the same place, thing, person or problem) and go one step deeper, using what the answer said. ` +
      `Do not repeat the question, do not change the subject, no general questions. ` +
      `Write them as the user would ask, in ${language}. Reply only with a JSON array of 3 strings, each under 40 characters.`;
    for (const model of models) {
      try {
        const items = parseFollowups(await once(model, system, chat));
        if (items.length) return items;
      } catch (e) {
        console.error("followups:", e.message);
      }
    }
    return [];
  };
}
