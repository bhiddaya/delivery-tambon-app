// หน้า PWA: ส่งเสียงไมค์ขึ้นเซิร์ฟเวอร์ และเล่นเสียงตอบกลับ 24kHz
// ใช้ ScriptProcessor เพื่อให้เรียบง่ายในขั้นแรก ควรย้ายไป AudioWorklet ภายหลัง

import { TEXT } from "/texts.js";
import { makeUnsay } from "/unsay.js";
import { detectLanguage } from "/language.js";
import { setupPwa } from "/pwa.js";
import { setupQuestionHint, setupGreetingMarquee } from "/question-hint.js";
let unsay = (text) => String(text);

const $ = (id) => document.getElementById(id);
const logEl = $("log");
const statusEl = $("status");
const talkEl = $("talk");
const startBtns = [...document.querySelectorAll("button.start")];
const stopBtn = $("stop");
const tokenIn = $("token");
const voiceSel = $("voice");
const langSel = $("lang");
const textIn = $("text");
const orbEl = $("orb");
setupQuestionHint(textIn);
const greetingMarquee = setupGreetingMarquee($("heroTitle"));
// รูปคู่ 5 ชาติสลับกันบนหน้าแรก (เจ้าของขอ 4 ธ.ค. 69) เริ่มที่ภาษาหน้าจอ เปลี่ยนทุก 4.5 วินาที
const heroSlides = [...document.querySelectorAll(".hero-slides img")];
let slideAt = 0;
function showSlide(i) {
  if (!heroSlides.length) return;
  heroSlides[slideAt].classList.remove("on");
  slideAt = (i + heroSlides.length) % heroSlides.length;
  heroSlides[slideAt].classList.add("on");
}
if (!matchMedia("(prefers-reduced-motion: reduce)").matches) setInterval(() => showSlide(slideAt + 1), 4500);

// หน้า /nova: หน้าเดียวกันแต่แสดงแบบ NOVA ใช้รหัสเจ้าของ (เก็บแยกจากรหัสเชิญ) เสียงเริ่มต้น Charon เหมือน NOVA บนเครื่อง
const IS_NOVA = location.pathname.replace(/\/$/, "") === "/nova";
const KEYS = IS_NOVA
  ? { token: "ownerToken", voice: "novaVoice", ear: "novaEar", length: "novaLength", lang: "novaLang", langA: "novaLangA", langB: "novaLangB", speed: "novaSpeed" }
  : { token: "token", voice: "voice", ear: "ear", length: "length", lang: "lang", langA: "langA", langB: "langB", speed: "speed" };
if (IS_NOVA) {
  // หน้า NOVA: 3 บรรทัด แปลสด / สนทนาปรึกษาปัญหาชีวิต / สนทนาธรรมะ เรียงเป็นคอลัมน์
  const NOVA_MODES = ["search", "counsel", "dhamma", "interpret"];
  const startHost = startBtns[0].parentElement;
  for (const m of NOVA_MODES) startHost.appendChild(startBtns.find((b) => b.dataset.mode === m));
  startBtns.forEach((b) => {
    b.hidden = !NOVA_MODES.includes(b.dataset.mode);
    b.style.flex = "none";
  });
  startBtns.find((b) => b.dataset.mode === "counsel").querySelector('.mode-title').dataset.t = "novaCounsel";
  startBtns.find((b) => b.dataset.mode === "dhamma").querySelector('.mode-title').dataset.t = "novaDhamma";
  // หน้า NOVA ไม่มีปุ่ม "ตอบไม่ถูก": รายงานถูกเก็บไว้เฉย ๆ ไม่มีระบบนำไปแก้เอง (เจ้าของให้เอาออก 25 พ.ย. 2569)
  for (const el of [$("wrong"), $("wrongFile"), document.querySelector('label[for="wrongFile"]')]) el.hidden = true;
  orbEl.hidden = false;
  orbEl.className = "idle";
} else {
  for (const el of [$("wrong"), $("wrongFile"), document.querySelector('label[for="wrongFile"]'), $("crisisHint")]) el.hidden = false;
}

// ภาษาสนทนาที่เลือก -> ส่งให้เซิร์ฟเวอร์ (Gemini และ Haiku ตอบภาษานั้น) และเลือกตัวหนังสือบนหน้า: ไทย = ไทย, อื่น ๆ = อังกฤษ
// ครั้งแรกดูจากภาษาของเครื่อง: เครื่องภาษาไทย = ไทย, ภาษาที่มีในรายการ = ภาษานั้น, นอกนั้น = อัตโนมัติ
const deviceLang = (navigator.language || "").slice(0, 2).toLowerCase();
let ui = "th";
let pwaUI = null;
let autoUi = deviceLang;
// เริ่มที่ค้นหาทั่วไทย ตรงกับช่องถามและปุ่มหน้าแรก (1 ธ.ค. 2569 เจ้าของถาม "ร้านอาหารใกล้ฉัน" โดยไม่เลือกหัวข้อ
// แล้วได้คำตอบแบบปรึกษาปัญหาชีวิต เพราะเดิมเริ่มที่โหมดปรึกษา)
let selectedMode = "search";
let pendingText = "";
let starting = false;
let sessionReady = false;
let controlsReady = false;
const t = (key, ...args) => {
  const v = TEXT[ui]?.[key] ?? TEXT.en[key] ?? TEXT.th[key];
  return typeof v === "function" ? v(...args) : v;
};
const modeName = (mode) => t({ nova: "novaMode", interpret: "interpretMode" }[mode] || mode);
function applyTexts() {
  const selected = langSel.value === "auto" ? autoUi : langSel.value;
  ui = TEXT[selected] ? selected : "en";
  document.documentElement.lang = ui;
  $("appManifest").href = IS_NOVA ? "/manifest-thai.webmanifest" : "/manifest.json";
  document.querySelectorAll("[data-t]").forEach((el) => (el.textContent = t(el.dataset.t)));
  greetingMarquee.refresh(ui === "th");
  showSlide(Math.max(0, heroSlides.findIndex((img) => img.dataset.lang === ui)));
  document.querySelectorAll("[data-tp]").forEach((el) => (el.placeholder = t(el.dataset.tp)));
  document.querySelectorAll("[data-tl]").forEach((el) => (el.label = t(el.dataset.tl)));
  document.querySelectorAll("[data-ta]").forEach((el) => el.setAttribute("aria-label", t(el.dataset.ta)));
  if (controlsReady) { syncLanguageVoice(); refreshCommunication(); }
  document.title = IS_NOVA && ui === "th" ? "JARVIS NOVA ไทย" : IS_NOVA ? "NOVA WEB" : t("title");
  if (IS_NOVA) {
    $("title").textContent = ["hi", "th"].includes(ui) ? "JARVIS NOVA" : "NOVA";
    $("tokenLabel").textContent = t("ownerCode");
    $("crisisHint").hidden = true; // หน้า NOVA ไม่แสดงบรรทัดเบอร์ฉุกเฉินท้ายหน้า (เจ้าของเลือก 26 พ.ย. 2569) หน้าปรึกษาทั่วไปยังแสดงอยู่
  }
  if (!ws) statusEl.textContent = (navigator.onLine ? "" : t("pwaOffline"));
  $("offlineNotice").hidden = navigator.onLine;
  pwaUI?.refresh();
  document.querySelector('meta[name="theme-color"]').content = getComputedStyle(document.documentElement).getPropertyValue('--accent').trim();
}
function followSpokenLanguage(text) {
  if (langSel.value !== "auto" || curMode === "interpret") return;
  const detected = detectLanguage(text, ui);
  const next = TEXT[detected] ? detected : "en";
  if (next !== ui) {
    autoUi = next;
    applyTexts();
  }
}
langSel.onchange = () => {
  try {
    localStorage.setItem(KEYS.lang, langSel.value);
  } catch {}
  applyTexts();
};

