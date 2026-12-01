import { test } from "node:test";
import assert from "node:assert/strict";
import { GO, goLang } from "../public/go.js";

const TOPICS = ["ride", "tickets", "money", "help"];
const LANGS = ["th", "en", "zh"];
const ALLOWED = ["www.grab.com", "bolt.eu", "dticket.railway.co.th", "transport.co.th", "counsel.srv2091778.hstgr.cloud"];

test("every topic has en, zh, th", () => {
  for (const topic of TOPICS) {
    for (const lang of LANGS) {
      const page = GO[topic]?.[lang];
      assert.ok(page?.title, `${topic}.${lang} title`);
      assert.ok(page.links.length >= 1, `${topic}.${lang} links`);
    }
  }
});

test("links are official or trusted", () => {
  for (const topic of TOPICS) {
    for (const lang of LANGS) {
      for (const { url } of GO[topic][lang].links) {
        if (url.startsWith("tel:")) continue;
        assert.ok(ALLOWED.includes(new URL(url).host), url);
      }
    }
  }
  const tels = GO.help.en.links.map((l) => l.url);
  for (const n of ["tel:1155", "tel:1669", "tel:191", "tel:199"]) assert.ok(tels.includes(n), n);
  assert.deepEqual(GO.ride.zh.links.map((l) => new URL(l.url).host).slice(0, 2), ["www.grab.com", "bolt.eu"]);
});

test("page language follows ?lang, then the phone", () => {
  assert.equal(goLang("?t=help&lang=zh", "en-US"), "zh");
  assert.equal(goLang("?t=help", "zh-CN"), "zh");
  assert.equal(goLang("?t=help", "th-TH"), "th");
  assert.equal(goLang("?t=help", "de-DE"), "en");
});
