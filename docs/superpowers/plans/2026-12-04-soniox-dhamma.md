# Soniox ear + voice, Haiku brain for dhamma mode — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** In counsel-pwa dhamma mode (owner token only), listen with Soniox STT, answer with the existing Haiku dhamma brain, speak with Soniox TTS (random voice from 5 female + 5 male). No Gemini Live in that path.

**Architecture:** New `counsel-pwa/src/soniox.mjs` (ear over WebSocket, voice over REST, voice list, question-with-history helper). `server.mjs` builds a `session` object with the same shape the message loop already uses (`sendAudio`, `sendText`, `close`) plus `utteranceEnd`, so the browser and the rest of the loop stay unchanged. Answers go out as the existing `"speech"` messages via `synth()`.

**Tech Stack:** Node 20 ESM, `ws` (already a dependency), `fetch`, `node:test`.

**Spec:** `docs/superpowers/specs/2026-12-04-soniox-dhamma-design.md`

## Global Constraints

- Only `mode === "dhamma"` with the owner token, and only when `SONIOX_API_KEY` is set and `compose` exists; everyone else keeps today's path.
- No changes under `counsel-pwa/public/`.
- STT: `wss://stt-rt.soniox.com/transcribe-websocket`, header `Authorization: Bearer <key>`, first text frame `{ model: "stt-rt-v6", audio_format: "pcm_s16le", sample_rate: 16000, num_channels: 1, language_hints: [lang || "th"], context: { terms } }`, audio as binary frames, `{"type":"finalize"}` → wait for token text `"<fin>"`, `{"type":"keepalive"}` when idle (idle limit 20 s; send every 10 s).
- TTS: `POST https://tts-rt.soniox.com/tts`, header `Authorization: Bearer <key>`, JSON `{ model: "tts-rt-v2", language, voice, text, audio_format: "pcm_s16le", sample_rate: 24000 }`, response = raw PCM bytes.
- Keys never printed to logs or chat.
- Deploy copy of `server.mjs` = `git show HEAD:` + this work (+ the silent-search rescue wiring); never the other session's uncommitted `elevenOrPaxa`/`PAXA_FALLBACK` edit.

## Review Focus

1. Utterance end arrives but Soniox returned no words (noise, cough) → no Haiku call, no reply, no error.
2. Soniox socket closes or errors mid-conversation → one error line on screen ("หู Soniox ขัดข้อง พิมพ์ถามแทนได้"); typed questions still answered.
3. Second question arrives while the first answer is still being written → answers stay in order, the first is not lost (sequential queue).
4. TTS HTTP error (401/402 out of credit) → answer text still shown (existing `speakPaxa` catch already does this; keep it).
5. Soniox connect fails at start (bad key, network) → fall back to Gemini Live session, user still gets a conversation.

---

### Task 1: `soniox.mjs` — ear, voice, voices, history

**Files:**
- Create: `counsel-pwa/src/soniox.mjs`
- Test: `counsel-pwa/test/soniox.test.mjs`

**Interfaces:**
- Produces:
  - `createSonioxEar({ apiKey, lang = null, terms = [], onText, onError = () => {}, WebSocketImpl = WebSocket, keepaliveMs = 10_000 }) -> Promise<{ feed(b64: string): void, finish(): void, close(): void }>` — resolves after the socket opens and the config frame is sent; rejects if it cannot open.
  - `sonioxSpeak({ apiKey, text, voice, lang = "th", fetchFn = fetch }) -> Promise<Buffer>` (pcm_s16le 24 kHz)
  - `SONIOX_VOICES = { female: string[5], male: string[5] }`, `pickSonioxVoice(rand = Math.random) -> string`, `sonioxGender(name) -> "female" | "male" | null`
  - `withHistory(question: string, history: {q, a}[]) -> string` — returns `question` unchanged when history is empty; otherwise the last 2 pairs as `ผู้ใช้ถามก่อนหน้า: …\nตอบไปว่า: …` lines, then `คำถามล่าสุด: <question>`.

- [ ] **Step 1: Write failing tests** (fake WebSocket class recording `headers`, sent frames; fake `fetch`)
  - `ear sends auth header and config first`: header `Authorization` = `Bearer k`; first frame parses to the config in Global Constraints with `language_hints: ["th"]` when `lang` is null, `["en"]` when `lang: "en"`, and `context.terms` = given terms.
  - `feed sends binary, finish sends finalize, <fin> delivers final text once`: feed("AAA=") sends a Buffer; finish() sends `{"type":"finalize"}`; server frames `{tokens:[{text:"สวัส",is_final:true},{text:"ดี",is_final:false}]}` then `{tokens:[{text:"ดี",is_final:true},{text:"<fin>",is_final:true}]}` → `onText("สวัสดี")` exactly once.
  - `<fin> with no words calls nothing` (Review Focus 1).
  - `error frame calls onError` with `error_message`; socket `close` before finish also calls onError once (Review Focus 2).
  - `keepalive sent when idle`: with `keepaliveMs: 20` and no feed, a `{"type":"keepalive"}` frame is sent within 60 ms; `close()` stops it.
  - `sonioxSpeak posts the TTS body and returns bytes`: URL, header, JSON body exactly as Global Constraints with `language: "th"`; returns the response bytes as Buffer; non-OK → rejects with message containing the status.
  - `voices`: 5 + 5 names, `pickSonioxVoice(() => 0)` = first female, `sonioxGender` matches lists, unknown → null.
  - `withHistory`: empty → unchanged; 3 pairs → only last 2 appear, and the string ends with `คำถามล่าสุด: <question>`.