let ws = null;
let curMode = "";
let micCtx = null;
let micStream = null;
let proc = null;
let playCtx = null;
let playOut = null; // ทางออกเสียงเล่น: ขยายเสียงแล้วให้ compressor กันเสียงแตก
let nextTime = 0;
let sources = [];

// บันทึกคำตอบลงมือถือ: เก็บเสียง (base64 PCM 24kHz) ข้อความ และที่มาของแต่ละคำตอบไว้ในหน้านี้เท่านั้น ไม่ส่งไปเซิร์ฟเวอร์
const newReply = (question = "") => ({ question, answer: "", textParts: [], sources: [], pcm: [] });
let curReply = newReply();
let followTimer = 0; // คำตอบหยุดมา 3 วินาที = จบแล้ว จึงขอคำถามต่อเนื่อง
let lastReply = null;
const hasContent = (r) => !!r && (r.answer.trim() !== "" || r.pcm.length > 0);
function startReply(question) {
  if (hasContent(curReply)) lastReply = curReply;
  curReply = newReply(question);
}
function appendAnswer(text, restore = false) {
  const last = curReply.textParts.at(-1);
  if (restore && last?.restore) last.text += text;
  else curReply.textParts.push({ text, restore });
  curReply.answer = curReply.textParts.map((p) => p.restore ? unsay(p.text) : p.text).join("");
  $("saveReply").disabled = !hasContent(curReply);
  clearTimeout(followTimer);
  followTimer = setTimeout(askFollowups, 3000);
}

const readStore = (key) => {
  try {
    return localStorage.getItem(key);
  } catch {
    return null;
  }
};
const hasLang = (code) => [...langSel.options].some((o) => o.value === code);
const savedLang = readStore(KEYS.lang);
const urlLang = new URLSearchParams(location.search).get("lang");
langSel.value = hasLang(urlLang) ? urlLang : hasLang(savedLang) ? savedLang : hasLang(deviceLang) ? deviceLang : "auto";
applyTexts();
// แปลสด: สองช่องภาษาใช้รายการเดียวกับช่องภาษาด้านบน (ไม่มี อัตโนมัติ) ค่าเริ่มต้น ไทย ⇄ อังกฤษ
const pairSels = [$("langA"), $("langB")];
pairSels.forEach((sel, i) => {
  for (const o of langSel.options) if (o.value !== "auto") sel.append(new Option(o.text, o.value));
  const saved = readStore(i ? KEYS.langB : KEYS.langA);
  sel.value = hasLang(saved) && saved !== "auto" ? saved : i ? "en" : "th";
});
// ลิงก์จากริชเมนู LINE: /?mode=counsel | dhamma | interpret เหลือปุ่มของโหมดนั้นปุ่มเดียว (รหัสเชิญไม่ใส่ทาง URL)
// ทุกโหมดที่มีปุ่มบนหน้า (รวมโหมดที่เพิ่มทีหลัง) มีลิงก์ของตัวเองให้ริชเมนูใช้ทันที: /?mode=<data-mode> (docs/line-richmenu-links.md)
const DEEP_MODES = startBtns.map((b) => b.dataset.mode).filter((m) => m !== "nova");
const deepMode = new URLSearchParams(location.search).get("mode");
// หน้า NOVA ด้วย: เมนูลัดตอนกดค้างไอคอนแอป (manifest shortcuts) เปิด /nova?app=thai&mode=<โหมด>
if (DEEP_MODES.includes(deepMode)) startBtns.forEach((b) => (b.hidden = b.dataset.mode !== deepMode));
tokenIn.value = readStore(KEYS.token) || "";
// เครื่องนี้: ผู้ใช้ที่ไม่มีรหัส เซิร์ฟเวอร์นับจำนวนครั้งต่อเครื่องต่อวัน (เก็บไม่ได้ = นับตาม IP แทน)
const deviceId = () => {
  try {
    let id = localStorage.getItem("deviceId");
    if (!id) localStorage.setItem("deviceId", (id = crypto.randomUUID()));
    return id;
  } catch {
    return "";
  }
};
const savedVoice = readStore(KEYS.voice);

// ความเร็วพูด 0.7-1.2 เท่า: ใช้กับเสียง Paxa และ ElevenLabs เสียงของ Gemini ปรับไม่ได้ จึงปิดแถบและบอกไว้
const speedIn = $("speed");
const GEMINI_VOICES = new Set([...voiceSel.querySelectorAll('optgroup[data-tl^="g"] option')].map((o) => o.value));
const savedSpeed = Number(readStore(KEYS.speed));
if (savedSpeed >= 0.7 && savedSpeed <= 1.2) speedIn.value = String(savedSpeed);
function updateSpeed() {
  const gemini = GEMINI_VOICES.has(voiceSel.value);
  speedIn.disabled = gemini || !!ws; // ตั้งตอนเริ่มเท่านั้น เหมือนเสียงและความยาว
  $("speedNote").hidden = !gemini;
  $("speedVal").textContent = gemini ? "—" : `${Number(speedIn.value).toFixed(2)}×`;
}
speedIn.oninput = () => {
  updateSpeed();
  try {
    localStorage.setItem(KEYS.speed, speedIn.value);
  } catch {}
};
voiceSel.addEventListener("change", updateSpeed);
if (/^[1-5]$/.test(readStore(KEYS.length) || "")) $("length").value = readStore(KEYS.length);
// ความยาวคำตอบเปลี่ยนได้ระหว่างคุย (เจ้าของแจ้ง 4 ธ.ค. 69 ว่าปรับแล้วไม่ทำงาน): บอกเซิร์ฟเวอร์ทันที มีผลคำตอบถัดไป
$("length").onchange = () => {
  try { localStorage.setItem(KEYS.length, $("length").value); } catch {}
  if (ws && sessionReady && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({ type: "length", length: Number($("length").value) }));
};
voiceSel.value = savedVoice || (IS_NOVA ? "Charon" : "Kore");
updateSpeed();

function syncLanguageVoice() {
  // Paxa supports Thai, English and Mandarin. Other languages keep multilingual voices.
  const supported = ["th", "en", "zh"].includes(ui);
  const paxa = voiceSel.querySelector('optgroup[data-tl="paxaGroup"]');
  if (paxa) {
    paxa.hidden = !supported;
    for (const option of paxa.querySelectorAll("option")) option.disabled = !supported;
    if (!supported && paxa.querySelector(`option[value="${CSS.escape(voiceSel.value)}"]`)) voiceSel.value = "Charon";
  }
  updateSpeed();
}

function refreshCommunication() {
  const busy = starting || (!!ws && !sessionReady);
  $("novaVoice").setAttribute("aria-busy", String(busy));
  for (const button of startBtns) {
    button.disabled = busy;
    button.classList.toggle("active", button.dataset.mode === selectedMode);
    button.setAttribute("aria-pressed", String(button.dataset.mode === selectedMode));
  }
}

async function ensurePlayback() {
  if (!playCtx) {
    playCtx = new AudioContext({ sampleRate: 24000 });
    playOut = playCtx.createGain();
    playOut.gain.value = 2.5;
    const comp = playCtx.createDynamicsCompressor();
    Object.assign(comp.threshold, { value: -6 });
    comp.knee.value = 6; comp.ratio.value = 12; comp.attack.value = 0.003; comp.release.value = 0.2;
    playOut.connect(comp); comp.connect(playCtx.destination);
  }
  await playCtx.resume();
}

