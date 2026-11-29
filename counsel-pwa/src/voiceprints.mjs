// ยืนยันและแยกผู้พูดของ NOVA บนเว็บ (หลักเดียวกับ speaker_check.py ของ NOVA บน PC)
// ลายเสียงทำโดยบริการ voiceprint (โฟลเดอร์ voiceprint/, เครือข่าย docker "voice") ที่นี่เก็บชื่อ -> ลายเสียง และเทียบ
// เจ้าของสั่ง 30 พ.ย. 2569 "ทำทั้งหมดที่ยังไม่มี" และ "แยกแต่ละบุคคลด้วย": จำได้หลายคน คนละชื่อ เสียงที่ไม่รู้จักไม่ส่งให้ Gemini
// ลายเสียงของเว็บแยกจาก PC (ไมค์มือถือกับไมค์ PC ให้เสียงต่างกัน)

import { readFile, writeFile, mkdir } from "node:fs/promises";
import { dirname } from "node:path";

export const THRESHOLD = 0.4; // เท่ากับ PC: เสียงเดียวกัน 0.36-0.77 ต่างเสียง 0.10-0.25 (บริการบน VPS: 0.61-0.65 / 0.13-0.20)
export const MIN_ENROLL_S = 4;
export const CHECK_BYTES = Math.round(1.2 * 16000) * 2; // ต้นประโยค 1.2 วินาทีก่อนตัดสิน
export const MIN_BYTES = Math.round(0.4 * 16000) * 2; // สั้นกว่านี้ = เสียงรบกวน

export const safeName = (name) =>
  String(name || "")
    .replace(/[\\/:*?"<>|\u0000-\u001f]+/g, " ")
    .trim()
    .slice(0, 40);

const dot = (a, b) => a.reduce((s, v, i) => s + v * b[i], 0);

// url = บริการ voiceprint, file = ไฟล์ JSON {ชื่อ: [512 ค่า]}
export function createVoiceprints({ url, file, fetchFn = fetch }) {
  let prints = null;
  const load = async () => {
    if (prints) return prints;
    try {
      prints = JSON.parse(await readFile(file, "utf8"));
    } catch {
      prints = {};
    }
    return prints;
  };
  const embed = async (pcm, mode) => {
    const res = await fetchFn(`${url}/embed?mode=${mode}`, {
      method: "POST",
      headers: { "content-type": "application/octet-stream" },
      body: pcm,
      signal: AbortSignal.timeout(10000),
    });
    if (!res.ok) throw new Error(`voiceprint HTTP ${res.status}`);
    return res.json();
  };
  return {
    async names() {
      return Object.keys(await load());
    },
    // -> { seconds, saved, people }
    async enroll(name, pcm) {
      const clean = safeName(name);
      if (!clean) throw new Error("ไม่มีชื่อ");
      const { embedding, voiced_seconds: seconds } = await embed(pcm, "enroll");
      const all = await load();
      if (seconds < MIN_ENROLL_S || !embedding.length) return { seconds, saved: false, people: Object.keys(all) };
      all[clean] = embedding;
      await mkdir(dirname(file), { recursive: true });
      await writeFile(file, JSON.stringify(all));
      return { seconds, saved: true, people: Object.keys(all) };
    },
    async remove(name) {
      const all = await load();
      delete all[safeName(name)];
      await writeFile(file, JSON.stringify(all));
      return Object.keys(all);
    },
    // -> { ok, score, name } ยังไม่ได้จำใคร = ผ่าน
    async check(pcm) {
      const all = await load();
      const entries = Object.entries(all);
      if (!entries.length) return { ok: true, score: 1, name: "" };
      const { embedding } = await embed(pcm, "check");
      let best = { score: -2, name: "" };
      for (const [n, p] of entries) {
        const s = dot(embedding, p);
        if (s > best.score) best = { score: s, name: n };
      }
      return { ok: best.score >= THRESHOLD, ...best };
    },
  };
}

// ประตูต่อประโยค (หลักเดียวกับ SpeakerGate ใน speaker_check.py) หน้าเว็บบอกเริ่ม/จบประโยคเอง (utterance_start/end)
// ต้นประโยคเก็บไว้ CHECK_BYTES -> check -> คนที่จำไว้ = send() ที่เก็บไว้แล้วส่งต่อสด + onAccept(ชื่อ)
// ไม่รู้จัก = ทิ้งจนจบประโยค นอกประโยค (เสียงกันหลุดช่วงเงียบ) ส่งผ่าน
export function createSpeakerGate({ check, send, onAccept = () => {}, log = console.log }) {
  let state = "idle";
  let pending = [];
  let size = 0;
  let gen = 0;
  let started = false;
  let ended = false;

  const verify = async (pcm, myGen) => {
    let result;
    try {
      result = await check(pcm);
    } catch (e) {
      log(`voice check failed: ${e.message}`); // ตรวจไม่ได้: ไม่ขวางคนพูด
      result = { ok: true, score: 0, name: "" };
    }
    log(`voice ${result.score.toFixed(2)} (${result.name || "-"}) -> ${result.ok ? "accepted" : "unknown voice, ignored"}`);
    if (myGen !== gen) return;
    const held = pending;
    pending = [];
    size = 0;
    state = ended ? "idle" : result.ok ? "open" : "rejected";
    if (result.ok) {
      onAccept(result.name);
      held.forEach(send);
    }
  };

  const startCheck = () => {
    started = true;
    return verify(Buffer.concat(pending.map((b64) => Buffer.from(b64, "base64"))), gen);
  };

  return {
    get state() {
      return state;
    },
    start() {
      state = "checking";
      pending = [];
      size = 0;
      gen++;
      started = false;
      ended = false;
    },
    feed(b64) {
      if (state === "idle") return send(b64);
      if (state === "open") return send(b64);
      if (state === "rejected") return;
      pending.push(b64);
      size += Math.floor((b64.length * 3) / 4);
      if (!started && size >= CHECK_BYTES) return startCheck();
    },
    end() {
      if (state === "checking") {
        ended = true;
        if (!started && size >= MIN_BYTES) return startCheck();
        if (!started) {
          state = "idle";
          pending = [];
          size = 0;
        }
        return;
      }
      state = "idle";
    },
  };
}