- [ ] **Step 2: Run** `cd counsel-pwa && node --test test/soniox.test.mjs` — Expected: FAIL (module not found)
- [ ] **Step 3: Implement `soniox.mjs`** to the interfaces above. Voices: pick 5 female + 5 male from the `tts-rt-v2` list (`GET https://api.soniox.com/v1/tts-models`); until the key exists use Maya, Nina, Emma, Grace, Sofia / Daniel, Noah, Adrian, Oliver, Arthur.
- [ ] **Step 4: Run** `node --test test/*.test.mjs` — Expected: all PASS
- [ ] **Step 5: Commit** `counsel-pwa/src/soniox.mjs counsel-pwa/test/soniox.test.mjs`

### Task 2: wire into `server.mjs` + config

**Files:**
- Modify: `counsel-pwa/src/config.mjs` (add `sonioxApiKey: env.SONIOX_API_KEY || ""`)
- Modify: `counsel-pwa/src/server.mjs` — `synth()`, `voiceGender()`, the auth block (~line 762–925), the message loop (~line 965)

**Interfaces:**
- Consumes: everything Task 1 produces; existing `searchTeachings`, `toThaiQuery`, `haikuAnswer`, `speakAll`, `handleUserText`, `send`, `LAB_VOCAB`, `pronounceWords()`.

- [ ] **Step 1:** `synth()`: voice `"soniox:<Name>:<lang>"` → `sonioxSpeak({ apiKey: config.sonioxApiKey, text: sayWords(text), voice: Name, lang })`. `voiceGender()`: `soniox:` voices → `sonioxGender(Name)`.
- [ ] **Step 2:** In the auth block: `const sonioxOn = mode === "dhamma" && isOwner && !!config.sonioxApiKey && !!compose && !useFake;` When on, `ttsVoice = \`soniox:${pickSonioxVoice()}:${lang || "th"}\`` and `speaker` from it; replace `await openSession()` with `await openSoniox()`:
  - `ask(text)`: crisis check as the text path does, `handleUserText(text)`, then queue (one at a time, Review Focus 3): `send searching` → `found = await searchTeachings(await toThaiQuery(text), mode)` → `{ text: answer, cites } = await haikuAnswer(mode, withHistory(text, history), found, length, speaker, lang)` → `send sources` if cites → `speakAll(answer)` → push `{ q: text, a: answer }`, keep last 2. On failure send `error` "ค้นหรือเรียบเรียงคำตอบไม่สำเร็จ ลองถามใหม่".
  - `ear = await createSonioxEar({ apiKey, lang, terms: [...LAB_VOCAB, ...pronounce terms].slice(0, 300), onText: ask, onError: (m) => { log; send error "หู Soniox ขัดข้อง พิมพ์ถามแทนได้" } })`
  - `session = { sendAudio: ear.feed, sendText: ask, utteranceEnd: ear.finish, activity() {}, close: ear.close }`; `send({ type: "ready", voice: "Soniox " + Name, ear: "Soniox", length, mode })`; log `soniox: <Name>`.
  - If `createSonioxEar` rejects: log it, restore `ttsVoice`/`speaker` to the Gemini values, `await openSession()` (Review Focus 5).
- [ ] **Step 3:** Message loop: before the `elevenEar` utterance branch add `else if (msg.type === "utterance_end" && session.utteranceEnd) session.utteranceEnd();`. Typed text already calls `session.sendText`.
- [ ] **Step 4: Run** `node --check src/server.mjs && node --test test/*.test.mjs` — Expected: no syntax error, all PASS
- [ ] **Step 5: Commit** server hunks via `diff -u` of HEAD vs deploy copy + `git apply --cached` (the working copy also holds another session's edit), plus `src/config.mjs`.

### Task 3: voices and samples (needs the owner's key)

- [ ] **Step 1:** Copy `~/Desktop/soniox-key.txt` into `/opt/counsel-pwa/.env` as `SONIOX_API_KEY=` over SSH without echoing it.
- [ ] **Step 2:** On the VPS, `GET /v1/tts-models`; if `tts-rt-v2` names differ from Task 1's list, update `SONIOX_VOICES` (5 female, 5 male).
- [ ] **Step 3:** Make one Thai sample per voice (same sentence) with `sonioxSpeak`, convert to wav, send the 10 files to the owner.

### Task 4: deploy and verify live

- [ ] **Step 1:** Build deploy copy (HEAD `server.mjs` + rescue wiring + Task 2), confirm live `/opt/counsel-pwa/src/server.mjs` == `git show HEAD:` (strip CR), check `docker compose logs --since 10m` for owner activity.
- [ ] **Step 2:** Upload `src/server.mjs src/config.mjs src/soniox.mjs src/silent-search.mjs src/provider.mjs`; `docker compose up -d --build counsel-pwa`.
- [ ] **Step 3:** Live check with the owner token, dhamma mode: (a) typed "สติปัฏฐาน 4 คืออะไร" → `ready` with `ear: "Soniox"`, then `speech` chunks; (b) a Soniox-TTS Thai question streamed as 16 kHz PCM + `utterance_end` → `user_text` then `speech`; (c) non-owner dhamma still gets the Gemini path.
- [ ] **Step 4:** Kill the debug server copy (`pkill -f /tmp/dbg/src/server.mjs`). Do not push.