// NOVA opens the topic list; choosing a topic starts voice in that user gesture.
async function beginVoiceConversation(mode) {
  if (starting || (ws && !sessionReady)) return false;
  if (ws && curMode !== mode) stop();
  selectedMode = mode;
  $("replyAudio").checked = true;
  if (conversationDialog.open) conversationDialog.close();
  refreshCommunication();
  if (!ws) return start(mode, { microphone: true });
  // The same topic can resume a text session without a second connection.
  starting = true;
  refreshCommunication();
  try {
    await ensurePlayback();
    if (!micStream && await askMic()) { startMic(); watchTalk(true); }
    return !!micStream;
  } catch (e) {
    addLine("sys", micHelp(e));
    return false;
  } finally {
    starting = false;
    refreshCommunication();
  }
}
$("replyAudio").onchange = async () => {
  if (!$("replyAudio").checked) { stopPlayback(true); return; }
  try { await ensurePlayback(); } catch (e) { $("replyAudio").checked = false; addLine("sys", micHelp(e)); }
};
$("fontSize").value = readStore("novaFontSize") || "normal";
$("showArtwork").checked = readStore("novaArtwork") !== "off";
function applyAppearance() {
  document.body.dataset.font = $("fontSize").value;
  document.body.dataset.artwork = $("showArtwork").checked ? "on" : "off";
  try { localStorage.setItem("novaFontSize", $("fontSize").value); localStorage.setItem("novaArtwork", document.body.dataset.artwork); } catch {}
}
$("fontSize").onchange = $("showArtwork").onchange = applyAppearance;
document.querySelector(".settings-link").onclick = () => { $("settingsPanel").open = true; };
const settingsDialog = $("settingsDialog");
const conversationDialog = $("conversationPanel");
const settingsTabs = [...settingsDialog.querySelectorAll('[data-settings-tab]')];
function selectSettingsTab(name, focus = false) {
  if (!settingsTabs.some(button => button.dataset.settingsTab === name)) name = "display";
  for (const button of settingsTabs) {
    const active = button.dataset.settingsTab === name;
    button.setAttribute("aria-selected", String(active));
    button.tabIndex = active ? 0 : -1;
    $(button.getAttribute("aria-controls")).hidden = !active;
    if (active && focus) button.focus();
  }
}
settingsTabs.forEach((button, index) => {
  button.onclick = () => selectSettingsTab(button.dataset.settingsTab);
  button.onkeydown = (event) => {
    const next = event.key === "ArrowRight" ? (index + 1) % settingsTabs.length
      : event.key === "ArrowLeft" ? (index + settingsTabs.length - 1) % settingsTabs.length
      : event.key === "Home" ? 0 : event.key === "End" ? settingsTabs.length - 1 : -1;
    if (next < 0) return;
    event.preventDefault();
    selectSettingsTab(settingsTabs[next].dataset.settingsTab, true);
  };
});
function openSettings(tab = "display") {
  selectSettingsTab(typeof tab === "string" ? tab : "display");
  if (conversationDialog.open) conversationDialog.close();
  $("settingsPanel").open = true;
  if (!settingsDialog.open) settingsDialog.showModal();
}
function openConversation() {
  if (settingsDialog.open) settingsDialog.close();
  if (!conversationDialog.open) conversationDialog.showModal();
}
document.querySelector(".settings-link").onclick = openSettings;
$("settingsButton").onclick = openSettings;
// เปิดจากเมนูลัด/ลิงก์โหมดเดียว (?mode=): กดปุ่ม NOVA แล้วเริ่มคุยโหมดนั้นเลย ไม่ต้องผ่านหน้าเลือกเรื่อง (เจ้าของสั่ง 5 ธ.ค. 2569)
$("novaVoice").onclick = () => (DEEP_MODES.includes(deepMode) ? beginVoiceConversation(deepMode) : openConversation());
$("settingsPanel").addEventListener("toggle", () => {
  if (!$("settingsPanel").open) return;
  if (!settingsDialog.open) openSettings($("accessPanel").open ? "access" : "display");
  if ($("accessPanel").open && !$("settings-view-access").hidden) tokenIn.focus();
});
settingsDialog.addEventListener("close", () => { $("settingsPanel").open = false; });
document.querySelectorAll("[data-close]").forEach((button) => {
  button.onclick = () => $(button.dataset.close).close();
});
applyAppearance();
controlsReady = true;
syncLanguageVoice(); refreshCommunication();

// หน้า NOVA: ยืนยันและแยกผู้พูด (เจ้าของสั่ง 30 พ.ย. 2569) จำเสียงคนละชื่อ ติ๊ก "เฉพาะคนที่จำ" แล้วเซิร์ฟเวอร์
// ตรวจลายเสียงต้นประโยคก่อนส่งให้ NOVA (voiceprints.mjs) เสียงทีวี คนแปลกหน้า เสียง NOVA เอง ไม่ถูกส่ง
// ลายเสียงบนเว็บแยกจาก NOVA บน PC (ไมค์มือถือกับไมค์ PC ให้เสียงต่างกัน)
const ENROLL_S = 12;
const voiceOnlyIn = $("voiceOnly");
$("voiceBox").hidden = !IS_NOVA;
voiceOnlyIn.checked = readStore("novaVoiceOnly") === "1";
let enrolling = false; // ระหว่างจำเสียง ไมค์ไม่ส่งเสียงให้ NOVA
async function loadPeople() {
  const token = tokenIn.value.trim();
  if (!IS_NOVA || !token) return;
  try {
    const res = await fetch("/api/voice/people", { headers: { authorization: `Bearer ${token}` } });
    if (!res.ok) return;
    const { people } = await res.json();
    $("voicePeople").textContent = t("voicePeople", people.join(", "));
    if (!people.length) voiceOnlyIn.checked = false;
  } catch {}
}
voiceOnlyIn.onchange = () => {
  try {
    localStorage.setItem("novaVoiceOnly", voiceOnlyIn.checked ? "1" : "0");
  } catch {}
  if (ws && ws.readyState === WebSocket.OPEN) ws.send(JSON.stringify({ type: "speaker_check", on: voiceOnlyIn.checked }));
};
$("voiceEnroll").onclick = async () => {
  const token = tokenIn.value.trim();
  if (!token) return addLine("sys", t("needOwner"));
  const name = (prompt(t("voiceName"), "") || "").trim();
  if (!name) return;
  if (!micStream && !(await askMic())) return;
  enrolling = true;
  $("voiceEnroll").disabled = true;
  const ctx = new AudioContext();
  const src = ctx.createMediaStreamSource(micStream);
  const rec = ctx.createScriptProcessor(4096, 1, 1);
  const mute = ctx.createGain();
  mute.gain.value = 0;
  const parts = [];
  rec.onaudioprocess = (ev) => parts.push(downsample(ev.inputBuffer.getChannelData(0), ctx.sampleRate, 16000));
  src.connect(rec);
  rec.connect(mute);
  mute.connect(ctx.destination);
  for (let s = ENROLL_S; s > 0; s--) {
    statusEl.textContent = t("voiceRec", name, s);
    await new Promise((r) => setTimeout(r, 1000));
  }
  rec.disconnect();
  src.disconnect();
  ctx.close();
  enrolling = false;
  $("voiceEnroll").disabled = false;
  statusEl.textContent = ws || navigator.onLine ? "" : t("pwaOffline");
  const all = new Float32Array(parts.reduce((n, p) => n + p.length, 0));
  let at = 0;
  for (const p of parts) {
    all.set(p, at);
    at += p.length;
  }
  try {
    const res = await fetch("/api/voice/enroll", {
      method: "POST",
      headers: { authorization: `Bearer ${token}`, "content-type": "application/json" },
      body: JSON.stringify({ name, pcm: floatToPcm16Base64(all) }),
    });
    const out = await res.json().catch(() => ({}));
    if (!res.ok) return addLine("sys", t("voiceFail", out.error || res.status));
    if (!out.saved) return addLine("sys", t("voiceShort", Math.round(out.seconds * 10) / 10));
    addLine("sys", t("voiceSaved", name, out.people.join(", ")));
    $("voicePeople").textContent = t("voicePeople", out.people.join(", "));
    if (!voiceOnlyIn.checked) {
      voiceOnlyIn.checked = true;
      voiceOnlyIn.onchange();
    }
  } catch (e) {
    addLine("sys", t("voiceFail", e.message));
  }
};
tokenIn.addEventListener("change", loadPeople);
loadPeople();
let pendingWho = ""; // ชื่อคนพูด (จากลายเสียง) ใส่หน้าข้อความที่ได้ยินบรรทัดถัดไป
// เสียง Paxa Labs แสดงเฉพาะเมื่อเซิร์ฟเวอร์มี key
fetch("/config.json")
  .then((r) => r.json())
  .then(({ paxaVoices, elevenVoices, elevenEar, sonioxVoices, sonioxEar, pronounce }) => {
    unsay = makeUnsay(pronounce);
    const addGroup = (key, voices) => {
      const ids = Object.keys(voices || {});
      if (!ids.length) return;
      const group = document.createElement("optgroup");
      group.dataset.tl = key; // เปลี่ยนภาษาแล้วป้ายกลุ่มเปลี่ยนตาม
      group.label = t(key);
      for (const id of ids) group.append(new Option(voices[id], id));
      voiceSel.append(group);
      if (savedVoice && voices[savedVoice]) voiceSel.value = savedVoice;
    };
    addGroup("paxaGroup", paxaVoices);
    addGroup("elevenGroup", elevenVoices);
    addGroup("sonioxGroup", sonioxVoices);
    syncLanguageVoice();
    updateSpeed(); // เสียงที่บันทึกไว้อาจเป็น Paxa/ElevenLabs ที่เพิ่งโหลดมา
    if (elevenEar || sonioxEar) {
      $("earBox").hidden = false;
      $("ear").value = readStore(KEYS.ear) || "gemini";
    }
  })
  .catch(() => {});

