// เซิร์ฟเวอร์ counsel-pwa: เสิร์ฟหน้าเว็บ PWA และรับ WebSocket สำหรับเสียงสองทาง
// ขั้นแรกใช้โทเค็นเชิญ ยังไม่ผูกกับ LINE Login

import { createServer } from "node:http";
import { randomBytes } from "node:crypto";
import { appendFile, mkdir, readFile, writeFile } from "node:fs/promises";
import { dirname, extname, join, normalize } from "node:path";
import { fileURLToPath } from "node:url";
import { WebSocketServer } from "ws";
import { findPerson, loadConfig, VOICES } from "./config.mjs";
import { hasCrisisSignal } from "./safety.mjs";
import { createDailyLimiter } from "./ratelimit.mjs";
import { connectGeminiLive, createFakeProvider } from "./provider.mjs";
import { createTeachingCount, createTeachingSearch, formatSources } from "./teachings.mjs";
import {
  SPEAKER_RULE,
  createChat,
  createComposer,
  createQueryTranslator,
  finishAnswer,
  geminiLanguageRule,
  interpretPrompt,
  langOf,
  lengthOf,
} from "./compose.mjs";
import { LINE_PIECE_CHARS, lineMessages, linePlan, trimTagDumps } from "./line.mjs";
import { checkAttachment } from "./feedback.mjs";
import { createLab, LAB_LANGS, LAB_VOCAB, pcmToWav } from "./lab.mjs";
import {
  ELEVEN_PREFIX,
  PAXA_VOICES,
  speedOf,
  createChunker,
  createEleven,
  createPaxa,
  changeTempo,
  isMostlyThai,
  keepSpaces,
  pcmChunks,
  splitForSpeech,
  tidyThai,
  wavPcm,
} from "./paxa.mjs";
import { COUNSEL_RULES, NOVA_PROMPT, READERS, SEARCH_PROMPT, todayTh, voiceCounselPrompt } from "./prompts.mjs";
import { pronounceWords, sayWords, startPronounceSync, syncPronounceNow } from "./pronounce.mjs";
import { createKeyPicker, isOutOfCredits } from "./gemini-keys.mjs";
import { createFx } from "./fx.mjs";
import { createThailandAsk } from "./thailand.mjs";
import { createFollowups } from "./followups.mjs";
import { rescueSilentSearch } from "./silent-search.mjs";
import { createSonioxEar, SONIOX_MENU, sonioxGender, sonioxSpeak, sonioxTranscribe, sonioxVoiceFrom, standaloneQuestion, withHistory } from "./soniox.mjs";
import { MAX_FILE, READ_FILE_TOOL, READ_LINK_TOOL, createLinkReader, toContent } from "./links.mjs";
import { createSpeakerGate, createVoiceprints } from "./voiceprints.mjs";

// ใครเขียนคำตอบ:
//   ถามธรรมะ (ทุกเสียง)          -> Haiku จากคลัง แล้วอ่านออกเสียง
//   ปรึกษา + เสียง Gemini        -> Gemini คิดและพูดเอง (คุยลื่น)
//   ปรึกษา + เสียง Paxa          -> Haiku ทั้งก้อน แล้ว Paxa อ่าน (รอคำถอดเสียงของ Gemini ทำให้เสียงขาดเป็นช่วง)

const MODES = {
  counsel: { promptFile: "counsel.txt" },
  dhamma: { promptFile: "dhamma.txt" },
  nova: { promptFile: null }, // หน้า /nova เฉพาะรหัสเจ้าของ คุยสด ค้น Google + คำสอน
  interpret: { promptFile: null }, // แปลสดระหว่างสองคน (langA <-> langB) ไม่มีเครื่องมือ
  search: { promptFile: null }, // ค้นหาทั่วไทย: ถามเรื่องประเทศไทย ตอบจาก Google Search (SEARCH_PROMPT)
};

const here = fileURLToPath(new URL(".", import.meta.url));
const publicDir = join(here, "..", "public");
const promptDir = process.env.PROMPT_DIR || join(here, "..", "prompt");

