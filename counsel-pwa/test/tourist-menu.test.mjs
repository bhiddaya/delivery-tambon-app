import { test } from "node:test";
import assert from "node:assert/strict";
import { isTouristEvent, pickAction, allServicesFlex, answerMessages, menuForProfile, VOICE_LINK, FOOD_LIFF } from "../../n8n/line-operations/tourist-menu.mjs";

const env = (ev) => ({ body: { events: [{ replyToken: "rt", source: { type: "user", userId: "U1" }, ...ev }] } });
const postback = (data, extra = {}) => env({ type: "postback", postback: { data }, ...extra });
const message = (text, extra = {}) => env({ type: "message", message: { type: "text", text }, ...extra });

// ข้อความที่ router เดิมรู้จัก (เตรียมเลือกบริการจากภาษาพูด MENU และปุ่มเดิม) ปุ่มในรายการทุกบริการต้องส่งคำเหล่านี้
const ROUTER_TEXTS = new Set(["ค้นหาสถานที่", "จองตั๋วเดินทาง", "แปล", "อัตราแลกเปลี่ยน", "เรียกรถ/ส่งคน", "จ้างรถการเกษตร", "แจ้งเรื่อง", "ติดตามเรื่อง",
  "ปรึกษาปัญหาชีวิต", "เรียนพุทธยาน", "สมัครใช้งาน", "สมัครงาน", "จ่ายบิล", "จ่ายภาษี", "เทียบราคา", "คลิปสั้น", "ทำ ebook"]);

test("router hook catches only the new postbacks and 'ค้นหา <question>'", () => {
  for (const d of ["search=ask", "menu=all", "menu=world", "menu=thai"]) assert.equal(isTouristEvent(postback(d)), true, d);
  assert.equal(isTouristEvent(message("ค้นหา ร้านข้าวซอยแถวนิมมาน")), true);
  for (const e of [postback("legal=iapp"), postback("menu=more"), message("ค้นหาสถานที่"), message("ค้นหา"), message("สวัสดี"), env({ type: "follow" })]) {
    assert.equal(isTouristEvent(e), false, JSON.stringify(e.body.events[0]));
  }
});

test("search: question from speech or 'ค้นหา ...' is answered, a bare tap gets the prompt", () => {
  assert.deepEqual(pickAction(postback("search=ask", { nlText: "ร้านข้าวซอยแถวนิมมาน", nlVoice: true })),
    { action: "answer", question: "ร้านข้าวซอยแถวนิมมาน", userId: "U1", replyToken: "rt", voice: true });
  assert.equal(pickAction(message("ค้นหา  อากาศภูเก็ตพรุ่งนี้")).question, "อากาศภูเก็ตพรุ่งนี้");
  const prompt = pickAction(postback("search=ask"));
  assert.equal(prompt.action, "reply");
  assert.match(prompt.messages[0].text, /ค้นหาทั่วไทย/);
  assert.match(prompt.messages[0].text, /ค้นหา ร้านข้าวซอยแถวนิมมาน/); // บอกวิธีพิมพ์ให้ครั้งถัดไปเข้าค้นหาตรง
  assert.equal(prompt.messages[0].quickReply.items[0].action.uri, VOICE_LINK);
});

test("menu actions: all services, world needs the menu id, thai, and auto language check", () => {
  assert.equal(pickAction(postback("menu=all")).messages[0].type, "flex");
  assert.deepEqual(pickAction(postback("menu=world"), "richmenu-w").action, "world");
  assert.equal(pickAction(postback("menu=world"), "richmenu-w").worldId, "richmenu-w");
  assert.equal(pickAction(postback("menu=world"), "").action, "none"); // ยังไม่สร้างเมนูต่างชาติ: ไม่ทำอะไร
  assert.equal(pickAction(postback("menu=thai")).action, "thai");
  assert.equal(pickAction(env({ type: "follow" })).action, "langcheck");
  assert.equal(pickAction(message("สวัสดี")).action, "langcheck");
});

test("carousel buttons match router texts and the food app", () => {
  const flex = allServicesFlex();
  assert.equal(flex.contents.type, "carousel");
  const actions = flex.contents.contents.flatMap((b) => b.footer.contents.map((c) => c.action));
  for (const a of actions) {
    if (a.type === "message") assert.ok(ROUTER_TEXTS.has(a.text), a.text);
    else if (a.type === "uri") assert.equal(a.uri, FOOD_LIFF);
    else assert.ok(["search=ask", "legal=iapp", "menu=world"].includes(a.data), a.data);
    assert.ok(a.label.length <= 40, a.label);
  }
  assert.ok(actions.some((a) => a.data === "menu=world"));
});

test("answer message: text with a voice link, fallback still replies", () => {
  const pick = { replyToken: "rt", voice: true };
  const ok = answerMessages({ text: "ข้าวซอยนิมมาน ซอย 7", fallback: false }, pick);
  assert.equal(ok.replyToken, "rt");
  assert.equal(ok.voice, true);
  assert.equal(ok.messages[0].text, "ข้าวซอยนิมมาน ซอย 7");
  assert.equal(ok.speakText, "ข้าวซอยนิมมาน ซอย 7");
  const broken = answerMessages({}, pick); // VPS ล่ม: ยังตอบ ไม่เงียบ
  assert.match(broken.messages[0].text, /ค้นหาไม่ได้ชั่วคราว/);
  assert.ok(broken.messages[0].text.includes(VOICE_LINK));
});

test("manual choice wins over the phone language", () => {
  assert.equal(menuForProfile({ saved: { menu: "thai", source: "manual" }, lang: "zh-CN", worldId: "w" }), null);
  assert.equal(menuForProfile({ saved: null, lang: "zh-CN", worldId: "w" }), "world");
  assert.equal(menuForProfile({ saved: null, lang: "th", worldId: "w" }), "thai");
  assert.equal(menuForProfile({ saved: null, lang: "", worldId: "w" }), "thai"); // ไม่รู้ภาษา = เมนูไทยเดิม
  assert.equal(menuForProfile({ saved: null, lang: "en", worldId: "" }), null); // ยังไม่เปิดเมนูต่างชาติ
});