// ข้อความภาษาไทย (เจ้าของสั่ง 5 ธ.ค. 2569 "ให้ใช้เลขไทยทั้งหมด" "แต่ละข้อให้ขึ้นบรรทัดใหม่"): ตัวเลขเป็นเลขไทย ข้อที่มีเลขกำกับขึ้นบรรทัดใหม่
// เสียง Paxa ส่งคำตอบมาทีละช่วงแล้วต่อด้วยช่องว่าง (case "speech") ข้อจึงมาต่อกันในบรรทัดเดียว
// ponytail: เลข+จุด+ช่องว่างกลางประโยค ("เล่ม ๙. ") ถูกขึ้นบรรทัดด้วย ยังไม่เจอในคำตอบจริง
const thaiList = (text) =>
  /[ก-๛]/.test(text)
    ? text.replace(/\d/g, (d) => String.fromCharCode(0x0e50 + Number(d))).replace(/([^\n])[^\S\n]+(?=[๑-๙][๐-๙]?[.)][^\S\n])/g, "$1\n")
    : text;

function addLine(kind, text, restore = false) {
  // คำถอดเสียงมาทีละไม่กี่คำ: ต่อท้ายกล่องเดิมของผู้พูดคนเดียวกัน ไม่แตกเป็นกล่องละคำ
  const last = logEl.lastElementChild;
  if ((kind === "bot" || kind === "user") && last?.className === kind && last.dataset.restore === String(restore)) {
    // รหัสอ้างอิงอาจมาแยกเป็นสองท่อน ("[P1," + " P5]") จึงลบหลังต่อข้อความแล้ว
    // คำถอดเสียงจีน/ญี่ปุ่นมาเป็นท่อนพร้อมช่องว่างแทรก ("很高 兴认识") ลบช่องว่างระหว่างอักษรจีน/ญี่ปุ่น
    last._rawText += text;
    last.textContent = (restore ? unsay(last._rawText) : last._rawText)
      .replace(/\s*\[[^\]]*?\b[SP]\d+[^\]]*\]/g, "")
      .replace(/([぀-ヿ㐀-鿿])\s+(?=[぀-ヿ㐀-鿿])/g, "$1")
      .replace(kind === "bot" ? /\*+/g : /$^/, ""); // คำถอดเสียงของ Gemini มี ** (ตัวหนา) ติดมา ไม่แสดง
    if (kind === "bot") last.textContent = thaiList(last.textContent);
    logEl.scrollTop = logEl.scrollHeight;
    return;
  }
  const p = document.createElement("p");
  p.className = kind;
  p.dataset.restore = String(restore);
  p._rawText = String(text);
  p.textContent = (restore ? unsay(text) : String(text)).replace(kind === "bot" ? /\*+/g : /$^/, "");
  if (kind === "bot" || kind === "src") p.textContent = thaiList(p.textContent);
  logEl.appendChild(p);
  logEl.scrollTop = logEl.scrollHeight;
}

function bytesToB64(bytes) {
  let bin = "";
  for (let i = 0; i < bytes.length; i += 0x8000) {
    bin += String.fromCharCode.apply(null, bytes.subarray(i, i + 0x8000));
  }
  return btoa(bin);
}

function b64ToBytes(b64) {
  const bin = atob(b64);
  const out = new Uint8Array(bin.length);
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i);
  return out;
}

function floatToPcm16Base64(f32) {
  const buf = new ArrayBuffer(f32.length * 2);
  const view = new DataView(buf);
  for (let i = 0; i < f32.length; i++) {
    const s = Math.max(-1, Math.min(1, f32[i]));
    view.setInt16(i * 2, s < 0 ? s * 0x8000 : s * 0x7fff, true);
  }
  return bytesToB64(new Uint8Array(buf));
}

function pcm16ToFloat32(bytes) {
  const view = new DataView(bytes.buffer, bytes.byteOffset, bytes.byteLength);
  const out = new Float32Array(bytes.byteLength / 2);
  for (let i = 0; i < out.length; i++) out[i] = view.getInt16(i * 2, true) / 32768;
  return out;
}

function downsample(input, inRate, outRate) {
  if (inRate === outRate) return input;
  const ratio = inRate / outRate;
  const out = new Float32Array(Math.floor(input.length / ratio));
  for (let i = 0; i < out.length; i++) out[i] = input[Math.floor(i * ratio)];
  return out;
}

// คืนเวลาที่ชิ้นนี้เริ่มเล่น (ใช้ให้ข้อความขึ้นพร้อมเสียง)
function playChunk(b64) {
  if (!playCtx || !$("replyAudio").checked) { lastAudioStart = 0; return 0; }
  const f32 = pcm16ToFloat32(b64ToBytes(b64));
  const buf = playCtx.createBuffer(1, f32.length, 24000);
  buf.copyToChannel(f32, 0);
  const src = playCtx.createBufferSource();
  src.buffer = buf;
  src.connect(playOut || playCtx.destination);
  // เสียงหมดคิวแล้ว: เผื่อ 0.1 วินาทีให้ชิ้นถัดไปที่มาช้าเล็กน้อยต่อได้ไม่สะดุด
  const t = nextTime > playCtx.currentTime ? nextTime : playCtx.currentTime + 0.1;
  src.start(t);
  nextTime = t + buf.duration;
  lastAudioStart = t;
  sources.push(src);
  src.onended = () => {
    sources = sources.filter((s) => s !== src);
  };
  return t;
}

// ผู้ช่วยกำลังพูดอยู่ไหม (tail = นับเลยเวลาจบเสียงไปอีกกี่วินาที)
const isSpeaking = (tail = 0) => !!playCtx && playCtx.currentTime < nextTime + tail;

// บอกผู้ใช้ตลอดว่าตอนนี้ฟังอยู่หรือพูดอยู่ จะได้รู้ว่าพูดต่อได้เลยโดยไม่ต้องกดอะไร
let talkTimer = null;
function watchTalk(on) {
  clearInterval(talkTimer);
  talkEl.textContent = "";
  if (IS_NOVA) orbEl.className = "idle";
  if (!on) return;
  talkTimer = setInterval(() => {
    const speaking = isSpeaking(0.5);
    talkEl.textContent = t(speaking ? "speaking" : "listening");
    if (IS_NOVA) orbEl.className = speaking ? "speaking" : "";
  }, 250);
}

