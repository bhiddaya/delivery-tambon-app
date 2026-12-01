# Tourist SUPER VOICE Rich Menu Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new Thai rich menu (travel first, center "กดพูด") served in LINE chat, and a foreign menu (English + Chinese labels) that opens the multilingual NOVA web and trusted official links; every button works for real.

**Architecture:** Thai buttons keep going through the n8n router `l2E6ad3OTi9zsyMT` (21 existing services) plus three new chat backends (Thailand search, official-link cards, exchange rates). Foreign buttons open counsel-pwa pages (`/?mode=…`, new `/go?t=…`). New server endpoints live in counsel-pwa (`/api/fx`, `/api/line/thailand`). Menus are built as images by a PIL script, published by a one-shot n8n publisher, owner-tested per user, then go live by alias.

**Tech Stack:** Node 22 ESM + `node:test` (counsel-pwa), vanilla JS pages, Python 3 + Pillow (menu images), n8n (router + publisher), LINE Messaging API.

**Spec:** `docs/superpowers/specs/2026-12-01-tourist-voice-richmenu-design.md`

## Global Constraints

- Rich menu image 2500×1686 PNG/JPEG, ≤ 1 MB; ≤ 20 tap areas per menu; an existing menu's image cannot be replaced (create new, repoint alias). Follow skill `bowon-richmenu`.
- Every `uri` action that opens counsel-pwa ends with `&openExternalBrowser=1` (mic does not work inside LINE's window).
- Owner test first (per-user link to owner `U2bb9719524e34535d1a2e1ee3422f74d`); aliases/default change only after the owner's explicit OK; log every step in Supabase `rich_menu_deploy_log` (project `kaeoxqiqonwjoqjoiiho`) with the old id.
- Never send test events with fake LINE reply tokens to the production router (they raise Hermes alerts). Test router changes with pinned data, LINE reply nodes pinned.
- Router order stays: signature check → natural-language entry → `เหตุการณ์บริการเดิม`.
- Free first, then paid: Gemini keys via `createKeyPicker(config.geminiApiKey, config.geminiApiKeyPaid)`.
- No tokens or keys in the repo or chat; LINE token stays in n8n credentials; counsel-pwa endpoints for n8n use `LINE_TOKEN` bearer (`config.lineToken`).
- Foreign "Ride" = Grab and Bolt only (owner, 1 Dec). Official/trusted links only.
- No database migration in this plan (state goes in an n8n data table); anything needing a migration stops for owner approval.
- counsel-pwa deploys: scp changed files to `/opt/counsel-pwa`, `docker compose up -d --build counsel-pwa` (public files are baked into the image).

## Review Focus

1. Gemini quota or outage while a Thai user asks "ค้นหาทั่วไทย" in chat → a short polite reply pointing to the กดพูด web link, never silence (Task 2 test `quota on every model returns fallback`).
2. Exchange-rate source down or slow → last good rates with their time, or a friendly message; never an error page (Task 1 test `source down serves cached rates`).
3. A foreign user who switched to the Thai menu must not be switched back by the auto-assignment (Task 6 test `manual choice wins`).
4. A menu `uri` missing `openExternalBrowser=1` or pointing off the allowlist → voice fails or users land somewhere untrusted (Task 4 test `every uri is allowed and external`).
5. Phone set to Chinese/other language opening `/go` → page shows Chinese (zh) or English, never Thai-only text (Task 3 test `every topic has en, zh, th`).

---

### Task 1: Reference exchange rates (`/api/fx`)

**Files:**
- Create: `counsel-pwa/src/fx.mjs`
- Modify: `counsel-pwa/src/server.mjs` (route `GET /api/fx`)
- Test: `counsel-pwa/test/fx.test.mjs`

**Interfaces:**
- Produces: `createFx({ fetchFn = fetch, now = Date.now, ttlMs = 3_600_000 }) -> { rates(): Promise<{ at: string, source: string, thbPer: Record<"USD"|"CNY"|"EUR"|"JPY"|"GBP"|"KRW", number>, stale: boolean }> }`; `GET /api/fx` returns that JSON (public, no auth, `cache-control: max-age=600`).

- [ ] **Step 1: Write the failing tests** in `test/fx.test.mjs`:
  - `converts THB base to THB per unit`: fake `open.er-api.com/v6/latest/THB` body `{ result:"success", time_last_update_utc:"Mon, 01 Dec 2026 00:00:01 +0000", rates:{ USD:0.03, CNY:0.2, EUR:0.025, JPY:4.5, GBP:0.022, KRW:40 } }` → `thbPer.USD ≈ 33.33` (2 decimals), `thbPer.JPY ≈ 0.22`, `stale === false`.
  - `caches for an hour`: two calls within ttl → fetch called once.
  - `source down serves cached rates`: first call ok, after ttl the fetch throws → same `thbPer`, `stale === true`.
  - `no data at all throws`: first fetch throws → `rates()` rejects.
- [ ] **Step 2:** `cd counsel-pwa && node --test test/fx.test.mjs` → FAIL (module missing).
- [ ] **Step 3:** Implement `createFx` (source `https://open.er-api.com/v6/latest/THB`, 10 s timeout, `thbPer[c] = round2(1 / rates[c])`), wire `GET /api/fx` in `server.mjs` next to the other `/api/` routes; on rejection reply 503 `{ error: "ยังดึงอัตราแลกเปลี่ยนไม่ได้" }`.
- [ ] **Step 4:** `npm test` → all pass.
- [ ] **Step 5:** Commit `counsel-pwa: reference exchange rates at /api/fx`.

### Task 2: Thailand search for LINE chat (`/api/line/thailand`)

**Files:**
- Create: `counsel-pwa/src/thailand.mjs`
- Modify: `counsel-pwa/src/prompts.mjs` (export `SEARCH_TEXT_PROMPT`), `counsel-pwa/src/server.mjs` (route)
- Test: `counsel-pwa/test/thailand.test.mjs`

**Interfaces:**
- Consumes: `createKeyPicker` (gemini-keys.mjs), `withKeys(picker, job)`.
- Produces: `createThailandAsk({ keys, fetchFn = fetch, models = ["gemini-3.8-flash","gemini-3.7-flash","gemini-3.5-flash","gemini-3.1-flash-lite"] }) -> { ask(question: string): Promise<{ text: string, fallback: boolean }> }`; `POST /api/line/thailand` body `{ question }`, bearer `LINE_TOKEN`, reply `{ text, fallback }`, limited by the existing `lineLimiter`.
- `SEARCH_TEXT_PROMPT`: `SEARCH_PROMPT` rules for chat text: answer in the user's language, ≤ 5 short lines, name sources, may include official links, no `**` markup; life/health/dhamma advice → say to use ปรึกษาปัญหาชีวิต / ธรรมะ buttons (no teachings tool here).

- [ ] **Step 1: Write the failing tests** in `test/thailand.test.mjs` (fake fetch records requests):
  - `sends google search tool and system prompt`: request body has `tools:[{google_search:{}}]` and `systemInstruction` text equal to `SEARCH_TEXT_PROMPT`; reply text = concatenated `candidates[0].content.parts[].text`, `**` removed.
  - `next model on 404`: first model 404, second ok → answered, 2 calls.
  - `quota on every model returns fallback`: all 429 → resolves `{ fallback:true, text }` where text contains `https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1&openExternalBrowser=1`.
  - `empty question rejected`: `ask("  ")` rejects.
- [ ] **Step 2:** `node --test test/thailand.test.mjs` → FAIL.
- [ ] **Step 3:** Implement (generateContent on `https://generativelanguage.googleapis.com/v1beta/models/<m>:generateContent`, 40 s timeout, keys via `withKeys`), route in `server.mjs` beside `/api/line/answer`.
- [ ] **Step 4:** `npm test` → pass. Deploy; from inside the container call the route with the real `LINE_TOKEN` and question "ร้านข้าวซอยแถวนิมมาน เชียงใหม่" → non-empty Thai text naming places.
- [ ] **Step 5:** Commit `counsel-pwa: Thailand search answers for LINE chat`.

### Task 3: Web entry points for the foreign menu (`/go`, `voice=1`, `q=`)

**Files:**
- Create: `counsel-pwa/public/go.html`, `counsel-pwa/public/go.js` (exports `GO` data + renders)
- Modify: `counsel-pwa/src/server.mjs` (`/go` → `/go.html`), `counsel-pwa/public/app.js` (URL params), `counsel-pwa/public/texts.js` + `design-texts.js` (prefill copy), `counsel-pwa/public/sw.js` (shell + version bump)
- Test: `counsel-pwa/test/go.test.mjs`, extend `counsel-pwa/test/conversation.test.mjs`

**Interfaces:**
- Consumes: `GET /api/fx` (Task 1).
- Produces: `GO = { ride|tickets|money|help: { th, en, zh: { title, intro, links: [{ label, url }], tips: string[] } } }`; page language = `?lang=` else `navigator.language` (zh→zh, th→th, else en). Links (verify each still opens before committing): ride → `https://www.grab.com/th/en/`, `https://bolt.eu/en-th/`; tickets → `https://dticket.railway.co.th/`, `https://www.transport.co.th/`; help → `tel:1155`, `tel:1669`, `tel:191`, `tel:199`; money → live table from `/api/fx`. Every topic also has a button "Ask about this" → `/?mode=search&openExternalBrowser=1`.
- `app.js`: `?voice=1` → `chooseInput("voice")` after load; `?q=places|price` → fills the text box with `t("qPlaces")` / `t("qPrice")` (not sent). Copy: th `qPlaces: "ร้านอาหารและที่เที่ยวแถว "`, `qPrice: "ราคานี้แพงไหม: "`; en `qPlaces: "Good food and places near "`, `qPrice: "Is this price fair: "`; zh `qPlaces: "附近好吃好玩的地方："`, `qPrice: "这个价格合理吗："`.

- [ ] **Step 1: Write the failing tests**:
  - `go.test.mjs` `every topic has en, zh, th`: each of 4 topics × 3 langs has non-empty title and ≥ 1 link.
  - `go.test.mjs` `links are official or trusted`: every `url` host in `["www.grab.com","bolt.eu","dticket.railway.co.th","www.transport.co.th","counsel.srv2091778.hstgr.cloud"]` or starts with `tel:`; help has `tel:1155`.
  - `conversation.test.mjs` `q=price prefills without sending`: harness with `location.search="?q=price"` → `textIn.value === "qPrice"`, nothing sent.
- [ ] **Step 2:** `npm test` → FAIL.
- [ ] **Step 3:** Implement page, params, copy; add `/go.html`, `/go.js` to `sw.js` SHELL and bump the cache version.
- [ ] **Step 4:** `npm test` → pass. Deploy. In Chrome, open `/go?t=help&lang=zh`, `/go?t=money&lang=en` at 390 px width (iframe check like before): Chinese text, live rates, tap targets ≥ 44 px.
- [ ] **Step 5:** Commit `counsel-pwa: /go pages and voice/q links for the foreign menu`.

### Task 4: Menu images and areas

**Files:**
- Create: `richmenu/source/` (owner mockups: `super-voice-p1.webp`, `super-voice-p2.webp`, `super-voice-popular.webp` copied from the chat images), `richmenu/build.py`, `richmenu/menus.json`, `richmenu/test_build.py`
- Output (committed): `richmenu/out/thai-main-v16.png`, `richmenu/out/world-v1.png`

**Interfaces:**
- Produces: `richmenu/menus.json` = `{ "thai-main-v16": { size:[2500,1686], chatBarText:"เมนู · กดพูด", areas:[{ bounds:{x,y,width,height}, action:{…} }] }, "world-v1": { size:[2500,1686], chatBarText:"Menu · 菜单", areas:[…] } }` with the exact tiles and actions of spec §1 and §2 (Thai: 9 areas; world: 9 grid areas + bottom strip "ภาษาไทย" `richmenuswitch` to `bowon-main`, data `menu=thai`). Thai `uri` for กดพูด and all world `uri`s per spec, each ending `openExternalBrowser=1`. Thai "ค้นหาทั่วไทย" = postback `search=ask`, displayText `ค้นหาทั่วไทย`; "บริการทั้งหมด" = postback `menu=all`, displayText `บริการทั้งหมด`.
- `build.py`: 3×3 grid, center cell = round mic button on a gold ring with "กดพูด" / "Talk 说话"; other cells = icon cropped from the mockups (crop boxes kept in `build.py` as a dict `CROPS[name] = (src, x0, y0, x1, y1)`, tuned by viewing) on the mockup's green tile style, label re-rendered with `C:/Windows/Fonts/LeelaUIb.ttf` (Thai) and `msyhbd.ttc` (Chinese). If an icon looks soft after scaling, stop and ask the owner for higher-resolution art.

- [ ] **Step 1: Write the failing tests** `richmenu/test_build.py` (plain asserts, run with `python richmenu/test_build.py`):
  - `test_images_are_line_size`: both PNGs 2500×1686, ≤ 1 000 000 bytes.
  - `test_areas_inside_and_not_overlapping`: every area inside the image, pairwise no overlap, ≤ 20 areas.
  - `test_every_uri_is_allowed_and_external`: every `uri` starts with `https://counsel.srv2091778.hstgr.cloud/` and contains `openExternalBrowser=1`.
  - `test_thai_keeps_existing_texts`: Thai `message` actions are exactly `สั่งอาหาร/ของแห้ง`, `เรียกรถ/ส่งคน`, `ค้นหาสถานที่`, `แปล`, `จองตั๋วเดินทาง`, `แจ้งเรื่อง` (all in the router's `MENU` set).
- [ ] **Step 2:** run → FAIL.
- [ ] **Step 3:** Implement `build.py` and `menus.json`; run `python richmenu/build.py`.
- [ ] **Step 4:** tests pass; open both PNGs and check Thai/Chinese text renders, labels readable at phone size (view at 1/3 scale).
- [ ] **Step 5:** Commit `richmenu: SUPER VOICE Thai and world menu images and areas`.

### Task 5: Read live menus and add the language table

**Files:**
- Create: `richmenu/live-2026-12-01.json` (ids, aliases, default id, page-1 areas; no tokens)
- n8n: one-shot probe workflow (archived after use); data table `ภาษาผู้ใช้ LINE` with columns `user_id` (string), `lang` (string), `menu` (`thai|world`), `source` (`auto|manual`)

**Interfaces:**
- Produces: the current `bowon-main` id and every alias pointing at it (needed by Task 8 rollback); data table id (used by Task 6).

- [ ] **Step 1:** Call `get_user_preferences` (n8n MCP rule). Build a probe workflow: manual trigger → HTTP GET `https://api.line.me/v2/bot/richmenu/list`, `/v2/bot/richmenu/alias/list`, `/v2/bot/user/all/richmenu` with the existing LINE credential.
- [ ] **Step 2:** `execute_workflow` (manual) → save the trimmed result to `richmenu/live-2026-12-01.json`; confirm `bowon-main` id matches the deploy log (expected `richmenu-88388966d9e05a7fa7756034feb11943` unless changed).
- [ ] **Step 3:** Archive the probe workflow; create the data table.
- [ ] **Step 4:** Commit `richmenu: live menu snapshot before SUPER VOICE`.

### Task 6: Router updates (Thai chat backends + language menus)

**Files:**
- n8n router `l2E6ad3OTi9zsyMT`; keep a copy of changed node code in `n8n/line-operations/` per existing practice.

**Interfaces:**
- Consumes: `POST /api/line/thailand` (Task 2), `GET https://counsel.srv2091778.hstgr.cloud/api/fx` (Task 1), data table (Task 5), world menu id (Task 8; empty until then → assignment off).
- Produces in the router:
  - `เตรียมเลือกบริการจากภาษาพูด`: `C.search = 'ถามเรื่องในประเทศไทย ที่เที่ยว ร้าน ที่พัก การเดินทาง อากาศ ข่าว ราคา งานประเพณี'`; add `ค้นหาทั่วไทย`, `บริการทั้งหมด` to `MENU`.
  - `ใส่บริการที่เลือก`: `ACTION.search = { postback: 'search=ask' }`; with detail → `event.nlText` answered immediately.
  - Postback `search=ask` without text → reply `พิมพ์หรือพูดเรื่องที่อยากรู้ได้เลย เช่น ร้านข้าวซอยแถวนิมมาน · ที่เที่ยวใกล้ทะเลบางแสน`; free text routed to `search` (Jev) or `nlText` present → POST `/api/line/thailand` → reply `text`.
  - `ตอบการ์ดตั๋ว/บิล/ภาษี` → one Flex card per service with official link buttons (ticket: SRT D-Ticket, บขส.; bill: PEA `https://www.pea.co.th/`, MEA `https://www.mea.or.th/`, PWA `https://www.pwa.co.th/`, MWA `https://www.mwa.co.th/`; tax: `https://efiling.rd.go.th/`) + button "ถามตาราง/ราคา" (postback `search=ask`). Verify each link opens.
  - `ตอบการ์ดอัตราแลกเปลี่ยน` → GET `/api/fx` → text `อัตราอ้างอิง (ไม่ใช่ราคาร้านแลกเงิน) อัปเดต <time>` + 6 lines `USD 1 = 33.33 บาท`; on error `ยังดึงอัตราไม่ได้ ลองใหม่อีกครั้ง`.
  - Postback `menu=all` → Flex carousel: เที่ยว (ค้นหาทั่วไทย, ที่เที่ยว/ร้านใกล้ฉัน, ตั๋วเดินทาง, แปลภาษา, อัตราแลกเปลี่ยน) · ชุมชน (สั่งอาหาร, เรียกรถ, จ้างรถการเกษตร, แจ้งเรื่อง, ติดตามเรื่อง) · ปรึกษา (ที่ปรึกษากฎหมาย, ปรึกษาปัญหาชีวิต, เรียนพุทธยาน) · สมัคร/อื่น ๆ (สมัครใช้งาน, สมัครงาน, จ่ายบิล, จ่ายภาษี, เทียบราคา, คลิปสั้น, ทำ ebook, English menu) — each button sends the same message/postback as the old rich menu button; English menu = postback `menu=world`.
  - Postbacks `menu=world` / `menu=thai` → link/unlink per-user menu, upsert data table `source=manual`.
  - Follow event or first event of a user absent from the data table → `GET /v2/bot/profile/{userId}`; `language` not starting `th` and world menu id set → link world menu, upsert `source=auto`; users with `source=manual` are never changed. Runs after the reply (does not delay it).
- [ ] **Step 1:** Write the node changes as standalone functions in `n8n/line-operations/tourist-menu.mjs` and tests `counsel-pwa/test/tourist-menu.test.mjs` (pure logic, imported via relative path): `manual choice wins` (manual thai user with zh profile → no link), `foreign profile gets world menu` (zh → link), `thai profile stays` (th-TH → none), `fx text formats 6 currencies`, `carousel buttons match router MENU texts`.
- [ ] **Step 2:** run → FAIL; implement; run → PASS.
- [ ] **Step 3:** Paste the functions into the router Code nodes; add HTTP/Flex nodes. Validate with `validate_workflow`; test with `test_workflow` + pinned events (text "หาร้านข้าวซอยแถวนิมมาน", postback `menu=all`, postback `search=ask`, follow with zh profile) and LINE reply/link nodes pinned — no real LINE calls.
- [ ] **Step 4:** Publish the router; check one real execution from the owner's own message ("อัตราแลกเปลี่ยน" typed by the owner) shows rates.
- [ ] **Step 5:** Commit node copies + tests `n8n: tourist menu backends in the LINE router`.

### Task 7: Owner test (no customer sees anything)

**Files:**
- n8n: one-shot publisher webhook behind a random token (skill `bowon-richmenu` → Publishing safely), archived after use.

**Interfaces:**
- Consumes: `richmenu/menus.json` + PNGs (Task 4), live snapshot (Task 5).
- Produces: new menu ids `thai-main-v16`, `world-v1`; alias `bowon-world` → world id (new alias; affects nobody until users are linked).

- [ ] **Step 1:** Publisher creates both menus (POST `/v2/bot/richmenu` with areas), uploads images (POST `https://api-data.line.me/v2/bot/richmenu/{id}/content`), creates alias `bowon-world`, links `thai-main-v16` to the owner; log rows `richmenu-thai-v16-owner-test` and `richmenu-world-v1-created` with old ids.
- [ ] **Step 2:** Archive the publisher; confirm its webhook path returns 404; delete the token file.
- [ ] **Step 3:** Ask the owner to test every Thai button on the phone; then link the world menu to the owner and test it; collect fixes (loop Tasks 4/6/7 as needed).

### Task 8: Go live (only after the owner's explicit OK)

- [ ] **Step 1:** Re-check every `bowon-main*` alias still points at the snapshot id; repoint each to `thai-main-v16` (`DELETE` then `POST` alias), set default `POST /v2/bot/user/all/richmenu/{id}`; unlink the owner test menu.
- [ ] **Step 2:** Set the world menu id in the router (turns on language assignment); publish.
- [ ] **Step 3:** Log `richmenu-super-voice-go-live` with rollback: aliases + default back to the snapshot id, clear the world id in the router.
- [ ] **Step 4:** Update memory `project-rich-menu-workflow` and `project-line-voice-nl-front-door` (new aliases, ids, data table, search service).
