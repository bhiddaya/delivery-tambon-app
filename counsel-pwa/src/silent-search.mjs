// โหมดค้นหาและ NOVA: ค้น Google ในตัวของ Gemini Live คืนผลว่างแบบสุ่ม แล้ว Gemini จบเทิร์นโดยไม่พูดอะไร
// (วัด 4 ธ.ค. 2569: เกิดทุกระดับความยาว ทั้งคีย์ฟรีและคีย์เสียเงิน ราวครึ่งหนึ่งของคำถาม ผู้ใช้ได้แต่ความเงียบ)
// ค้นแล้วเงียบ = ค้นเองด้วย Gemini แบบข้อความ (ask) แล้วส่งผลให้ Gemini อ่าน ครั้งเดียวต่อคำถาม
import { isQuestion } from "./followups.mjs";

const noUrls = (text) => String(text || "").replace(/https?:\/\/\S+/g, "").trim();
export const foundNote = (question, text) =>
  `(ข้อความจากระบบ ไม่ใช่ผู้ใช้: ผลค้นสำหรับคำถามล่าสุดของผู้ใช้ "${question}"\n${noUrls(text)}\n` +
  "ตอบผู้ใช้ตอนนี้จากผลค้นนี้ ตามกติกาความยาวและภาษาเดิม ไม่ต้องค้นซ้ำ)";
export const noneNote = (question) =>
  `(ข้อความจากระบบ ไม่ใช่ผู้ใช้: การค้นเมื่อครู่ไม่ได้ผล ตอบคำถามล่าสุดของผู้ใช้ "${question}" จากความรู้ที่มีตอนนี้เลย ` +
  "แล้วบอกสั้น ๆ ว่าข้อมูลอาจไม่ใช่ล่าสุด ไม่ต้องค้นซ้ำ)";

// ห่อ callbacks ของ session: ต้องมี onSearched (provider เรียกเมื่อ Gemini ค้น Google) ด้วย
// คืน typed(text): ข้อความที่พิมพ์ไม่มีคำถอดเสียงกลับมา เซิร์ฟเวอร์จึงบอกคำถามเอง
// ponytail: นับเทิร์นจาก turnComplete ถ้าผู้ใช้ถามใหม่ระหว่างรอผลค้น ผลของคำถามเก่าอาจตามมาทีหลัง
export function rescueSilentSearch(callbacks, { ask, sendText, onSearching = () => {}, log = () => {} }) {
  const fresh = () => ({ question: "", searched: false, spoke: false, rescued: false });
  let turn = fresh();
  const tap = (name, fn) => {
    const orig = callbacks[name];
    callbacks[name] = (...args) => {
      fn(...args);
      return orig?.(...args);
    };
  };
  tap("onUserText", (text) => (turn.question += text));
  tap("onAudio", () => (turn.spoke = true));
  tap("onBotText", () => (turn.spoke = true));
  tap("onInterrupted", () => (turn.spoke = true)); // ผู้ใช้พูดแทรก: ไม่ต้องกู้
  tap("onSearched", () => (turn.searched = true));
  tap("onTurnComplete", () => {
    const { question, searched, spoke, rescued } = turn;
    turn = fresh();
    const q = question.trim().slice(0, 500);
    if (!searched || spoke || rescued || !isQuestion(q)) return;
    turn.rescued = true; // เทิร์นที่ตอบผลค้นนี้ ถ้าเงียบอีกก็ไม่กู้ซ้ำ
    onSearching();
    Promise.resolve()
      .then(() => ask(q))
      .then(
        (found) => {
          log(`search rescue: ${q.slice(0, 80)} -> ${found?.fallback ? "none" : String(found?.text || "").length}`);
          sendText(found?.fallback || !found?.text ? noneNote(q) : foundNote(q, found.text));
        },
        (e) => {
          log(`search rescue failed: ${e.message}`);
          sendText(noneNote(q));
        },
      );
  });
  return { typed: (text) => (turn.question = String(text || "")) };
}