// แสดงข้อความตอนที่เสียงช่วงนั้นเริ่มเล่น ไม่ใช่ตอนที่ข้อความมาถึง
let lastAudioStart = 0;
let textTimers = [];
function showAt(kind, text, when, restore = false) {
  const delay = playCtx ? Math.max(0, when - playCtx.currentTime) * 1000 : 0;
  if (delay < 30) return addLine(kind, text, restore);
  const timer = { render: () => addLine(kind, text, restore) };
  timer.id = setTimeout(() => {
    textTimers = textTimers.filter((x) => x !== timer);
    timer.render();
  }, delay);
  textTimers.push(timer);
}

function stopPlayback(flushText = false) {
  for (const s of sources) {
    try {
      s.stop();
    } catch {}
  }
  sources = [];
  nextTime = 0;
  for (const timer of textTimers) { clearTimeout(timer.id); if (flushText) timer.render(); }
  textTimers = [];
}

// เบราว์เซอร์ในแอป (LINE, Facebook, Instagram, Android WebView) มักไม่ให้ใช้ไมค์
const IN_APP = /Line\/|FBAN|FBAV|Instagram|; wv\)/i.test(navigator.userAgent);
// แบนเนอร์บนสุดเมื่อเปิดในแอป: Android กดแล้วเปิด Chrome ให้เลย, iPhone ต้องใช้เมนู ⋮ ของแอปเอง
if (IN_APP) {
  const isAndroid = /Android/i.test(navigator.userAgent);
  $("lineBanner").hidden = false;
  $("lineIos").hidden = isAndroid;
  $("lineOpen").onclick = () => {
    if (!isAndroid) return;
    const u = new URL(location.href);
    location.href = `intent://${u.host}${u.pathname}${u.search}#Intent;scheme=https;end`;
  };
}

// ขอไมค์ตอนกดปุ่ม (ในจังหวะที่ผู้ใช้กด) บางเบราว์เซอร์ปฏิเสธถ้าขอทีหลัง
async function askMic() {
  try {
    micStream = await navigator.mediaDevices.getUserMedia({
      audio: { channelCount: 1, echoCancellation: true, noiseSuppression: true },
    });
    return true;
  } catch (e) {
    micStream = null;
    addLine("sys", micHelp(e));
    return false;
  }
}

function micHelp(e) {
  const tail = t("micTail");
  if (IN_APP) return t("micInApp") + tail;
  if (e?.name === "NotAllowedError") return t("micDenied") + tail;
  if (e?.name === "NotFoundError") return t("micNone") + tail;
  return t("micFail", e?.message || e) + tail;
}

// ส่งเสียงเฉพาะตอนมีคนพูด (หลักเดียวกับ NOVA บน PC: speech_gate.py) Gemini คิดเงินทุกวินาทีที่ได้รับ รวมช่วงเงียบ
// ส่งเสียงก่อนเริ่มพูดสั้น ๆ (คำแรกไม่ขาด) และหลังหยุดพูด 1.2 วินาที (Gemini รู้ว่าพูดจบ)
// ช่วงเงียบส่งชิ้นเดียวทุก 10 วินาที กันการเชื่อมต่อถูกปิดเพราะเงียบ
// ponytail: ตัดสินจากความดังอย่างเดียว ถ้าเสียงพื้นห้องดังจนส่งตลอด ค่อยเปลี่ยนเป็นตัวจับเสียงพูดจริง
// peak 0.01 (เดิม 0.03): ไมค์โน้ตบุ๊กของเจ้าของพูดได้แค่ ~0.02 จนเสียงไม่ถึง Gemini ห้องเสียงดังใช้ 3 เท่าของเสียงพื้นห้องแทน
const GATE = { peak: 0.01, tailS: 1.2, leadChunks: 4, keepaliveS: 10 };
const gate = { lead: [], lastVoice: -Infinity, lastSent: -Infinity, floor: 0.01 };
function gateFeed(msg, peak, now) {
  const talking = now - gate.lastVoice <= GATE.tailS;
  let out;
  if (peak > Math.max(GATE.peak, gate.floor * 3)) {
    out = talking ? [] : gate.lead; // เริ่มพูด: ส่งเสียงก่อนหน้าไปก่อน
    gate.lead = [];
    gate.lastVoice = now;
    out.push(msg);
  } else if (talking) {
    out = [msg];
  } else {
    gate.floor = 0.95 * gate.floor + 0.05 * peak; // เรียนรู้เสียงพื้นห้องตอนเงียบ
    if (now - gate.lastSent < GATE.keepaliveS) {
      gate.lead.push(msg);
      if (gate.lead.length > GATE.leadChunks) gate.lead.shift();
      return [];
    }
    out = [msg];
  }
  gate.lastSent = now;
  return out;
}

// ไม่มีใครพูดนานเกิน 3 นาที: ตัดการเชื่อมต่อเอง ไม่เสียค่าใช้งานต่อ (เบราว์เซอร์ไม่ให้เว็บปิดแท็บตัวเอง)
const IDLE_LIMIT_S = 180;
let lastActivity = 0;
let idleTimer = null;
const touch = () => (lastActivity = performance.now() / 1000);
function checkIdle() {
  if (!ws) return;
  if (isSpeaking(0)) return touch();
  if (performance.now() / 1000 - Math.max(lastActivity, gate.lastVoice) > IDLE_LIMIT_S) {
    stop();
    addLine("sys", t("idle"));
  }
}

// ต่อไมค์ที่ได้จาก askMic() เข้ากับการส่งเสียงขึ้นเซิร์ฟเวอร์
function startMic() {
  micCtx = new AudioContext();
  const src = micCtx.createMediaStreamSource(micStream);
  proc = micCtx.createScriptProcessor(4096, 1, 1);
  const mute = micCtx.createGain();
  mute.gain.value = 0;
  proc.onaudioprocess = (ev) => {
    if (!ws || ws.readyState !== WebSocket.OPEN) return;
    // ระหว่างผู้ช่วยพูด (และอีกครึ่งวินาทีหลังจบ) ไม่ส่งเสียงไมค์ กันเสียงลำโพงย้อนเข้าไมค์
    // จนผู้ช่วยได้ยินตัวเองแล้วตอบวนหรือตัดคำตอบตัวเอง ponytail: พูดแทรกระหว่างผู้ช่วยพูดไม่ได้ ถ้าต้องการค่อยเพิ่มปุ่มหยุด
    // 0.8 วินาที (เดิม 0.5) เท่ากับ NOVA บน PC: ลำโพงทีวี/บลูทูธเล่นเสียงช้ากว่า (30 พ.ย. 2569)
    if (isSpeaking(0.8) || enrolling) return;
    const input = ev.inputBuffer.getChannelData(0);
    let peak = 0;
    for (let i = 0; i < input.length; i += 4) peak = Math.max(peak, Math.abs(input[i]));
    if (IS_NOVA) orbEl.style.setProperty("--lvl", Math.min(1, peak * 3).toFixed(2)); // วงกลมขยายตามเสียงผู้ใช้
    const msg = JSON.stringify({ type: "audio", data: floatToPcm16Base64(downsample(input, micCtx.sampleRate, 16000)) });
    const now = performance.now() / 1000;
    const out = gateFeed(msg, peak, now);
    // เริ่มพูด / จบประโยค (พ้นช่วงท้ายหลังหยุดพูด): บอกเซิร์ฟเวอร์
    // ใช้กับหู ElevenLabs ที่ถอดทีละประโยค และแปลสดที่บอก Gemini เองว่าพูดจบ (ไม่รอ VAD ของ Google)
    const talkingNow = now - gate.lastVoice <= GATE.tailS;
    if (!gate.wasTalking && talkingNow) ws.send(JSON.stringify({ type: "utterance_start" })); // ก่อนเสียงช่วงนั้น
    for (const m of out) ws.send(m);
    if (gate.wasTalking && !talkingNow) ws.send(JSON.stringify({ type: "utterance_end" }));
    gate.wasTalking = talkingNow;
  };
  src.connect(proc);
  proc.connect(mute);
  mute.connect(micCtx.destination);
}

function stopMic() {
  proc?.disconnect();
  micStream?.getTracks().forEach((t) => t.stop());
  micCtx?.close();
  proc = micStream = micCtx = null;
}

