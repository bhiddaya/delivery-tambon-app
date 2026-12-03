import { test } from "node:test";
import assert from "node:assert/strict";
import { TILES, SHEETS, IMG } from "../public/liff-services.js";

// คำสั่งที่ router LINE รู้จักแล้ว (โหนด 'เลือกบริการจากปุ่ม' และ tourist hook "ค้นหา ...")
const ROUTER_WORDS = ["สมัครใช้งาน", "คลิปสั้น", "เทียบราคา", "ค้นหาสถานที่", "จองตั๋วเดินทาง", "แปล", "จ่ายภาษี", "ที่ปรึกษากฎหมาย",
  "จ้างรถการเกษตร", "เรียกรถ/ส่งคน", "ปรึกษาปัญหาชีวิต", "ปลูกต้นไม้ตำบล", "ทำ ebook", "เรียนรู้ตามลำดับ", "เรียนพุทธยาน", "ส่งข้อความ"];
const ACTIONS = ["say", "go", "open", "close", "sheet", "soon"];

test("21 board buttons plus header and type bar, all inside the image", () => {
  assert.equal(TILES.length, 16 + 4 + 1 + 1 + 3); // 16 ช่องเล็ก 4 ช่องใหญ่ ปุ่มกดพูด แถบพิมพ์แทน หัวจอ 3
  for (const t of TILES) {
    assert.ok(t.label, "label");
    assert.equal(ACTIONS.filter((k) => k in t).length, 1, `${t.label} has one action`);
    assert.ok(t.x >= 0 && t.y >= 0 && t.x + t.w <= IMG.w && t.y + t.h <= IMG.h, `${t.label} inside image`);
  }
});

test("every chat command is one the LINE router already handles", () => {
  const said = [...TILES.map((t) => t.say), ...Object.values(SHEETS).flatMap((s) => (s.options || []).map(([, text]) => text))].filter(Boolean);
  for (const text of said) assert.ok(ROUTER_WORDS.includes(text), text);
  assert.equal(SHEETS.search.ask, "ค้นหา "); // tourist hook needs "ค้นหา <คำถาม>"
});

test("tiles with no backend show the picture, not a guessed command", () => {
  assert.deepEqual(TILES.filter((t) => t.soon).map((t) => t.label), ["งานของฉัน", "บัญชีของฉัน", "โหมดทำงาน"]);
  for (const t of TILES.filter((t) => t.sheet)) assert.ok(SHEETS[t.sheet], t.sheet);
});
