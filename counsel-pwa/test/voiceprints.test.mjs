import { test } from "node:test";
import assert from "node:assert/strict";
import { mkdtemp, readFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { CHECK_BYTES, createSpeakerGate, createVoiceprints, safeName } from "../src/voiceprints.mjs";

const b64 = (bytes) => Buffer.alloc(bytes, 1).toString("base64");

test("ประตูผู้พูด: คนที่จำไว้ ส่งต้นประโยคที่เก็บไว้แล้วส่งต่อสด บอกชื่อ", async () => {
  const sent = [];
  const names = [];
  let done;
  const checked = new Promise((r) => (done = r));
  const gate = createSpeakerGate({
    check: async () => ({ ok: true, score: 0.6, name: "แม่" }),
    send: (x) => sent.push(x),
    onAccept: (n) => (names.push(n), done()),
    log: () => {},
  });
  gate.feed(b64(100)); // นอกประโยค (เสียงกันหลุด) ส่งผ่าน
  assert.equal(sent.length, 1);
  gate.start();
  gate.feed(b64(CHECK_BYTES / 2));
  assert.equal(sent.length, 1); // ยังเก็บไว้
  gate.feed(b64(CHECK_BYTES / 2));
  await checked;
  assert.deepEqual(names, ["แม่"]);
  assert.equal(sent.length, 3);
  assert.equal(gate.state, "open");
  gate.feed(b64(100));
  assert.equal(sent.length, 4);
  gate.end();
  assert.equal(gate.state, "idle");
});

test("ประตูผู้พูด: เสียงที่ไม่รู้จักทิ้งทั้งประโยค เสียงสั้นมากไม่ตรวจ", async () => {
  const sent = [];
  let calls = 0;
  const gate = createSpeakerGate({ check: async () => (calls++, { ok: false, score: 0.1, name: "แม่" }), send: (x) => sent.push(x), log: () => {} });
  gate.start();
  await gate.feed(b64(CHECK_BYTES));
  assert.equal(gate.state, "rejected");
  gate.feed(b64(500));
  gate.end();
  assert.equal(sent.length, 0);
  gate.start();
  gate.feed(b64(1000)); // 0.03 วินาที
  gate.end();
  assert.equal(calls, 1);
  assert.equal(gate.state, "idle");
});

test("ลายเสียง: จำหลายคน เทียบคนที่ตรงที่สุด ไม่ถึงเกณฑ์ = ไม่รู้จัก", async () => {
  const dir = await mkdtemp(join(tmpdir(), "vp-"));
  const vec = (i) => Array.from({ length: 4 }, (_, k) => (k === i ? 1 : 0));
  let next;
  const fetchFn = async (url) => ({ ok: true, json: async () => next(url) });
  const vp = createVoiceprints({ url: "http://vp", file: join(dir, "v.json"), fetchFn });
  next = () => ({ embedding: vec(0), voiced_seconds: 8 });
  assert.equal((await vp.enroll("แม่", Buffer.alloc(10))).saved, true);
  next = () => ({ embedding: vec(1), voiced_seconds: 9 });
  assert.deepEqual((await vp.enroll("ลูก", Buffer.alloc(10))).people, ["แม่", "ลูก"]);
  next = () => ({ embedding: vec(1), voiced_seconds: 2 });
  assert.equal((await vp.enroll("พ่อ", Buffer.alloc(10))).saved, false); // พูดน้อยเกิน
  next = () => ({ embedding: [0.1, 0.9, 0, 0] });
  assert.deepEqual(await vp.check(Buffer.alloc(10)), { ok: true, score: 0.9, name: "ลูก" });
  next = () => ({ embedding: [0, 0, 1, 0] });
  assert.equal((await vp.check(Buffer.alloc(10))).ok, false);
  assert.deepEqual(Object.keys(JSON.parse(await readFile(join(dir, "v.json"), "utf8"))), ["แม่", "ลูก"]);
  assert.equal(safeName(' แม่/ลูก:1 '), "แม่ ลูก 1");
});