function handle(msg) {
  touch(); // มีอะไรเข้ามาจากเซิร์ฟเวอร์ = ยังคุยกันอยู่
  switch (msg.type) {
    case "ready":
      sessionReady = true;
      document.body.dataset.connected = "true";
      // Soniox สุ่มเสียงได้: แสดงชื่อเสียงที่เซิร์ฟเวอร์ใช้จริง ไม่ใช่ที่เลือกในเมนู
      statusEl.textContent = `${modeName(msg.mode)} · ${msg.ear === "Soniox" ? msg.voice : voiceSel.selectedOptions[0]?.text || msg.voice} · ${t("ready")}`;
      if (micStream && !proc) startMic(); // ต่อใหม่หลังหลุด: ไมค์ทำงานอยู่แล้ว ไม่ต้องต่อซ้ำ
      if (micStream) watchTalk(true);
      refreshCommunication();
      if (pendingText) { const text = pendingText; pendingText = ""; transmitText(text); }
      break;
    case "length":
      addLine("sys", `${t("lengthLabel")}: ${$("length").selectedOptions[0]?.text || msg.length}`);
      break;
    case "reconnecting":
      statusEl.textContent = t("reconnecting");
      break;
    case "audio":
      curReply.pcm.push(msg.data);
      $("saveReply").disabled = false;
      playChunk(msg.data);
      break;
    case "interrupted":
      stopPlayback();
      break;
    case "speaker":
      pendingWho = msg.name || "";
      break;
    case "speaker_check":
      if (!msg.on && voiceOnlyIn.checked) {
        voiceOnlyIn.checked = false;
        addLine("sys", t("voiceNeed"));
      }
      break;
    case "followups":
      showFollowups(msg.items || [], msg.question || "");
      break;
    case "user_text":
      followSpokenLanguage(msg.text);
      startReply(msg.text);
      if (pendingWho || logEl.lastElementChild?.className !== "me" || logEl.lastElementChild.textContent !== msg.text) {
        addLine("user", pendingWho ? `${pendingWho}: ${msg.text}` : msg.text);
      }
      pendingWho = "";
      break;
    case "bot_text":
      // เสียง Gemini: คำถอดเสียงมาพร้อมเสียงชิ้นล่าสุด ขึ้นข้อความตอนชิ้นนั้นเล่น
      appendAnswer(msg.text || "", msg.restore !== false);
      showAt("bot", msg.text, lastAudioStart, msg.restore !== false);
      break;
    case "speech": {
      // เสียง Paxa: ข้อความหนึ่งช่วงคู่กับเสียงของช่วงนั้น
      curReply.pcm.push(...(msg.chunks || []));
      const displayText = (curReply.answer ? " " : "") + (msg.text || "");
      appendAnswer(displayText, msg.restore === true);
      const starts = (msg.chunks || []).map(playChunk);
      showAt("bot", displayText, starts.length ? starts[0] : 0, msg.restore === true);
      break;
    }
    case "crisis":
      addLine("crisis", msg.text);
      break;
    case "searching":
      statusEl.textContent = t("searching");
      break;
    case "reading":
      statusEl.textContent = t("reading");
      break;
    case "file_ok":
      addLine("sys", t("fileSent", msg.name));
      if (!textIn.value.trim()) textIn.value = t("filePrefill");
      textIn.focus();
      break;
    case "sources":
      curReply.sources.push(...(msg.items || []));
      if (msg.items?.length) addLine("src", t("sourcesHead") + "\n" + msg.items.map((c, i) => `${i + 1}. ${c}`).join("\n"));
      statusEl.textContent = t("answering");
      break;
    case "error":
      addLine("sys", msg.message);
      break;
    case "closed":
      statusEl.textContent = t("closed");
      break;
  }
}

async function start(mode, { microphone = false } = {}) {
  if (starting || ws) return false;
  if (!navigator.onLine) {
    statusEl.textContent = t("pwaOffline");
    return false;
  }
  const token = tokenIn.value.trim();
  // หน้าทั่วไปไม่มีรหัสก็เริ่มได้ (ผู้เยี่ยมชม จำกัดครั้งต่อวัน) หน้า NOVA ต้องใช้รหัสเจ้าของ
  if (!token && IS_NOVA) {
    $("settingsPanel").open = true;
    $("accessPanel").open = true;
    tokenIn.focus();
    statusEl.textContent = t(IS_NOVA ? "needOwner" : "needToken");
    return false;
  }
  const [langA, langB] = pairSels.map((s) => s.value);
  if (mode === "interpret" && langA === langB) { $("settingsPanel").open = true; $("pairPanel").open = true; addLine("sys", t("sameLang")); return false; }
  try {
    localStorage.setItem(KEYS.langA, langA);
    localStorage.setItem(KEYS.langB, langB);
    localStorage.setItem(KEYS.token, token);
    localStorage.setItem(KEYS.voice, voiceSel.value);
    localStorage.setItem(KEYS.ear, $("ear").value);
    localStorage.setItem(KEYS.length, $("length").value);
  } catch {}

  // ปลดล็อกเสียงเล่นและขอไมค์ต้องเกิดจากการกดปุ่ม (ข้อกำหนดของ iOS และเบราว์เซอร์มือถือ)
  starting = true;
  startBtns.forEach((b) => (b.disabled = true));
  refreshCommunication();
  try {
    if (microphone || $("replyAudio").checked) await ensurePlayback();
    if (microphone) await askMic();
  } catch (e) {
    addLine("sys", micHelp(e));
    starting = false; stop(); return false;
  }

  voiceSel.disabled = true; // เสียงตั้งตอนเริ่มเท่านั้น ล็อกไว้ให้สิ่งที่เห็นตรงกับเสียงที่ได้ยิน
  $("ear").disabled = true;
  langSel.disabled = true;
  pairSels.forEach((s) => (s.disabled = true));
  stopBtn.disabled = false;
  statusEl.textContent = t("connecting");
  addLine("sys", t("started", modeName(mode)));
  if (mode === "interpret") addLine("sys", t("interpretHow", ...pairSels.map((s) => s.selectedOptions[0].text)));
  curMode = mode;
  startBtns.forEach(b => b.classList.toggle('active', b.dataset.mode === mode));
  const scheme = location.protocol === "https:" ? "wss" : "ws";
  ws = new WebSocket(`${scheme}://${location.host}/ws`);
  const ear = $("earBox").hidden ? "gemini" : $("ear").value;
  const length = Number($("length").value) || 2;
  const lang = langSel.value === "auto" ? null : langSel.value;
  const speed = GEMINI_VOICES.has(voiceSel.value) ? 1 : Number(speedIn.value);
  const speakerCheck = IS_NOVA && voiceOnlyIn.checked; // เฉพาะคนที่จำเสียง
  ws.onopen = () => ws.send(JSON.stringify({ type: "auth", token, mode, voice: voiceSel.value, ear, length, lang, langA, langB, speed, speakerCheck, device: deviceId() }));
  updateSpeed(); // ws มีแล้ว: ล็อกแถบความเร็วระหว่างคุย
  ws.onmessage = (e) => handle(JSON.parse(e.data));
  const socket = ws;
  ws.onclose = () => { if (ws === socket) stop(); };
  Object.assign(gate, { lead: [], lastVoice: -Infinity, lastSent: -Infinity, wasTalking: false });
  // แปลสด: เงียบ 0.5 วินาที = พูดจบ แปลทันที (โหมดอื่นรอ 1.2 วินาทีให้ VAD ของ Google เห็นว่าเงียบ)
  GATE.tailS = mode === "interpret" ? 0.5 : 1.2;
  touch();
  idleTimer = setInterval(checkIdle, 5000);
  starting = false;
  refreshCommunication();
  return true;
}

