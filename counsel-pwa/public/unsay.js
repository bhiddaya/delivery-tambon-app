// คำตอบบนจอเป็นตัวสะกดจริง ไม่ใช่คำอ่าน: เสียง Gemini อ่านข้อความที่เปลี่ยนคำเป็นตัวสะกดตามเสียงแล้ว
// (pronounce.mjs: อนิยต -> อะนิยะตะ) คำถอดเสียงจึงขึ้นคำอ่าน ฟังก์ชันนี้เปลี่ยนกลับเป็นคำเดิม
// words = คำอ่านชุดเดียวกับเสียง (/config.json pronounce) เปลี่ยนกลับเฉพาะคำอ่านหลายพยางค์ที่ยาวพอ:
// "กำ" ของ กรรม ชนคำทั่วไป (กำลัง) จึงไม่เปลี่ยนกลับ  คำถอดเสียงอาจมีช่องว่างแทรกกลางคำ ("ปะติ จะสะ") ก็จับได้
export function makeUnsay(words) {
  const back = new Map();
  const ambiguous = new Set();
  for (const [word, reading] of Object.entries(words || {})) {
    if (typeof reading !== "string" || !reading.includes("-")) continue;
    const original = word.normalize("NFC");
    const said = reading.normalize("NFC").replace(/[-\s]/g, "").toLowerCase();
    if (said.length < 5 || said === original.toLowerCase()) continue;
    if (back.has(said) && back.get(said) !== original) ambiguous.add(said);
    back.set(said, original);
  }
  for (const key of ambiguous) back.delete(key);
  if (!back.size) return (text) => String(text);
  const esc = (ch) => ch.replace(/[.*+?^${}()|[\]\\]/g, "\\$&");
  const keys = [...back.keys()].sort((a, b) => b.length - a.length);
  const re = new RegExp(keys.map((k) => [...k].map(esc).join("\\s*")).join("|"), "giu");
  const latin = /\p{Script=Latin}/u;
  const letter = /[\p{L}\p{M}\p{N}_]/u;
  return (text) => String(text).normalize("NFC").replace(re, (m, at, t) => {
    const key = m.replace(/\s+/g, "").toLowerCase();
    if (latin.test(key) && (letter.test(t[at - 1] || "") || letter.test(t[at + m.length] || ""))) return m;
    return back.get(key) ?? m;
  });
}
