// หน้าเปลือกแอป: ดึงจากเซิร์ฟเวอร์ก่อนทุกครั้ง ใช้แคชเฉพาะตอนออฟไลน์
// (แบบเดิมใช้แคชก่อน ทำให้มือถือ/เบราว์เซอร์ที่เคยเปิดค้างอยู่กับหน้าเก่าหลังอัปเดต)
// ไม่แคช WebSocket และไม่แคชคำตอบจากโมเดล
const CACHE = "counsel-shell-v59";
const SHELL = [
  "/", "/index.html", "/app.js", "/pwa.js", "/question-hint.js", "/texts.js", "/locales.js", "/design-texts.js",
  "/nova.css", "/india.css", "/thai.css", "/language.js", "/unsay.js", "/go.html", "/go.js", "/manifest.json", "/manifest-thai.webmanifest", "/icon.svg",
  "/assets/welcome-th.webp", "/assets/welcome-en.webp", "/assets/welcome-zh.webp", "/assets/welcome-hi.webp", "/assets/welcome-my.webp", "/assets/jarvis-nova.svg",
  "/assets/pwa/jarvis-nova-180.png", "/assets/pwa/jarvis-nova-192.png", "/assets/pwa/jarvis-nova-512.png"
];

self.addEventListener("install", (e) => {
  e.waitUntil(caches.open(CACHE).then((c) => c.addAll(SHELL)));
  self.skipWaiting();
});

self.addEventListener("activate", (e) => {
  e.waitUntil(
    caches.keys()
      .then((keys) => Promise.all(keys.filter((k) => k.startsWith("counsel-shell-") && k !== CACHE).map((k) => caches.delete(k))))
      .then(() => self.clients.claim()),
  );
});

self.addEventListener("fetch", (e) => {
  const url = new URL(e.request.url);
  if (url.origin !== self.location.origin || e.request.method !== "GET" ||
      url.pathname.startsWith("/api/") || url.pathname === "/ws" || url.pathname === "/config.json" ||
      e.request.headers.has("authorization")) return;
  if (e.request.mode !== "navigate" && !SHELL.includes(url.pathname)) return;
  e.respondWith(
    fetch(e.request)
      .then((res) => {
        if (res.ok && SHELL.includes(url.pathname)) {
          const copy = res.clone();
          caches.open(CACHE).then((c) => c.put(e.request, copy));
        }
        return res;
      })
      .catch(async () => {
        // /nova?lang=th&app=thai must reopen offline even though that exact URL was not cached.
        const saved = await caches.match(e.request, { ignoreSearch: true });
        if (saved) return saved;
        if (e.request.mode === "navigate") return (await caches.match("/index.html")) || Response.error();
        return Response.error();
      }),
  );
});