startBtns.forEach((b) => (b.onclick = () => beginVoiceConversation(b.dataset.mode)));
if (DEEP_MODES.includes(deepMode)) selectedMode = deepMode; // พิมพ์ถามก็เข้าโหมดของลิงก์/เมนูลัด
refreshCommunication();
// ลิงก์จากเมนูต่างชาติ: ?q=places|price ใส่ข้อความในช่องพิมพ์ (ไม่ส่งเอง), ?voice=1 เปิดรายการหัวข้อ
// เปิดไมค์หลังผู้ใช้เลือกหัวข้อเท่านั้น
function urlStart(search) {
  const p = new URLSearchParams(search);
  const q = { places: "qPlaces", price: "qPrice" }[p.get("q")];
  if (q) textIn.value = t(q);
  return p.get("voice") === "1";
}
// ↑ urlStart
if (urlStart(location.search)) openConversation();

// เตือนก่อนกดเริ่ม: เปิดในแอปอื่น หรือเคยปฏิเสธสิทธิ์ไมค์ไว้
if (IN_APP) addLine("sys", micHelp());
navigator.permissions
  ?.query({ name: "microphone" })
  .then((p) => {
    if (p.state === "denied" && !IN_APP) addLine("sys", micHelp({ name: "NotAllowedError" }));
  })
  .catch(() => {});

function stop() {
  starting = false; sessionReady = false; pendingText = "";
  document.body.dataset.connected = "false";
  startBtns.forEach(b => b.classList.remove('active'));
  clearInterval(idleTimer);
  const socket = ws; ws = null; socket?.close();
  stopMic();
  stopPlayback();
  playCtx?.close();
  playCtx = null;
  playOut = null;
  watchTalk(false);
  startBtns.forEach((b) => (b.disabled = false));
  voiceSel.disabled = false;
  $("ear").disabled = false;
  $("length").disabled = false;
  langSel.disabled = false;
  pairSels.forEach((s) => (s.disabled = false));
  updateSpeed();
  stopBtn.disabled = true;
  statusEl.textContent = (navigator.onLine ? "" : t("pwaOffline"));
  refreshCommunication();
}

stopBtn.onclick = stop;

function transmitText(text) {
  if (!ws || !sessionReady || ws.readyState !== WebSocket.OPEN) return;
  followSpokenLanguage(text);
  ws.send(JSON.stringify({ type: "text", text }));
  startReply(text); // ข้อความพิมพ์ไม่มีคำถอดเสียงกลับมา: เริ่มคำตอบใหม่ตรงนี้
  addLine("me", text);
  touch();
  if (textIn.value.trim() === text) textIn.value = "";
}
async function sendText(text) {
  if (!text || starting || pendingText || (ws && !sessionReady)) return;
  if (sessionReady) return transmitText(text);
  followSpokenLanguage(text);
  pendingText = text;
  if (!await start(selectedMode)) pendingText = "";
}
$("form").onsubmit = (e) => {
  e.preventDefault();
  sendText(textIn.value.trim());
};

// คำถามต่อเนื่อง 3 ข้อเหนือช่องพิมพ์ (เจ้าของขอ 4 ธ.ค. 69 แบบ NOVA บน PC): คำตอบจบ = ขอจากเซิร์ฟเวอร์เป็นภาษาหน้าจอ
// ส่งคำถาม คำตอบ และคำถามแรกของเรื่อง (คำถามที่ผู้ใช้ถามเอง ไม่ใช่ปุ่ม) ให้คำถามต่อเนื่องอยู่ในเรื่องเดิม
// กดแล้วส่งเหมือนพิมพ์ ชุดเดิมอยู่จนชุดใหม่มา (โหมดแปลไม่มี เซิร์ฟเวอร์ตอบว่าง)
const quickRow = $("quickQs");
let followupFor = "";
let firstQuestion = "";
let pickedFollowup = "";
function askFollowups() {
  const { question, answer } = curReply;
  if (!question || question === followupFor || !ws || ws.readyState !== WebSocket.OPEN) return;
  if (question !== pickedFollowup) firstQuestion = question;
  followupFor = question;
  ws.send(JSON.stringify({ type: "followups", question, answer: answer.slice(0, 1500), first: firstQuestion, lang: ui }));
}
function showFollowups(items, question) {
  if (question !== followupFor.slice(0, 500) || !items.length) return; // คำตอบของคำถามเก่า
  quickRow.replaceChildren(...items.map((q) => {
    const b = document.createElement("button");
    b.type = "button";
    b.textContent = q;
    b.onclick = () => {
      pickedFollowup = q;
      sendText(q);
    };
    return b;
  }));
  quickRow.hidden = false;
}

// ไมค์ในช่องพิมพ์ (เจ้าของขอ 4 ธ.ค. 69): พูดแทนพิมพ์ ใช้ระบบฟังเสียงในมือถือ/เบราว์เซอร์ (ฟรี) ได้ข้อความแล้วส่งเหมือนพิมพ์
// เบราว์เซอร์ที่ไม่มีระบบฟังเสียงจะไม่เห็นปุ่มนี้ (ยังกดปุ่ม NOVA คุยด้วยเสียงได้)
const SpeechRec = globalThis.SpeechRecognition || globalThis.webkitSpeechRecognition;
let dictation = null;
if (SpeechRec) {
  const micText = $("micText");
  micText.hidden = false;
  micText.onclick = () => {
    if (dictation) return dictation.stop();
    const rec = new SpeechRec();
    const hint = textIn.placeholder;
    rec.lang = ui;
    rec.interimResults = true;
    rec.onresult = (e) => (textIn.value = [...e.results].map((r) => r[0].transcript).join(""));
    rec.onerror = (e) => {
      if (e.error === "not-allowed" || e.error === "service-not-allowed") addLine("sys", t("micDenied"));
    };
    rec.onend = () => {
      dictation = null;
      micText.classList.remove("on");
      textIn.placeholder = hint;
      sendText(textIn.value.trim());
    };
    dictation = rec;
    micText.classList.add("on");
    textIn.value = "";
    textIn.placeholder = t("micListening");
    rec.start();
  };
}

// คำถามเริ่มต้น 3 ข้อ: นำออกตามคำขอเจ้าของ 4 ธ.ค. 2569

// ตอบไม่ถูก: ส่งคำตอบล่าสุด คำถามก่อนหน้า ที่มา และคำตอบที่ถูก (ถ้าผู้ใช้พิมพ์) ไปเก็บไว้ใช้ปรับ prompt
$("wrong").onclick = async () => {
  const bots = logEl.querySelectorAll("p.bot");
  const answer = bots[bots.length - 1];
  if (!answer) return addLine("sys", t("noAnswer"));
  const sources = [];
  let question = answer.previousElementSibling;
  while (question && question.className !== "user" && question.className !== "me") {
    if (question.className === "src") sources.unshift(question.textContent);
    question = question.previousElementSibling;
  }
  const picked = $("wrongFile").files[0];
  if (picked && picked.size > 10 * 1024 * 1024) return addLine("sys", t("fileTooBig"));
  const correct = prompt(t("askCorrect"));
  if (correct === null) return; // กดยกเลิก
  try {
    // ไฟล์แนบส่งเป็น base64 ในก้อนเดียวกัน เซิร์ฟเวอร์เช็กหัวไฟล์จริงอีกชั้น
    const file = picked
      ? {
          name: picked.name,
          type: picked.type,
          data: await new Promise((ok, fail) => {
            const r = new FileReader();
            r.onload = () => ok(String(r.result).split(",")[1]);
            r.onerror = fail;
            r.readAsDataURL(picked);
          }),
        }
      : undefined;
    const res = await fetch("/api/feedback", {
      method: "POST",
      headers: { authorization: `Bearer ${tokenIn.value.trim()}`, "content-type": "application/json" },
      body: JSON.stringify({
        from: IS_NOVA ? "nova-web" : "web",
        mode: curMode,
        question: question?.textContent || "",
        answer: answer.textContent,
        sources: sources.join("\n"),
        correct,
        file,
      }),
    });
    if (res.ok) {
      addLine("sys", t("saved", picked?.name));
      $("wrongFile").value = "";
    } else {
      const why = (await res.json().catch(() => ({}))).error;
      addLine("sys", t("saveFail", why));
    }
  } catch {
    addLine("sys", t("saveRetry"));
  }
};