const config = loadConfig();
const geminiKeys = createKeyPicker(config.geminiApiKey, config.geminiApiKeyPaid);
const limiter = createDailyLimiter(config.dailyLimitPerToken);
// ลูกค้าจากริชเมนู LINE ไม่ต้องใส่รหัส (เจ้าของเลือก 1 ธ.ค. 2569 "No code, daily limit"): ไม่มีรหัส = ผู้เยี่ยมชม
// ใช้ได้ทุกโหมดยกเว้นหน้า NOVA  จำกัดต่อวัน: ต่อเครื่อง, ต่อ IP (เน็ตมือถือหลายเครื่องใช้ IP เดียวกันได้ จึงสูงกว่า), รวมทุกคน
// และคุยได้นานสุดครั้งละ guestMinutes นาที  ปรับได้ใน .env: GUEST_PER_DEVICE / GUEST_PER_IP / GUEST_PER_DAY / GUEST_MINUTES
const guestAll = createDailyLimiter(config.guestPerDay);
const guestIp = createDailyLimiter(config.guestPerIp);
const guestDevice = createDailyLimiter(config.guestPerDevice);
const guestAllowed = (device, ip) => guestAll.allow("all") && guestIp.allow(ip) && guestDevice.allow(device);
const useFake = process.env.PROVIDER === "fake";
const canSearch = !!(config.cfAccountId && config.cfApiToken && config.qdrantReadKey);
const searchTeachings = canSearch ? createTeachingSearch(config) : null;
const countTeachings = canSearch ? createTeachingCount(config) : null;
const canCompose = !!(config.openrouterKey || (config.llmBridgeUrl && config.llmBridgeSecret));
const compose = canSearch && canCompose ? createComposer(config) : null;
const chat = canSearch && canCompose ? createChat(config) : null;
// คำถามภาษาอื่น: แปลเป็นคำค้นไทยก่อนค้นคลัง (คำตอบยังเป็นภาษาของผู้ถาม)
const toThaiQuery = canCompose ? createQueryTranslator(config) : async (q) => q;
// Paxa / ElevenLabs: คีย์ฟรีก่อน เครดิตหมดแล้วใช้คีย์เสียเงิน 1 ชม. (ไม่มีคีย์เสียเงิน = ใช้คีย์ฟรีอย่างเดียวเหมือนเดิม)
const paxaKeys = createKeyPicker(config.paxaApiKey, config.paxaApiKeyPaid, undefined, isOutOfCredits);
const elevenKeys = createKeyPicker(config.elevenApiKey, config.elevenApiKeyPaid, undefined, isOutOfCredits);
const paxa = config.paxaApiKey ? createPaxa(paxaKeys) : null;
if (config.pronounceUrl) startPronounceSync(config.pronounceUrl);
const eleven = config.elevenApiKey ? createEleven(elevenKeys) : null;
// เสียงพูดแทน Gemini: "el:<voice_id>" = ElevenLabs, ชื่อใน PAXA_VOICES = Paxa
const isElevenVoice = (v) => !!eleven && typeof v === "string" && v.startsWith(ELEVEN_PREFIX) && v.length > ELEVEN_PREFIX.length;
// "gemini:<ชื่อเสียง>" = Gemini TTS (ไม่ใช่ Gemini Live) อ่านคำตอบของ Haiku ครบทุกคำด้วยเสียง Gemini เดิม
// (30 พ.ย. 2569 Gemini Live อ่านคำตอบยาวแล้วหยุดกลางคันแบบสุ่ม: ข้อความเดียวกันรอบหนึ่งครบ 57 วินาที อีกรอบหยุดที่ 22)
// วัดแล้ว 160 ตัวอักษร = เสียง 13.8 วินาที สร้าง 4.6 วินาที
// รุ่นเสียง Gemini (ชื่อเสียงชุดเดียวกันทุกรุ่น) เรียงตามคุณภาพ แต่ละรุ่นมีโควตารายวันแยกกัน:
// 1 ธ.ค. 2569 รุ่น 3.8 ได้วันละ 10 ครั้ง (คีย์ฟรี) / 100 ครั้ง (คีย์เสียเงิน) ใช้หมดแล้วคำตอบเงียบ จึงไล่ใช้รุ่นถัดไป
// ไล่คีย์ฟรีครบทุกรุ่นก่อน แล้วจึงใช้คีย์เสียเงิน (1 ธ.ค. 2569 เจ้าของเห็นค่าใช้จ่าย Gemini: เดิมใช้คีย์เสียเงินรุ่น 3.8 ก่อนรุ่นอื่นที่ยังฟรี)
// ชนโควตา = พักช่อง (รุ่น|คีย์) นั้นตามเวลาที่ Google บอก (โควตารายวันรีเซ็ต 15:00 น.)
const TTS_MODELS = ["gemini-3.8-flash-tts", "gemini-3.1-flash-tts-preview", "gemini-2.5-flash-preview-tts", "gemini-3.8-flash-lite-tts", "gemini-2.5-pro-preview-tts"];
const ttsBlocked = new Map(); // "รุ่น|free|paid" -> เวลาที่ใช้ได้อีก
const isGeminiTtsVoice = (v) => typeof v === "string" && /^gemini:[A-Z][a-z]+$/.test(v);
async function ttsOnce(model, key, text, voiceName) {
  const res = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`, {
    method: "POST",
    headers: { "x-goog-api-key": key, "content-type": "application/json" },
    body: JSON.stringify({
      contents: [{ parts: [{ text }] }],
      generationConfig: { responseModalities: ["AUDIO"], speechConfig: { voiceConfig: { prebuiltVoiceConfig: { voiceName } } } },
    }),
    signal: AbortSignal.timeout(60000),
  });
  const body = await res.json().catch(() => ({}));
  if (!res.ok) {
    const e = new Error(`Gemini TTS ${model} HTTP ${res.status}: ${String(body.error?.message || "").slice(0, 100)}`);
    e.http = true;
    if (res.status === 429) e.retryMs = (parseFloat((body.error?.details || []).find((d) => d.retryDelay)?.retryDelay) || 60) * 1000;
    throw e;
  }
  const part = body.candidates?.[0]?.content?.parts?.find((p) => p.inlineData)?.inlineData;
  if (!part?.data) throw Object.assign(new Error(`Gemini TTS ${model} ไม่มีเสียง`), { http: true });
  return wavPcm(Buffer.from(part.data, "base64"));
}
async function geminiTts(text, voiceName, now = Date.now) {
  const keys = [["free", config.geminiApiKey], ["paid", config.geminiApiKeyPaid]].filter(([, k]) => k);
  let last = null;
  for (const [which, key] of keys) {
    for (const model of TTS_MODELS) {
      const slot = `${model}|${which}`;
      if ((ttsBlocked.get(slot) || 0) > now()) continue;
      try {
        const pcm = await ttsOnce(model, key, text, voiceName);
        if (which === "paid") console.log(`tts: ใช้คีย์เสียเงิน ${model}`); // ดูค่าใช้จ่าย: docker logs counsel-pwa | grep เสียเงิน
        return pcm;
      } catch (e) {
        if (!e.http) throw e; // เน็ตล่ม/หมดเวลา: ไม่ไล่ลองทุกรุ่น
        last = e;
        if (e.retryMs) {
          ttsBlocked.set(slot, now() + e.retryMs);
          console.log(`tts: ${slot} ชนโควตา พัก ${Math.round(e.retryMs / 60000)} นาที`);
        }
      }
    }
  }
  throw last || new Error("Gemini TTS ใช้ครบโควตาทุกรุ่นแล้ว");
}
// Gemini TTS ทีละงาน (แบบคิว Paxa): ช่วงของคำตอบเสร็จตามลำดับ และไม่ยิงพร้อมกันจนชนโควตารายนาทีของคีย์ฟรี
let geminiTtsTail = Promise.resolve();
const geminiTtsQueued = (text, voiceName) => {
  const job = geminiTtsTail.then(() => geminiTts(text, voiceName));
  geminiTtsTail = job.catch(() => {});
  return job;
};
// speed: ความเร็วพูด 0.7-1.2 (แถบเลื่อนบนเว็บและ NOVA บน PC) ใช้ได้กับ Paxa และ ElevenLabs เท่านั้น
// เสียง Soniox "sx:<ชื่อ>" สำหรับ NOVA บน PC (/api/tts ทีละท่อน) เจ้าของแจ้ง 5 ธ.ค. 2569 "ยังไม่มีเสียง soniox ใน nova pc"
// ไม่รับ "sx:random": PC ขอเสียงทีละท่อน ถ้าสุ่มทุกท่อน เสียงจะเปลี่ยนกลางคำตอบ
const isSonioxVoice = (v) => !!config.sonioxApiKey && typeof v === "string" && v.startsWith("sx:") && !!sonioxGender(v.slice(3));
async function sonioxPcm(text, voice, speed) {
  const parts = [];
  // ponytail: ไทย/อังกฤษเท่านั้น ภาษาอื่นอ่านด้วยสำเนียงอังกฤษ ส่งภาษาที่เลือกใน NOVA มาด้วยถ้าต้องการ
  await sonioxSpeak({ apiKey: config.sonioxApiKey, text, voice: voice.slice(3), lang: isMostlyThai(text) ? "th" : "en", onAudio: (pcm) => parts.push(pcm) });
  const pcm = Buffer.concat(parts);
  return speed === 1 ? pcm : changeTempo(pcm, speed).catch(() => pcm); // ปรับไม่ได้ก็พูดความเร็วปกติ
}
const synth = (text, voice, speed = 1) =>
  isSonioxVoice(voice)
    ? sonioxPcm(text, voice, speed)
    : isGeminiTtsVoice(voice)
    ? geminiTtsQueued(sayWords(text), voice.slice("gemini:".length))
    : isElevenVoice(voice)
      ? eleven(text, voice.slice(ELEVEN_PREFIX.length), speed)
      : paxa(text, voice, speed);

// รายชื่อเสียง ElevenLabs ในบัญชี (โหลดครั้งแรกที่มีคนขอ แล้วจำไว้ 1 ชั่วโมง)
let elevenVoiceCache = { at: 0, voices: {} };
async function elevenVoiceList() {
  if (!eleven) return {};
  if (Date.now() - elevenVoiceCache.at < 3_600_000) return elevenVoiceCache.voices;
  try {
    const list = await lab.elevenVoices();
    elevenVoiceCache = { at: Date.now(), voices: Object.fromEntries(list.map((v) => [ELEVEN_PREFIX + v.id, v.name])) };
  } catch (e) {
    console.error("eleven voices failed:", e.message);
  }
  return elevenVoiceCache.voices;
}

const MIME = {
  ".css": "text/css; charset=utf-8",
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".webmanifest": "application/manifest+json; charset=utf-8",
  ".svg": "image/svg+xml",
  ".png": "image/png",
  ".webp": "image/webp",
};

async function readPrompt(mode) {
  try {
    return (await readFile(join(promptDir, MODES[mode].promptFile), "utf8")).trim();
  } catch {
    return "";
  }
}

// Haiku บางครั้งเขียนยาวเกินที่สั่ง: ตัดที่ช่องว่างสุดท้ายก่อน 420 ตัวอักษร (ราว 30 วินาทีเมื่อพูด)
const capSpeech = (text, max = 420) => {
  if (text.length <= max) return text;
  const cut = text.lastIndexOf(" ", max);
  return text.slice(0, cut > max / 2 ? cut : max).trim();
};

// เครื่องมือที่ Gemini เรียก: คืน <sources> ให้ Gemini คิดเอง หรือคืนคำตอบของ Haiku ให้อ่าน
// onAnswer(text): เสียง Paxa อ่านคำตอบของ Haiku ตรงตัว ไม่ต้องรอคำถอดเสียงของ Gemini
// Haiku เขียนคำตอบจากผลค้น ด้วย prompt ของโหมด (counsel.txt / dhamma.txt จาก dhamma.prompts) -> { text, cites }
// numbered = เว็บ: หลายข้อใส่เลขไทยกำกับ ข้อละบรรทัด (NOVA บน PC /api/ask ไม่ส่ง)
async function haikuAnswer(mode, query, found, length = 2, speaker = null, lang = null, numbered = false) {
  const raw = await compose({ systemPrompt: await readPrompt(mode), question: query, sourcesText: found.text, mode, length, speaker, lang, numbered });
  const answer = finishAnswer(raw, found.sources);
  // เว็บ: วิโมกข์ ๘ ยาว 540 ตัวอักษร เพดาน 420 ของระดับ 2 ตัดข้อ ๘ ทิ้ง (เจ้าของ 5 ธ.ค. 2569 "มี ๘ ข้อ แต่ตอบ ๗ ข้อ") จึงใช้เพดานของระดับ 5
  return { text: capSpeech(answer.text, lengthOf(numbered ? 5 : length).cap), cites: answer.cites };
}

// เพศของเสียงที่ผู้ใช้เลือก -> "male" | "female" | null (ใช้เลือกคำลงท้าย ครับ/ค่ะ ให้ตรงเสียง)
async function voiceGender(voice) {
  if (VOICES.female.includes(voice)) return "female";
  if (VOICES.male.includes(voice)) return "male";
  const label = PAXA_VOICES[voice] || (isElevenVoice(voice) ? (await elevenVoiceList())[voice] : "") || "";
  if (/หญิง|female/i.test(label)) return "female";
  if (/ชาย|\bmale/i.test(label)) return "male";
  return null;
}
const geminiSpeakerRule = (speaker) =>
  SPEAKER_RULE[speaker] ? `\n\n${SPEAKER_RULE[speaker].replace("ผู้อ่านคำตอบเป็น", "คุณพูดด้วย")}` : "";

async function runTool(mode, query, send, { haiku, onAnswer, length = 2, speaker = null, lang = null }) {
  send({ type: "searching" });
  const found = await searchTeachings(await toThaiQuery(query), mode);
  // ข้อความที่ Gemini จะอ่านออกเสียงเอง: เปลี่ยนคำที่อ่านผิดเป็นตัวสะกดตามเสียง (pronounce.mjs) บอกในพรอมต์แล้ว Gemini อ่านคำอธิบายออกมาด้วย
  if (!haiku) return sayWords(formatSources(found.sources, mode === "nova" || mode === "search" ? "named" : false)); // ไม่มีรหัส [S#] ให้ Gemini พูดตาม
  try {
    const { text, cites } = await haikuAnswer(mode, query, found, length, speaker, lang, true);
    if (mode === "dhamma" && cites.length) send({ type: "sources", items: cites });
    if (onAnswer) {
      onAnswer(text);
      // เสียง Paxa พูดคำตอบให้ผู้ใช้แล้ว: บอก Gemini ไม่ต้องอ่านซ้ำ จะได้จบเทิร์นเร็วและฟังผู้ใช้ต่อทันที
      // (เสียงของ Gemini ถูกทิ้งอยู่แล้ว ถ้าอ่านข้อความนี้ออกมาผู้ใช้ก็ไม่ได้ยิน) คำตอบใส่ไว้ให้ Gemini รู้บริบทคำถามถัดไป
      return `ระบบพูดคำตอบนี้ให้ผู้ใช้ฟังแล้ว ไม่ต้องอ่านซ้ำ ตอบสั้น ๆ ว่า "ครับ" แล้วรอฟังผู้ใช้\n\n${text}`;
    }
    return sayWords(text); // ไม่ใส่คำสั่งนำหน้า (Gemini อ่านคำสั่งออกเสียงด้วย) กติกาการอ่านอยู่ใน READERS
  } catch (e) {
    console.error("compose failed:", e.message);
    return "ระบบเรียบเรียงคำตอบขัดข้อง ให้บอกผู้ใช้ว่าขออภัย ลองถามใหม่อีกครั้งครับ ห้ามตอบเอง";
  }
}

// GET /api/fx (ไม่ต้องใช้รหัส): อัตราอ้างอิงบาทต่อ 1 หน่วย สำหรับหน้า /go?t=money และการ์ดอัตราแลกเปลี่ยนในแชท LINE
const fx = createFx();
async function handleFx(res) {
  try {
    const rates = await fx.rates();
    res.writeHead(200, { "content-type": MIME[".json"], "cache-control": "max-age=600" }).end(JSON.stringify(rates));
  } catch (e) {
    console.error("fx failed:", e.message);
    reply(res, 503, { error: "ยังดึงอัตราแลกเปลี่ยนไม่ได้" });
  }
}

// ใครถือรหัสนี้: เจ้าของ / รหัสเชิญรวม / ชื่อจากไฟล์รหัสรายคน / null
const whoIs = async (token) =>
  config.ownerToken && token === config.ownerToken
    ? "เจ้าของ"
    : config.inviteToken && token === config.inviteToken
      ? "รหัสเชิญรวม"
      : findPerson(config.codesFile, token);

const bearer = (req) => String(req.headers.authorization || "").replace(/^Bearer\s+/i, "");
const reply = (res, code, obj) => res.writeHead(code, { "content-type": MIME[".json"] }).end(JSON.stringify(obj));
// ต่อเป็น Buffer ก่อนแปลง ตัวอักษรไทยที่ถูกตัดคร่อมสองท่อนจะไม่เพี้ยน
async function readJson(req, max = 20_000) {
  const chunks = [];
  let size = 0;
  for await (const chunk of req) {
    size += chunk.length;
    if (size > max) throw new Error("too big");
    chunks.push(chunk);
  }
  return JSON.parse(Buffer.concat(chunks).toString("utf8"));
}

// POST /api/ask (รหัสเจ้าของ): NOVA บน PC ถามแล้วได้คำตอบชุดเดียวกับเว็บ
// body { question, mode: "dhamma" | "counsel" } -> { text, cites, crisis }
const apiLimiter = createDailyLimiter(200);
async function handleAsk(req, res) {
  const token = bearer(req);
  if (!config.ownerToken || token !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  if (!compose) return reply(res, 503, { error: "ยังไม่เปิดใช้การเรียบเรียงคำตอบ" });
  let question, mode, length, speaker, lang;
  try {
    const data = await readJson(req);
    question = String(data.question || "").trim().slice(0, 1000);
    mode = data.mode === "counsel" ? "counsel" : "dhamma";
    length = Math.min(5, Math.max(1, Math.round(Number(data.length) || 2))); // ความยาวคำตอบ 1-5 (NOVA เลือก)
    speaker = SPEAKER_RULE[data.speaker] ? data.speaker : null; // เพศเสียงของ NOVA -> ครับ/ค่ะ
    lang = langOf(data.lang); // ภาษาสนทนาที่เลือกใน NOVA (ไม่เลือก = ตามภาษาคำถาม)
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  }
  if (!question) return reply(res, 400, { error: "ไม่มีคำถาม" });
  if (!apiLimiter.allow(token)) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  try {
    const answer = await haikuAnswer(mode, question, await searchTeachings(await toThaiQuery(question), mode), length, speaker, lang);
    // เก็บคำถามและที่มาไว้ใน log ของเจ้าของ เปิดดูย้อนหลังได้ว่า NOVA ตอบจากแหล่งไหน (docker logs counsel-pwa | grep api/ask)
    console.log(`api/ask: เจ้าของ โหมด ${mode} ยาว ${length}${lang ? ` ภาษา ${lang}` : ""} | ถาม: ${question.slice(0, 200)} | ที่มา: ${answer.cites.join(" ; ") || "-"}`);
    const crisisText = lang && lang !== "th" ? config.crisisMessageEn : config.crisisMessage;
    reply(res, 200, { ...answer, crisis: hasCrisisSignal(question) ? crisisText : null });
  } catch (e) {
    console.error("api/ask failed:", e.message);
    reply(res, 502, { error: "ค้นหรือเรียบเรียงคำตอบไม่สำเร็จ" });
  }
}

// POST /api/read (รหัสเจ้าของ): สมองกลางของ NOVA บน PC — ทุกเครื่องมือที่ต้องคิด (วางแผน เขียนโค้ด อ่านภาพ/PDF) ใช้ Haiku ที่นี่
// body { system?, web?, parts: [{type:"text",text} | {type:"image",mime,data} | {type:"pdf",name,data}], max_tokens } -> { text }
// web: true = ค้นเว็บก่อนตอบ (OpenRouter :online ~0.01 USD/ครั้ง) แทน Google Search ของ Gemini บน PC
async function handleRead(req, res) {
  const token = bearer(req);
  if (!config.ownerToken || token !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  if (!config.llmBridgeUrl) return reply(res, 503, { error: "ยังไม่ได้ตั้ง LLM bridge" });
  if (!apiLimiter.allow(`read|${token}`)) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  let d;
  try {
    d = await readJson(req, 14_000_000); // ไฟล์ ~10 MB เป็น base64
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้องหรือใหญ่เกิน" });
  }
  const content = toContent(Array.isArray(d.parts) ? d.parts : []);
  if (!content.length) return reply(res, 400, { error: "ไม่มีเนื้อหา" });
  try {
    const r = await fetch(config.llmBridgeUrl, {
      method: "POST",
      headers: { "content-type": "application/json", "x-bridge-secret": config.llmBridgeSecret },
      body: JSON.stringify({
        model: d.web ? `${config.composeModel}:online` : config.composeModel,
        max_tokens: Math.min(Number(d.max_tokens) || 4000, 8000),
        messages: [
          ...(d.system || d.web ? [{ role: "system", content: [
            // ค้นเว็บ: บอกวันนี้ให้ Haiku ไม่งั้นเดาวันในสัปดาห์ผิดและเลือกข่าวเก่า
            d.web ? `วันนี้คือ${new Date().toLocaleDateString("th-TH", { timeZone: "Asia/Bangkok", dateStyle: "full" })}` : "",
            String(d.system || "").slice(0, 100_000),
          ].filter(Boolean).join("\n") }] : []),
          { role: "user", content },
        ],
      }),
      signal: AbortSignal.timeout(120000),
    });
    const json = await r.json().catch(() => ({}));
    const text = json?.choices?.[0]?.message?.content;
    if (!r.ok || typeof text !== "string") throw new Error(json?.error?.message || json?.error?.description || `HTTP ${r.status}`);
    console.log(`api/read: ${d.web ? "web+" : ""}${d.system ? "system+" : ""}${content.map((c) => c.type).join("+")}`);
    reply(res, 200, { text });
  } catch (e) {
    console.error("api/read failed:", e.message);
    reply(res, 502, { error: `Haiku อ่านไม่สำเร็จ: ${e.message}` });
  }
}

// POST /api/line/answer (กุญแจ LINE_API_TOKEN ของ n8n): LINE OA บวรไทยค้นและเรียบเรียงคำตอบธรรมะที่นี่ ที่เดียวกับเว็บและ NOVA
// body { question, query, mode, define, voice, length, history: [คำถามก่อนหน้า], lesson, prompts: {common, mode, define} }
// -> JSON ของ OpenRouter (choices, model, usage) + sources [{id,type,cite,text,tag}] ให้ n8n "ตรวจอ้างอิงและจัดรูป" ใช้ต่อ
const lineLimiter = createDailyLimiter(2000); // กันค่าใช้จ่ายบานถ้ามีคนยิงซ้ำ ปกติ LINE ใช้วันละหลักสิบ
async function handleLineAnswer(req, res) {
  if (!config.lineToken || bearer(req) !== config.lineToken) return reply(res, 401, { error: "กุญแจไม่ถูกต้อง" });
  if (!chat) return reply(res, 503, { error: "ยังไม่เปิดใช้การค้นและเรียบเรียง" });
  let d;
  try {
    d = await readJson(req, 400_000); // พรอมต์ทั้งชุดมากับคำขอ
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  }
  const question = String(d.question || "").trim().slice(0, 4000);
  const query = String(d.query || question).trim().slice(0, 1000);
  if (!question || !d.prompts?.mode) return reply(res, 400, { error: "ไม่มีคำถามหรือพรอมต์" });
  if (!lineLimiter.allow("line")) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  const plan = linePlan(d);
  try {
    const found = await searchTeachings(await toThaiQuery(query), d.mode, { quota: plan.quota, pieceChars: LINE_PIECE_CHARS });
    found.sources.forEach((s, i) => (s.tag = `S${i + 1}`));
    const json = await chat({ messages: lineMessages({ ...d, question }, plan, found.sources), max_tokens: 16000, timeout: 230000 });
    json.choices[0].message.content = trimTagDumps(json.choices[0].message.content);
    console.log(`api/line: ${d.mode}${d.define ? "+นิยาม" : ""} ยาว ${plan.length} ชิ้น ${found.sources.length} | ${question.slice(0, 80)}`);
    reply(res, 200, { ...json, sources: found.sources });
  } catch (e) {
    console.error("api/line failed:", e.message);
    reply(res, 502, { error: `ค้นหรือเรียบเรียงไม่สำเร็จ: ${e.message}` });
  }
}

// POST /api/line/search (กุญแจเดียวกับ /api/line/answer): ค้นคลังอย่างเดียว ไม่เรียบเรียง ไม่เรียก AI
// n8n workflow "ค้นคลังคำสอนสำหรับ Claude" ใช้ค้นก่อนตอบเรื่องธรรมะและปัญหาชีวิต
// body { query, mode: "dhamma" | "counsel" } -> { sources: [{id,type,cite,text}] } · { count: true } -> { counts }
const lineSearchLimiter = createDailyLimiter(500); // แยกจากโควตา LINE
// POST /api/line/thailand (n8n, กุญแจ LINE): ปุ่ม/คำพูด "ค้นหาทั่วไทย" ในแชท LINE -> { text, fallback }
// คีย์ฟรีก่อน หมดแล้วคีย์เสียเงิน แยกจากของการคุยสด (โควตาค้นหาไม่ลากการคุยสดไปคีย์เสียเงิน)
const thailand = createThailandAsk({ keys: createKeyPicker(config.geminiApiKey, config.geminiApiKeyPaid) });
const followups = createFollowups({ keys: createKeyPicker(config.geminiApiKey, config.geminiApiKeyPaid) }); // คำถามต่อเนื่องบนหน้าเว็บ
async function handleLineThailand(req, res) {
  if (!config.lineToken || bearer(req) !== config.lineToken) return reply(res, 401, { error: "กุญแจไม่ถูกต้อง" });
  let d;
  try {
    d = await readJson(req);
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  }
  const question = String(d.question || "").trim();
  if (!question) return reply(res, 400, { error: "ไม่มีคำถาม" });
  if (!lineLimiter.allow("line")) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  reply(res, 200, await thailand.ask(question));
}

async function handleLineSearch(req, res) {
  if (!config.lineToken || bearer(req) !== config.lineToken) return reply(res, 401, { error: "กุญแจไม่ถูกต้อง" });
  if (!searchTeachings) return reply(res, 503, { error: "ยังไม่เปิดใช้การค้น" });
  let d;
  try {
    d = await readJson(req);
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  }
  const wantCount = d.count === true;
  const query = String(d.query || "").trim().slice(0, 1000);
  const mode = d.mode === "counsel" ? "counsel" : "dhamma";
  if (!wantCount && !query) return reply(res, 400, { error: "ไม่มีคำค้น" });
  if (!lineSearchLimiter.allow("search")) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  try {
    if (wantCount) return reply(res, 200, { counts: await countTeachings() });
    const found = await searchTeachings(await toThaiQuery(query), mode);
    console.log(`api/line/search: ${mode} ชิ้น ${found.sources.length} | ${query.slice(0, 80)}`);
    reply(res, 200, { sources: found.sources });
  } catch (e) {
    console.error("api/line/search failed:", e.message);
    reply(res, 502, { error: `ค้นไม่สำเร็จ: ${e.message}` });
  }
}

// POST /api/stt (รหัสเจ้าของ): หูของ NOVA บน PC ส่งเสียงทีละประโยค (wav) -> { text }
// engine "soniox" = หู Soniox (เจ้าของสั่ง 5 ธ.ค. 2569) ไม่ระบุ = ElevenLabs (รวมการถอดเสียงจากลิงก์ใน NOVA)
async function handleStt(req, res) {
  const token = bearer(req);
  if (!config.ownerToken || token !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  if (!ttsLimiter.allow(`stt|${token}`)) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  let wav, lang, soniox;
  try {
    const d = await readJson(req, 14_000_000);
    wav = Buffer.from(String(d.wav || ""), "base64");
    lang = langOf(d.lang); // ภาษาที่เลือกใน NOVA ช่วยให้ฟังประโยคสั้นแม่นขึ้น
    soniox = d.engine === "soniox";
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้องหรือใหญ่เกิน" });
  }
  const name = soniox ? "Soniox" : "ElevenLabs";
  if (!(soniox ? config.sonioxApiKey : config.elevenApiKey)) return reply(res, 503, { error: `ยังไม่ได้ใส่คีย์ ${name}` });
  if (wav.length < 1000) return reply(res, 400, { error: "ไม่มีเสียง" });
  try {
    const text = soniox
      ? await sonioxTranscribe({ apiKey: config.sonioxApiKey, pcm: wavPcm(wav), lang, terms: [...LAB_VOCAB, ...Object.keys(pronounceWords())].slice(0, 300) })
      : (await lab.ears.eleven(wav, null, lang)).text;
    reply(res, 200, { text });
  } catch (e) {
    console.error("api/stt failed:", e.message);
    reply(res, 502, { error: `${name} ฟังไม่สำเร็จ: ${e.message}` });
  }
}

// POST /api/tts (รหัสเจ้าของ): NOVA บน PC พูดด้วยเสียง Paxa, ElevenLabs ("el:<voice_id>") หรือ Soniox ("sx:<ชื่อ>") ผ่านคิวเดียวกับเว็บ
// body { text, voice } -> pcm 16 บิต 24 kHz mono
const ttsLimiter = createDailyLimiter(3000);
async function handleTts(req, res) {
  const token = bearer(req);
  if (!config.ownerToken || token !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  let text, voice, speed;
  try {
    const d = await readJson(req);
    speed = speedOf(d.speed ?? 1);
    // raw = ข้อความที่ Haiku เขียน (เก็บช่องว่าง) ไม่ใช่ raw = คำถอดเสียงของ Gemini (ลบช่องว่างกลางคำ)
    text = d.raw ? keepSpaces(String(d.text || "").slice(0, 2000)) : tidyThai(String(d.text || "").slice(0, 800));
    voice = (paxa && PAXA_VOICES[d.voice]) || isElevenVoice(d.voice) || isGeminiTtsVoice(d.voice) || isSonioxVoice(d.voice) ? d.voice : null;
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้อง" });
  }
  if (!text || !voice) return reply(res, 400, { error: "ไม่มีข้อความ หรือเสียงนี้ยังไม่เปิดใช้" });
  if (!ttsLimiter.allow(token)) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  try {
    const pcm = await synth(text, voice, speed);
    res.writeHead(200, { "content-type": "audio/pcm", "content-length": pcm.length }).end(pcm);
  } catch (e) {
    console.error("api/tts failed:", e.message);
    reply(res, 502, { error: "เสียง Paxa ขัดข้อง" });
  }
}

// POST /api/feedback (รหัสใดก็ได้ที่เข้าใช้ได้): ปุ่ม "ตอบไม่ถูก" บนเว็บ และ NOVA บน PC
// เก็บทีละบรรทัด JSON ไว้ใช้แก้ prompt และทำข้อสอบ  ดู: jq . /opt/counsel-pwa/feedback/feedback.jsonl
// ponytail: ไฟล์บน VPS ไฟล์เดียว ย้ายไปตารางใน Supabase เมื่ออยากให้เปิดดู/ค้นจากหน้าแอดมิน
const feedbackFile = process.env.FEEDBACK_FILE || "feedback/feedback.jsonl";
async function handleFeedback(req, res) {
  const token = bearer(req);
  const who = await whoIs(token);
  if (!who) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  if (!apiLimiter.allow(`feedback|${token}`)) return reply(res, 429, { error: "วันนี้ส่งครบจำนวนแล้ว" });
  let d;
  try {
    d = await readJson(req, 15_000_000); // ไฟล์แนบ 10 MB เป็น base64 ราว 13.4 MB
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้องหรือไฟล์ใหญ่เกิน" });
  }
  const cut = (v, n = 3000) => String(v ?? "").trim().slice(0, n);
  const at = new Date().toISOString();
  const entry = {
    at,
    who,
    from: cut(d.from, 20),
    mode: cut(d.mode, 20),
    question: cut(d.question),
    answer: cut(d.answer),
    sources: cut(d.sources),
    correct: cut(d.correct),
  };
  if (!entry.answer) return reply(res, 400, { error: "ไม่มีคำตอบที่จะรายงาน" });
  let attachment = null;
  if (d.file) {
    try {
      attachment = checkAttachment(d.file);
    } catch (e) {
      return reply(res, 400, { error: e.message });
    }
    // ชื่อไฟล์บนดิสก์ตั้งเอง ไม่ใช้ชื่อที่ผู้ส่งให้ (กันชื่อแปลก/../) เก็บชื่อเดิมไว้ในรายการแทน
    entry.file = `files/${at.replace(/[:.]/g, "-")}-${randomBytes(3).toString("hex")}${attachment.ext}`;
    entry.fileName = cut(d.file.name, 200);
  }
  try {
    if (attachment) {
      const dest = join(dirname(feedbackFile), entry.file);
      await mkdir(dirname(dest), { recursive: true });
      await writeFile(dest, attachment.buf);
    }
    await appendFile(feedbackFile, JSON.stringify(entry) + "\n");
  } catch (e) {
    console.error("feedback save failed:", e.message);
    return reply(res, 500, { error: "บันทึกไม่สำเร็จ" });
  }
  console.log(`feedback: ${who} ${entry.from} ${entry.mode}${entry.file ? " + ไฟล์แนบ" : ""}`);
  reply(res, 200, { ok: true });
}

// POST /api/lab/{stt,brain,tts} (รหัสเจ้าของ): หน้า /lab เทียบหู สมอง ปาก หลายแบบ
const lab = createLab(config, { searchTeachings, readPrompt, paxa, eleven, toThaiQuery, elevenKeys });
// หน้า NOVA: อ่านลิงก์ (คลิป หน้าเว็บ PDF) และไฟล์ที่แนบด้วยปุ่ม + แล้ว Haiku ตอบ (links.mjs)
const links = canCompose ? createLinkReader({ chat: createChat(config), ears: lab.ears }) : null;
// ลายเสียงคนที่จำไว้ของ NOVA บนเว็บ: บริการ voiceprint (compose.yml, เครือข่ายภายใน "voice") + ไฟล์ /voiceprints
const voiceprints = createVoiceprints({
  url: process.env.VOICEPRINT_URL || "http://voiceprint:8000",
  file: process.env.VOICEPRINTS_FILE || "/voiceprints/voiceprints.json",
});

// POST /api/voice/enroll (รหัสเจ้าของ) body { name, pcm: base64 pcm16 16 kHz ~12 วินาที } -> { seconds, saved, people }
// GET /api/voice/people -> { people } | POST /api/voice/remove { name } -> { people }
async function handleVoice(req, res, path) {
  if (!config.ownerToken || bearer(req) !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  try {
    if (path === "/api/voice/people") return reply(res, 200, { people: await voiceprints.names() });
    const d = await readJson(req, 1_500_000);
    if (path === "/api/voice/remove") return reply(res, 200, { people: await voiceprints.remove(d.name) });
    const pcm = Buffer.from(String(d.pcm || ""), "base64");
    if (pcm.length < 16000 * 2 || pcm.length > 30 * 16000 * 2) return reply(res, 400, { error: "เสียงสั้นหรือยาวเกิน" });
    const result = await voiceprints.enroll(d.name, pcm);
    console.log(`voice enroll: ${d.name} ${result.seconds}s ${result.saved ? "saved" : "too short"} | people: ${result.people.join(", ")}`);
    return reply(res, 200, result);
  } catch (e) {
    console.error("voice failed:", e.message);
    return reply(res, 502, { error: `จำเสียงไม่สำเร็จ: ${e.message}` });
  }
}
async function handleLab(req, res, what) {
  const token = bearer(req);
  if (!config.ownerToken || token !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
  if (!apiLimiter.allow(`lab|${token}`)) return reply(res, 429, { error: "วันนี้ใช้งานครบจำนวนแล้ว" });
  let d;
  try {
    d = await readJson(req, 14_000_000); // เสียงอัด wav 16 kHz ราว 4 นาที
  } catch {
    return reply(res, 400, { error: "รูปแบบข้อมูลไม่ถูกต้องหรือใหญ่เกิน" });
  }
  try {
    if (what === "voices") return reply(res, 200, { voices: await lab.elevenVoices() });
    if (what === "multilang") {
      const question = String(d.question || "").trim().slice(0, 300);
      const langs = [...new Set((Array.isArray(d.langs) ? d.langs : []).filter((c) => LAB_LANGS[c]))].slice(0, 6);
      if (!question || !langs.length || !searchTeachings) return reply(res, 400, { error: "ใส่คำถามและเลือกภาษาอย่างน้อย 1 ภาษา" });
      const keyterms = String(d.keyterms || "").split(/[,\n]/).map((t) => t.trim()).filter(Boolean).slice(0, 30);
      const voiceId = isElevenVoice(d.voice) ? d.voice.slice(ELEVEN_PREFIX.length) : null;
      const length = Math.min(5, Math.max(1, Math.round(Number(d.length) || 2)));
      return reply(res, 200, await lab.multilang({ question, langs, mode: d.mode === "counsel" ? "counsel" : "dhamma", length, keyterms, voiceId }));
    }
    if (what === "stt") {
      const ear = lab.ears[d.ear];
      const wav = Buffer.from(String(d.wav || ""), "base64");
      if (!ear || wav.length < 1000) return reply(res, 400, { error: "ไม่มีเสียงหรือไม่รู้จักหูตัวนี้" });
      const out = await ear(wav, d.vocab ? LAB_VOCAB : null); // ข้อความ หรือ { text, via }
      return reply(res, 200, typeof out === "string" ? { text: out } : out);
    }
    if (what === "brain") {
      const question = String(d.question || "").trim().slice(0, 500);
      if (!question || !searchTeachings) return reply(res, 400, { error: "ไม่มีคำถาม หรือยังไม่เปิดการค้นคำสอน" });
      return reply(res, 200, { results: await lab.brains(question, d.mode === "counsel" ? "counsel" : "dhamma") });
    }
    const mouth = lab.mouths[d.mouth];
    const text = String(d.text || "").trim().slice(0, 1500);
    if (!mouth || !text) return reply(res, 400, { error: "ไม่มีข้อความหรือไม่รู้จักปากตัวนี้" });
    if (d.mouth === "paxa" && !paxa) return reply(res, 503, { error: "ยังไม่ได้ตั้งเสียง Paxa" });
    // ทุกเสียงผ่านตารางคำอ่านเหมือนหน้า NOVA (5 ธ.ค. 2569 เจ้าของแจ้ง ElevenLabs ใน lab อ่านผิดหลายจุด: เดิมแปลงเฉพาะ Paxa)
    const out = await mouth(d.mouth === "paxa" ? tidyThai(text) : keepSpaces(text), d.mouth === "paxa" && !PAXA_VOICES[d.voice] ? "baitoey" : d.voice);
    res.writeHead(200, { "content-type": out.type, "content-length": out.body.length }).end(out.body);
  } catch (e) {
    console.error(`lab ${what} failed:`, e.message);
    reply(res, 502, { error: e.message });
  }
}

const server = createServer(async (req, res) => {
  const path = req.url.split("?")[0].replace(/\/$/, "") || "/";
  const labPath = path.match(/^\/api\/lab\/(stt|brain|tts|voices|multilang)$/);
  if (labPath && req.method === "POST") return handleLab(req, res, labPath[1]);
  if (path === "/api/ask" && req.method === "POST") return handleAsk(req, res);
  if (path === "/api/fx" && req.method === "GET") return handleFx(res);
  if (path === "/api/feedback" && req.method === "POST") return handleFeedback(req, res);
  if (path === "/api/tts" && req.method === "POST") return handleTts(req, res);
  if (path === "/api/read" && req.method === "POST") return handleRead(req, res);
  // โหลดตารางคำอ่านใหม่ทันที (รหัสเจ้าของ) แทนการรีสตาร์ตเซิร์ฟเวอร์ที่ตัดเสียงและการค้นของ NOVA ที่กำลังใช้อยู่
  if (path === "/api/pronounce/reload" && req.method === "POST") {
    if (!config.ownerToken || bearer(req) !== config.ownerToken) return reply(res, 401, { error: "รหัสไม่ถูกต้อง" });
    return reply(res, 200, { words: await syncPronounceNow() });
  }
  if (path.startsWith("/api/voice/")) return handleVoice(req, res, path);
  if (path === "/api/line/answer" && req.method === "POST") return handleLineAnswer(req, res);
  if (path === "/api/line/thailand" && req.method === "POST") return handleLineThailand(req, res);
  if (path === "/api/line/search" && req.method === "POST") return handleLineSearch(req, res);
  if (path === "/api/stt" && req.method === "POST") return handleStt(req, res);
  const urlPath = path === "/" || path === "/nova" ? "/index.html" : path === "/lab" ? "/lab.html" : path === "/go" ? "/go.html" : path === "/liff/services" ? "/liff-services.html" : path; // /nova = หน้าเดียวกัน แสดงแบบ NOVA
  if (urlPath === "/config.json") {
    res.writeHead(200, { "content-type": MIME[".json"], "cache-control": "no-store" });
    // elevenVoices: เลือกได้ทุกคน แต่ใช้จริงได้เฉพาะรหัสเจ้าของ (คนอื่นจะได้เสียง Gemini แทน)
    // pronounce: คำอ่านเฉพาะ NOVA บน PC เอาไปใส่ system prompt ของ Gemini (แก้ที่ pronounce.mjs ที่เดียว)
    res.end(JSON.stringify({ paxaVoices: paxa ? PAXA_VOICES : {}, elevenVoices: await elevenVoiceList(), elevenEar: !!eleven, sonioxVoices: config.sonioxApiKey ? SONIOX_MENU : {}, sonioxEar: !!config.sonioxApiKey, pronounce: pronounceWords() }));
    return;
  }
  const filePath = normalize(join(publicDir, urlPath));
  if (!filePath.startsWith(publicDir)) {
    res.writeHead(403).end();
    return;
  }
  try {
    const body = await readFile(filePath);
    res.writeHead(200, { "content-type": MIME[extname(filePath)] || "application/octet-stream" });
    res.end(body);
  } catch {
    res.writeHead(404).end("not found");
  }
});

const wss = new WebSocketServer({ server, path: "/ws" });

// เสียงเงียบ 0.1 วินาที (pcm 16 kHz) ไว้กันการเชื่อมต่อ Gemini หลุดตอนใช้หู ElevenLabs
const SILENCE_100MS = Buffer.alloc(3200).toString("base64");
const MAX_UTTER_BYTES = 16000 * 2 * 60; // ประโยคยาวสุด 60 วินาที

wss.on("connection", (ws, req) => {
  // IP จริงของผู้ใช้ (Caddy ส่งต่อมาใน x-forwarded-for) ใช้จำกัดผู้เยี่ยมชม
  const ip = String(req.headers["x-forwarded-for"] || "").split(",")[0].trim() || req.socket.remoteAddress || "";
  let guestTimer = null;
  let session = null;
  let authed = false;
  let elevenEar = false; // หู ElevenLabs (รหัสเจ้าของ)
  let lang = null; // ภาษาสนทนาที่ผู้ใช้เลือก (null = ตามภาษาที่พูด)
  let chatMode = null; // โหมดของการเชื่อมต่อนี้ ใช้ตั้งคำถามต่อเนื่อง
  let followAsked = 0;
  let rescue = null; // โหมดค้นหา/NOVA: Gemini ค้นแล้วเงียบ ค้นเองแล้วส่งผลให้อ่าน
  let changeLength = null; // ปรับความยาวคำตอบระหว่างคุย (ตั้งตอนเริ่มคุย)
  let swapping = false; // กำลังเปลี่ยน Gemini session เพื่อใช้ความยาวใหม่
  let interpreting = false; // โหมดแปลสด: หน้าเว็บส่ง utterance_start / utterance_end
  let crisisText = config.crisisMessage;
  let utter = []; // เสียงของประโยคที่กำลังพูด
  let utterBytes = 0;
  let keepAlive = null;
  let newUserTurn = () => {};
  let novaMode = false;
  let attached = null; // ไฟล์ที่แนบล่าสุดบนหน้า NOVA { name, mime, data(base64) } ให้ read_file อ่าน
  // ยืนยันและแยกผู้พูด (หน้า NOVA ของเจ้าของ, voiceprints.mjs): เปิดเมื่อหน้าเว็บติ๊ก "เฉพาะคนที่จำ" และจำเสียงไว้แล้ว
  let speakerOn = false;
  const speakerGate = createSpeakerGate({
    check: (pcm) => voiceprints.check(pcm),
    send: (b64) => session?.sendAudio(b64),
    onAccept: (name) => name && send({ type: "speaker", name }),
    log: (line) => console.log(`nova ${line}`),
  });
  const setSpeakerCheck = async (on) => {
    speakerOn = !!on && novaMode && (await voiceprints.names()).length > 0;
    return speakerOn;
  };

  const send = (obj) => {
    if (ws.readyState === ws.OPEN) ws.send(JSON.stringify(obj));
  };

  const handleUserText = (text) => {
    if (hasCrisisSignal(text)) {
      send({ type: "crisis", text: crisisText });
    }
    send({ type: "user_text", text });
  };

  ws.on("message", async (raw) => {
    let msg;
    try {
      msg = JSON.parse(String(raw));
    } catch {
      return send({ type: "error", message: "รูปแบบข้อความไม่ถูกต้อง" });
    }

    if (!authed) {
      if (msg.type !== "auth") return send({ type: "error", message: "โทเค็นไม่ถูกต้อง" });
      const isOwner = !!config.ownerToken && msg.token === config.ownerToken;
      const guest = !msg.token;
      const person = guest ? "ผู้เยี่ยมชม" : await whoIs(msg.token);
      if (!person) return send({ type: "error", message: "โทเค็นไม่ถูกต้อง" });
      const mode = MODES[msg.mode] ? msg.mode : "counsel";
      chatMode = mode;
      if (mode === "nova" && !isOwner) {
        return send({ type: "error", message: "หน้า NOVA ใช้รหัสเจ้าของเท่านั้น" });
      }
      if (guest ? !guestAllowed(String(msg.device || "").slice(0, 64) || ip, ip) : !limiter.allow(msg.token)) {
        return send({ type: "error", message: guest ? "วันนี้ใช้แบบไม่มีรหัสครบจำนวนแล้ว กลับมาใหม่พรุ่งนี้ หรือใส่รหัสเชิญ" : "วันนี้ใช้งานครบจำนวนแล้ว" });
      }
      if (guest) {
        guestTimer = setTimeout(() => {
          send({ type: "error", message: `คุยครบ ${config.guestMinutes} นาทีแล้ว กดเริ่มใหม่ได้` });
          ws.close();
        }, config.guestMinutes * 60_000);
      }
      lang = langOf(msg.lang);
      if (lang && lang !== "th") crisisText = config.crisisMessageEn;
      // แปลสด: สองภาษาของสองคน (ค่าเริ่มต้น ไทย <-> อังกฤษ) หูไม่ได้รับคำใบ้ภาษาเดียว เพราะได้ยินสองภาษา
      const pair = mode === "interpret" ? [langOf(msg.langA) || "th", langOf(msg.langB) || "en"] : null;
      if (pair && pair[0] === pair[1]) return send({ type: "error", message: "เลือกสองภาษาที่ต่างกัน · Choose two different languages" });
      if (pair) lang = null;
      interpreting = !!pair;
      novaMode = mode === "nova";
      if (isOwner && msg.speakerCheck === true) await setSpeakerCheck(true);
      console.log(`เข้าใช้: ${person} โหมด ${mode}${pair ? ` ${pair.join("<->")}` : lang ? ` ภาษา ${lang}` : ""}${speakerOn ? " เฉพาะคนที่จำเสียง" : ""}`);
      authed = true;
      if (mode === "dhamma" && !compose && !useFake) {
        authed = false;
        return send({ type: "error", message: "โหมดถามธรรมะยังไม่เปิดใช้งาน" });
      }
      // เสียง Paxa/ElevenLabs: ทิ้งเสียงของ Gemini แล้วสังเคราะห์ใหม่จากข้อความ (ทั้งเทิร์น หรือคำตอบ Haiku ตรงตัว)
      // ElevenLabs ("el:<id>") เฉพาะรหัสเจ้าของ เพราะเครดิตแผนฟรีน้อย คนอื่นเลือกแล้วจะได้เสียง Gemini
      // แปลสด: ใช้เสียงของ Gemini เอง (เร็วที่สุด) ไม่ผ่าน Paxa/ElevenLabs
      const paxaVoice = !pair && ((paxa && PAXA_VOICES[msg.voice]) || (isOwner && isElevenVoice(msg.voice))) ? msg.voice : null;
      // หู ElevenLabs: ไม่ส่งเสียงให้ Gemini ฟัง แต่เก็บทีละประโยค ถอดเป็นข้อความ แล้วส่งข้อความให้ Gemini
      elevenEar = !pair && isOwner && msg.ear === "eleven" && !!config.elevenApiKey;
      if (elevenEar) {
        // Gemini ปิด session ที่เงียบนาน: ส่งเสียงเงียบ 0.1 วินาทีทุก 10 วินาที
        keepAlive = setInterval(() => session?.sendAudio(SILENCE_100MS), 10_000);
      }
      const voice = [...VOICES.female, ...VOICES.male].includes(msg.voice) ? msg.voice : config.voice;
      // ตัวอ่านคำตอบของ Haiku: เสียง Paxa/ElevenLabs หรือเสียง Gemini เดียวกันผ่าน Gemini TTS ทีละช่วง
      // (30 พ.ย. 2569 Gemini Live อ่านคำตอบยาวแล้วหยุดกลางประโยคแบบสุ่ม) เสียงอื่นของ Gemini ยังมาจาก Gemini Live
      const ttsVoice = paxaVoice || (pair ? null : `gemini:${voice}`);
      const speed = speedOf(msg.speed ?? 1); // ความเร็วพูดของเสียง Paxa/ElevenLabs (เสียง Gemini ปรับไม่ได้)
      let toolSpoke = false; // คำตอบของ Haiku เข้า Paxa ไปแล้ว ทิ้งคำถอดเสียงที่ Gemini อ่านตามในเทิร์นนี้
      let generation = 0; // ผู้ใช้พูดแทรก = เลิกส่งเสียงที่ยังค้างคิว
      // ส่งข้อความคู่กับเสียงของช่วงนั้น หน้าเว็บแสดงข้อความตอนเสียงช่วงนั้นเริ่มเล่น
      const speakPaxa = async (text, raw = false) => {
        const clean = raw ? keepSpaces(text) : tidyThai(text);
        if (!clean) return;
        const mine = generation;
        try {
          const pcm = await synth(clean, ttsVoice, speed);
          if (mine !== generation) return;
          send({ type: "speech", text, restore: !raw, chunks: pcmChunks(pcm) });
        } catch (e) {
          console.error("tts failed:", e.message);
          if (mine === generation) send({ type: "bot_text", text, restore: !raw });
          send({ type: "error", message: "เสียงพูดขัดข้อง อ่านคำตอบบนจอได้เลยครับ" });
        }
      };
      // ทุกช่วงเข้าคิว Paxa พร้อมกัน คิวทำทีละงานตามลำดับ ช่วงถัดไปจึงเสร็จระหว่างที่ช่วงก่อนกำลังเล่น
      // คำตอบของ Haiku: เก็บช่องว่าง และแบ่งเป็นช่วงยาว (ช่วงแรก ~60 ตัวอักษรให้เริ่มพูดเร็ว ที่เหลือช่วงละ ~400)
      // ช่วงน้อย = น้ำเสียงเริ่มใหม่กลางประโยคน้อยลง
      const speakAll = (text) => splitForSpeech(text, 60, 400).forEach((part) => speakPaxa(part, true));
      const chunker = createChunker(speakPaxa);
      const onAnswer = ttsVoice ? (text) => { toolSpoke = true; chunker.reset(); speakAll(text); } : null;
      const haiku = !!compose && (mode === "dhamma" || (mode === "counsel" && !!paxaVoice));
      // ความยาวคำตอบ 1-5 ที่ผู้ใช้เลือกบนหน้าเว็บ (2 = เท่าเดิม): Haiku เขียนตามระดับ
      // ส่วนคำตอบที่ Gemini เขียนเอง (หน้า NOVA, ปรึกษา+เสียง Gemini) ใส่กติกาความยาวต่อท้าย prompt
      // (ไม่ใส่ในโหมดที่ Gemini แค่อ่านคำตอบของ Haiku เพราะจะไปย่อคำตอบ)
      let length = Math.min(5, Math.max(1, Math.round(Number(msg.length) || 2)));
      const lengthNote = (level = length, L = lengthOf(level)) =>
        level === 2
          ? ""
          : `\n\nความยาวคำตอบที่ผู้ใช้เลือก: ระดับ ${level} จาก 5 (${L.say}${L.list ? " ตอบเป็นข้อได้เมื่อคำตอบเป็นรายการ" : ""}) ใช้แทนกติกาความยาวด้านบน`;
      // เพศของเสียงที่จะได้ยินจริง (Paxa/ElevenLabs ถ้าเลือก ไม่งั้นเสียง Gemini) -> คำลงท้ายครับ/ค่ะ ให้ตรง
      const speaker = await voiceGender(paxaVoice || voice);
      // โหมดธรรมะ + รหัสเจ้าของ (ทดลอง 4 ธ.ค. 2569): Soniox ฟังและพูด Haiku ค้นคลังแล้วตอบ ไม่ใช้ Gemini Live (soniox.mjs)
      // เปิดเมื่อเลือก Soniox ในเมนูหู หรือเลือกเสียง Soniox ("sx:<ชื่อ>", "sx:random") ส่งข้อความชนิดเดิม (user_text, sources, speech, audio)
      // ต่อ Soniox ไม่ได้ = ใช้ระบบเดิมด้านล่าง
      const openSoniox = async () => {
        // ปาก: เลือกเสียง Paxa/ElevenLabs ในเมนูเสียง = ใช้เสียงนั้น ไม่งั้นเสียง Soniox
        // (5 ธ.ค. 2569 เสียง Soniox อ่าน "ต้นหน" เป็น "ต้นเหิน" ไม่แน่นอนทุกรอบ Paxa อ่านถูกทั้ง 3 ประโยคที่เจ้าของฟัง)
        const otherMouth = String(msg.voice).startsWith("sx:") ? null : paxaVoice;
        const sxVoice = sonioxVoiceFrom(msg.voice);
        const mouthName = !otherMouth ? `Soniox ${sxVoice}` : isElevenVoice(otherMouth) ? "ElevenLabs" : `Paxa ${otherMouth}`;
        const sxSpeaker = otherMouth ? speaker : sonioxGender(sxVoice);
        const history = [];
        let tail = Promise.resolve();
        // เสียงชิ้นแรกมากับข้อความคำตอบ ("speech") ชิ้นต่อไปเป็น "audio" เล่นต่อกันระหว่างที่ Soniox ยังสร้าง
        const speak = (text) => {
          // Paxa/ElevenLabs: แบ่งช่วงเหมือนคำตอบ Haiku ในระบบเดิม (speakAll) แต่รอจนครบ คำถามถัดไปจึงไม่ซ้อน
          if (otherMouth) return Promise.all(splitForSpeech(text, 60, 400).map((part) => speakPaxa(part, true)));
          let first = true;
          return sonioxSpeak({
            apiKey: config.sonioxApiKey,
            text: sayWords(text).replace(/[๐-๙]/g, (d) => d.charCodeAt(0) - 0x0e50), // เลขไทยในคำตอบเว็บ -> เลขอารบิกแบบที่ Soniox อ่านมาตลอด
            voice: sxVoice,
            lang: lang || "th",
            onAudio: (pcm) => {
              const chunks = pcmChunks(pcm);
              if (first) send({ type: "speech", text, restore: false, chunks });
              else chunks.forEach((data) => send({ type: "audio", data }));
              first = false;
            },
          }).catch((e) => {
            console.error("soniox voice failed:", e.message);
            if (first) send({ type: "bot_text", text, restore: false });
            send({ type: "error", message: "เสียงพูดขัดข้อง อ่านคำตอบบนจอได้เลยครับ" });
          });
        };
        const answer = async (question) => {
          send({ type: "searching" });
          try {
            const found = await searchTeachings(await toThaiQuery(await standaloneQuestion(question, history, chat)), mode);
            const { text, cites } = await haikuAnswer(mode, withHistory(question, history), found, length, sxSpeaker, lang, true);
            console.log(`soniox ${mouthName}: ถาม ${question.slice(0, 120)} | ที่มา ${cites.length}`);
            if (cites.length) send({ type: "sources", items: cites });
            history.push({ q: question, a: text });
            history.splice(0, history.length - 2);
            await speak(text);
          } catch (e) {
            console.error("soniox answer failed:", e.message);
            send({ type: "error", message: "ค้นหรือเรียบเรียงคำตอบไม่สำเร็จ ลองถามใหม่อีกครั้งครับ" });
          }
        };
        // ตอบทีละคำถามตามลำดับ (ถามซ้อนระหว่างตอบ: คำถามใหม่รอคิว)
        const ask = (question) => (tail = tail.then(() => answer(question)));
        try {
          const ear = await createSonioxEar({
            apiKey: config.sonioxApiKey,
            lang,
            terms: [...LAB_VOCAB, ...Object.keys(pronounceWords())].slice(0, 300),
            onText: (text) => {
              handleUserText(text);
              ask(text);
            },
            onError: (why) => {
              console.error("soniox ear:", why);
              send({ type: "error", message: "หู Soniox ขัดข้อง พิมพ์ถามแทนได้" });
            },
          });
          session = { sendAudio: ear.feed, sendText: ask, utteranceEnd: ear.finish, activity() {}, close: ear.close };
          changeLength = async (level) => {
            length = level; // ใช้กับคำตอบถัดไป
            send({ type: "length", length });
          };
          console.log(`soniox: ${mouthName}`);
          send({ type: "ready", voice: mouthName, ear: "Soniox", length, mode });
          // บอกเสียงที่ใช้จริงเป็นบรรทัดระบบ (Soniox สุ่มได้) ช่วงทดลอง
          send({ type: "error", message: otherMouth ? `หู Soniox · เสียง ${mouthName}` : `ทดลองเสียง Soniox: ${sxVoice} (${sxSpeaker === "female" ? "หญิง" : "ชาย"})` });
          return true;
        } catch (e) {
          console.error("soniox connect failed, using Gemini:", e.message);
          return false;
        }
      };
      const wantSoniox = msg.ear === "soniox" || String(msg.voice).startsWith("sx:");
      if (wantSoniox && mode === "dhamma" && isOwner && config.sonioxApiKey && compose && searchTeachings && !useFake && !pair && (await openSoniox())) return;
      if (wantSoniox) send({ type: "error", message: "ครั้งนี้ใช้ Gemini แทน Soniox (Soniox ใช้ได้เฉพาะโหมดถามธรรมะ ด้วยรหัสเจ้าของ)" });
      const buildPrompt = async () => pair
        ? interpretPrompt(...pair) + geminiSpeakerRule(speaker)
        : (mode === "nova"
          ? NOVA_PROMPT + todayTh() + lengthNote()
          : mode === "search"
          ? SEARCH_PROMPT + todayTh() + lengthNote()
          : haiku
            ? READERS[mode]
            : voiceCounselPrompt(await readPrompt("counsel")) + (searchTeachings ? COUNSEL_RULES : "") + lengthNote()) +
        geminiSpeakerRule(speaker) +
        geminiLanguageRule(lang);
      let systemPrompt = await buildPrompt();
      const search = !pair && searchTeachings && ((query) => runTool(mode, query, send, { haiku, onAnswer, length, speaker, lang }));
      // หน้า NOVA: อ่านลิงก์และไฟล์ที่แนบ ผลให้ Gemini อ่านออกเสียง (เปลี่ยนคำที่อ่านผิดก่อน)
      // log: ดูย้อนหลังได้ว่า NOVA อ่านอะไร (docker logs counsel-pwa | grep nova:)
      const reading = async (what, job) => {
        send({ type: "reading" });
        console.log(`nova: ${what}`);
        return sayWords(await job());
      };
      const novaTools =
        mode === "nova" && links
          ? [
              { declaration: READ_LINK_TOOL, run: (a) => reading(`read_link ${String(a.url || "").slice(0, 200)}`, () => links.readLink(a)) },
              {
                declaration: READ_FILE_TOOL,
                run: (a) => (attached ? reading(`read_file ${attached.name}`, () => links.readFile(attached, a.question)) : "ผู้ใช้ยังไม่ได้แนบไฟล์ บอกให้กดปุ่ม + ข้างช่องพิมพ์แล้วเลือกแนบไฟล์"),
              },
            ]
          : [];
      const callbacks = {
        onAudio: (data) => paxaVoice || toolSpoke || send({ type: "audio", data }),
        onUserText: (text) => {
          toolSpoke = false; // ผู้ใช้เริ่มเทิร์นใหม่ (เทิร์นก่อนอาจถูกแทรกจนไม่มี turnComplete)
          handleUserText(text);
        },
        // หู ElevenLabs ส่งข้อความเอง (ไม่มีคำถอดเสียงจาก Gemini)
        onUserTurnFromText: () => {
          toolSpoke = false;
        },
        onBotText: (text) => {
          if (!paxaVoice) return toolSpoke || send({ type: "bot_text", text }); // คำตอบ Haiku มากับ "speech" แล้ว
          if (!toolSpoke) chunker.push(text); // ข้อความไปกับเสียง Paxa ใน "speech"
        },
        onTurnComplete: () => {
          if (!paxaVoice) return void (toolSpoke = false);
          if (toolSpoke) chunker.reset();
          else chunker.end();
          toolSpoke = false;
        },
        onInterrupted: () => {
          generation++;
          toolSpoke = false;
          chunker.reset();
          send({ type: "interrupted" });
        },
        onClose: (reason) => {
          session = null;
          if (swapping) return void openSession().finally(() => (swapping = false)); // ความยาวใหม่: ต่อด้วย prompt ใหม่
          // Gemini ปิด session เอง (หมดเวลา เครือข่าย) ระหว่างที่ผู้ใช้ยังเปิดหน้าอยู่: ต่อใหม่ให้เอง ไม่ต้องกดเริ่มอีก
          if (geminiKeys.noteError(reason)) reconnects = 0; // โควตาฟรีหมด: ต่อใหม่ด้วยคีย์เสียเงิน
          if (ws.readyState === ws.OPEN && reconnects < 3) {
            reconnects++;
            console.error(`gemini closed (${reason}), reconnect ${reconnects}`);
            send({ type: "reconnecting" });
            setTimeout(openSession, 1000);
          } else {
            send({ type: "closed", reason });
          }
        },
      };
      if (mode === "search" || mode === "nova") {
        rescue = rescueSilentSearch(callbacks, {
          ask: (q) => thailand.ask(q),
          sendText: (t) => session?.sendText(t),
          onSearching: () => send({ type: "searching" }),
          log: (line) => console.log(line),
        });
      }
      let reconnects = 0;
      const openSession = async () => {
        if (ws.readyState !== ws.OPEN) return;
        try {
          session = useFake
            ? createFakeProvider(callbacks)
            : await connectGeminiLive({
                config: { ...config, voice, geminiApiKey: geminiKeys.current() },
                systemPrompt,
                callbacks,
                searchTeachings: search,
                tools: novaTools,
                googleSearch: mode === "nova" || mode === "search",
                manualTurns: !!pair,
              });
          newUserTurn = callbacks.onUserTurnFromText;
          const voiceLabel = !paxaVoice ? voice : isElevenVoice(paxaVoice) ? "ElevenLabs" : `Paxa ${paxaVoice}`;
          send({ type: "ready", voice: voiceLabel, ear: elevenEar ? "ElevenLabs" : "Gemini", length, mode });
        } catch (e) {
          if (geminiKeys.noteError(e.message)) return openSession(); // โควตาฟรีหมด: ลองคีย์เสียเงินทันที
          send({ type: "error", message: `เชื่อมต่อไม่สำเร็จ: ${e.message}` });
        }
      };
      changeLength = async (level) => {
        length = level; // Haiku ใช้ค่าใหม่ตอนตอบครั้งถัดไป
        const next = await buildPrompt();
        send({ type: "length", length });
        if (next === systemPrompt || !session || swapping) return;
        // Gemini เขียนคำตอบเอง กติกาความยาวอยู่ใน prompt: ต่อ session ใหม่ (บริบทการคุยของ Gemini เริ่มใหม่)
        systemPrompt = next;
        swapping = true;
        reconnects = 0;
        session.close();
      };
      await openSession();
      return;
    }

    if (msg.type === "file") {
      // ปุ่ม + บนหน้า NOVA: เก็บไฟล์ไว้ให้ read_file อ่านเมื่อผู้ใช้ถาม (ไฟล์ล่าสุดไฟล์เดียว)
      if (!novaMode) return send({ type: "error", message: "แนบไฟล์ได้เฉพาะหน้า NOVA" });
      const data = String(msg.data || "");
      if (!data || data.length > (MAX_FILE * 4) / 3 + 4) return send({ type: "error", message: "ไฟล์ว่างหรือใหญ่เกิน 10 MB" });
      attached = { name: String(msg.name || "file").slice(0, 120), mime: String(msg.mime || "").slice(0, 100), data };
      console.log(`แนบไฟล์: ${attached.name} (${attached.mime || "?"}, ${Math.round((data.length * 3) / 4 / 1024)} KB)`);
      return send({ type: "file_ok", name: attached.name });
    }

    if (msg.type === "speaker_check") {
      // ติ๊ก/เลิกติ๊ก "เฉพาะคนที่จำ" ระหว่างคุย มีผลประโยคถัดไป
      return send({ type: "speaker_check", on: await setSpeakerCheck(msg.on === true) });
    }

    if (msg.type === "length") {
      // ปรับความยาวคำตอบระหว่างคุย มีผลคำตอบถัดไป (เจ้าของแจ้ง 4 ธ.ค. 69 ว่าปรับแล้วไม่ทำงาน เพราะล็อกไว้ตอนคุย)
      return changeLength?.(Math.min(5, Math.max(1, Math.round(Number(msg.length) || 2))));
    }

    if (msg.type === "followups") {
      // หน้าเว็บขอคำถามต่อเนื่อง 3 ข้อหลังผู้ใช้ถาม (ไม่เกิน 40 ครั้งต่อการเชื่อมต่อ กันค่าใช้จ่าย)
      if (followAsked++ >= 40) return;
      const question = String(msg.question || "").slice(0, 500);
      const items = await followups(question, { mode: chatMode, lang: langOf(msg.lang) || lang, answer: msg.answer, first: msg.first });
      return items.length ? send({ type: "followups", items, question }) : undefined;
    }

    if (!session) return swapping ? undefined : send({ type: "error", message: "ยังไม่ได้เชื่อมต่อกับโมเดล" });

    if (msg.type === "audio" && typeof msg.data === "string") {
      if (!elevenEar) return speakerOn ? speakerGate.feed(msg.data) : session.sendAudio(msg.data);
      if (utterBytes < MAX_UTTER_BYTES) {
        const chunk = Buffer.from(msg.data, "base64");
        utter.push(chunk);
        utterBytes += chunk.length;
      }
    } else if ((msg.type === "utterance_start" || msg.type === "utterance_end") && interpreting) {
      // แปลสด: หน้าเว็บบอกว่าเริ่มพูด/พูดจบ (เงียบ 0.5 วินาที) แปลทันทีไม่รอ VAD ของ Google
      session.activity(msg.type === "utterance_start");
    } else if ((msg.type === "utterance_start" || msg.type === "utterance_end") && speakerOn && !elevenEar) {
      // เฉพาะคนที่จำเสียง: ต้นประโยคเก็บไว้ตรวจลายเสียงก่อนส่งให้ Gemini
      if (msg.type === "utterance_start") speakerGate.start();
      else speakerGate.end();
    } else if (msg.type === "utterance_end" && session.utteranceEnd) {
      session.utteranceEnd(); // หู Soniox: พูดจบ -> ขอคำถามที่ฟังได้ทั้งหมด
    } else if (msg.type === "utterance_end" && elevenEar) {
      // จบประโยค: ถอดด้วย ElevenLabs แล้วส่งเป็นข้อความให้ Gemini (สั้นกว่าครึ่งวินาทีถือว่าเป็นเสียงรบกวน)
      const pcm = Buffer.concat(utter);
      utter = [];
      utterBytes = 0;
      if (pcm.length < 16_000) return;
      if (speakerOn) {
        // ยืนยันผู้พูดก่อนเสียค่าถอดเสียง (เหมือน NOVA บน PC)
        const who = await voiceprints.check(pcm).catch(() => ({ ok: true, score: 0, name: "" }));
        console.log(`nova voice ${who.score.toFixed(2)} (${who.name || "-"}) -> ${who.ok ? "accepted" : "unknown voice, ignored"}`);
        if (!who.ok) return;
        if (who.name) send({ type: "speaker", name: who.name });
      }
      try {
        const { text } = await lab.ears.eleven(pcmToWav(pcm, 16000), null, lang);
        if (!text || !session) return;
        newUserTurn();
        handleUserText(text);
        session.sendText(text);
      } catch (e) {
        console.error("eleven ear failed:", e.message);
        send({ type: "error", message: "หู ElevenLabs ฟังไม่สำเร็จ พูดใหม่อีกครั้ง หรือพิมพ์แทนได้" });
      }
    } else if (msg.type === "text" && typeof msg.text === "string") {
      const text = msg.text.slice(0, 1000);
      if (hasCrisisSignal(text)) {
        send({ type: "crisis", text: crisisText });
        return;
      }
      rescue?.typed(text);
      session.sendText(text);
    }
  });

  ws.on("close", () => {
    clearTimeout(guestTimer);
    clearInterval(keepAlive);
    session?.close();
    session = null;
  });
});

server.listen(config.port, () => {
  console.log(`counsel-pwa listening on ${config.port}${useFake ? " (fake provider)" : ""}${searchTeachings ? " + teachings search" : ""}`);
});