// ---- บันทึกคำตอบลงมือถือ (ฝั่งเบราว์เซอร์) ----
const pad = (n) => String(n).padStart(2, "0");
function stampNow() {
  const d = new Date();
  return `${d.getFullYear()}-${pad(d.getMonth() + 1)}-${pad(d.getDate())}_${pad(d.getHours())}${pad(d.getMinutes())}${pad(d.getSeconds())}`;
}
// ชื่อเรื่องจากคำถาม: ตัดอักขระที่ชื่อไฟล์ใช้ไม่ได้ และตัดให้ไม่เกิน 40 ตัวอักษร (เหมือนบันทึกจาก NOVA บนเครื่อง)
function safeTitle(text) {
  const cleaned = (text || "").replace(/\s+/g, " ").replace(/[\\/:*?"<>|]/g, " ").replace(/^[\s.?!]+|[\s.?!]+$/g, "");
  return cleaned.slice(0, 40).trim() || "NOVA";
}
// PCM 16 บิต โมโน 24kHz ที่เก็บไว้ (base64 หลายชิ้น) -> ไฟล์ WAV
function wavFromPcm(chunks) {
  const parts = chunks.map(b64ToBytes);
  const len = parts.reduce((n, p) => n + p.length, 0);
  const buf = new ArrayBuffer(44 + len);
  const v = new DataView(buf);
  const put = (off, s) => { for (let i = 0; i < s.length; i++) v.setUint8(off + i, s.charCodeAt(i)); };
  put(0, "RIFF"); v.setUint32(4, 36 + len, true); put(8, "WAVE");
  put(12, "fmt "); v.setUint32(16, 16, true); v.setUint16(20, 1, true); v.setUint16(22, 1, true);
  v.setUint32(24, 24000, true); v.setUint32(28, 48000, true); v.setUint16(32, 2, true); v.setUint16(34, 16, true);
  put(36, "data"); v.setUint32(40, len, true);
  let off = 44;
  for (const p of parts) { new Uint8Array(buf, off, p.length).set(p); off += p.length; }
  return new Blob([buf], { type: "audio/wav" });
}
// MP3 ด้วย lamejs (LGPL-3.0, public/vendor/) โหลดเฉพาะตอนกดบันทึก; ถ้าโหลดไม่ได้ saveLatestReply จะเก็บเป็น WAV แทน
let lameLoading = null;
function loadLame() {
  if (window.lamejs) return Promise.resolve(window.lamejs);
  lameLoading ??= new Promise((ok, fail) => {
    const s = document.createElement("script");
    s.src = "/vendor/lame.min.js";
    s.onload = () => (window.lamejs ? ok(window.lamejs) : fail(new Error("lamejs")));
    s.onerror = () => fail(new Error("lamejs load"));
    document.head.appendChild(s);
  });
  return lameLoading;
}
async function mp3FromPcm(chunks) {
  const lame = await loadLame();
  const parts = chunks.map(b64ToBytes);
  const len = parts.reduce((n, p) => n + p.length, 0);
  const bytes = new Uint8Array(len);
  let off = 0;
  for (const p of parts) {
    bytes.set(p, off);
    off += p.length;
  }
  const samples = new Int16Array(bytes.buffer, 0, len >> 1);
  const enc = new lame.Mp3Encoder(1, 24000, 64); // เสียงพูดโมโน 24kHz 64 kbps ~0.5 MB ต่อนาที
  const out = [];
  for (let i = 0; i < samples.length; i += 1152) {
    const m = enc.encodeBuffer(samples.subarray(i, i + 1152));
    if (m.length) out.push(m);
  }
  const end = enc.flush();
  if (end.length) out.push(end);
  return new Blob(out, { type: "audio/mpeg" });
}
// ไฟล์ข้อความ (.txt) อ่านได้บนมือถือทุกเครื่อง: คำถาม คำตอบ อ้างอิง เท่านั้น
// (เจ้าของส่งตัวอย่าง 5 ธ.ค. 2569 "ทำตามตัวอย่างนี้": ไม่มีหัวเรื่อง ชื่อไฟล์เสียง และเวลา ชื่อไฟล์มีวันเวลาอยู่แล้ว)
function replyNote(r) {
  const refs = r.sources.length ? r.sources.map((s, i) => thaiList(`${i + 1}. ${s}`)) : [`- ${t("noteNoRefs")}`];
  return [
    `${t("noteQ")}: ${r.question || t("noteNoQ")}`,
    "",
    `${t("noteA")}:`, thaiList(r.answer.trim()), "",
    `${t("noteRefs")}:`, ...refs, "",
  ].join("\n");
}
function downloadFile(file) {
  const url = URL.createObjectURL(file);
  const a = Object.assign(document.createElement("a"), { href: url, download: file.name });
  document.body.appendChild(a);
  a.click();
  a.remove();
  setTimeout(() => URL.revokeObjectURL(url), 60000);
}
// บันทึก: ไฟล์ข้อความ (.txt) ดาวน์โหลดลงโฟลเดอร์ดาวน์โหลดเสมอ ส่วนเสียงเปิดหน้าต่างแชร์ของมือถือ
// (ไม่แชร์สองไฟล์พร้อมกัน เพราะแอปปลายทางมักรับเฉพาะเสียงแล้วทิ้งไฟล์ข้อความ)
async function saveLatestReply() {
  const r = hasContent(curReply) ? curReply : lastReply;
  if (!hasContent(r)) return addLine("sys", t("saveReplyNone"));
  const title = safeTitle(r.question || r.answer);
  const base = `${stampNow()}_${title}`;
  let audio = null;
  let audioName = "";
  if (r.pcm.length) {
    try {
      const mp3 = await mp3FromPcm(r.pcm);
      audioName = `${base}.mp3`;
      audio = new File([mp3], audioName, { type: "audio/mpeg" });
    } catch {
      audioName = `${base}.wav`; // ตัวเข้ารหัส MP3 โหลดไม่ได้: เก็บเป็น WAV แทน
      audio = new File([wavFromPcm(r.pcm)], audioName, { type: "audio/wav" });
    }
  }
  downloadFile(new File([replyNote(r)], `${base}.txt`, { type: "text/plain" }));
  try {
    if (audio && navigator.canShare?.({ files: [audio] })) await navigator.share({ files: [audio], title });
    else if (audio) downloadFile(audio);
    addLine("sys", t("saveReplyDone"));
  } catch (e) {
    if (e.name === "AbortError") return; // ผู้ใช้ปิดหน้าต่างแชร์เอง
    if (audio) downloadFile(audio);
    addLine("sys", t("saveReplyDone"));
  }
}
$("saveReply").onclick = saveLatestReply;

pwaUI = setupPwa({
  button: $("installApp"), panel: $("pwaInstall"), help: $("pwaHelp"), getText: t,
  enabled: () => IS_NOVA && window.isSecureContext,
});
for (const event of ["online", "offline"]) window.addEventListener(event, () => {
  $("offlineNotice").hidden = navigator.onLine;
  if (!ws) statusEl.textContent = (navigator.onLine ? "" : t("pwaOffline"));
});

if ("serviceWorker" in navigator) {
  // service worker ตัวใหม่เข้าคุมหน้าแล้ว (หลังอัปเดต) โหลดหน้าใหม่ครั้งเดียว จะได้ไม่ค้างหน้าเก่า
  const hadController = !!navigator.serviceWorker.controller;
  navigator.serviceWorker.addEventListener("controllerchange", () => {
    if (hadController && !ws) location.reload();
  });
  navigator.serviceWorker.register("/sw.js").then(() => navigator.serviceWorker.ready).then(() => {
    document.body.dataset.pwaReady = "true";
  }).catch(() => { document.body.dataset.pwaReady = "false"; });
}
