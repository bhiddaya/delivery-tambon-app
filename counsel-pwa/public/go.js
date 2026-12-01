// หน้าสั้นสำหรับปุ่มเมนูต่างชาติ (/go?t=ride|tickets|money|help): ลิงก์ทางการหรือผู้ให้บริการที่น่าเชื่อถือเท่านั้น
// (นักท่องเที่ยวกลัวโดนโกงมากที่สุด) ภาษาตาม ?lang= แล้วตามภาษาโทรศัพท์ (จีน ไทย อื่น ๆ = อังกฤษ)
// เรียกรถ = Grab และ Bolt (เจ้าของเลือก 1 ธ.ค. 2569) เพิ่มลิงก์ใหม่ต้องเป็นโดเมนในรายการของ test/go.test.mjs
const SEARCH = "https://counsel.srv2091778.hstgr.cloud/?mode=search&openExternalBrowser=1";
const GRAB = "https://www.grab.com/th/en/";
const BOLT = "https://bolt.eu/en-th/";
const SRT = "https://dticket.railway.co.th/";
const BKS = "https://transport.co.th/";

export const GO = {
  ride: {
    th: { title: "เรียกรถ ราคาเป็นธรรม", intro: "ใช้แอปที่เห็นราคาก่อนขึ้นรถ",
      links: [{ label: "Grab", url: GRAB }, { label: "Bolt", url: BOLT }],
      tips: ["แท็กซี่: ขอให้กดมิเตอร์ ถ้าไม่ยอม ลงแล้วเรียกคันใหม่", "ตุ๊กตุ๊กหรือรถรับจ้าง: ตกลงราคาก่อนขึ้น", "โดนโกง โทรตำรวจท่องเที่ยว 1155"] },
    en: { title: "Get a fair-priced ride", intro: "These apps show the price before you ride.",
      links: [{ label: "Grab", url: GRAB }, { label: "Bolt", url: BOLT }],
      tips: ["Taxi: ask for the meter. If refused, get out and take another.", "Tuk-tuk: agree the price before you get in.", "Scammed? Call Tourist Police 1155 (English)."] },
    zh: { title: "公道价格打车", intro: "用打车软件，上车前就知道价格。",
      links: [{ label: "Grab", url: GRAB }, { label: "Bolt", url: BOLT }],
      tips: ["出租车：要求打表，拒绝就换一辆。", "嘟嘟车：上车前先谈好价格。", "被骗请拨打旅游警察 1155。"] },
  },
  tickets: {
    th: { title: "ตั๋วเดินทาง", intro: "จองตั๋วรถไฟและรถทัวร์จากเว็บทางการ",
      links: [{ label: "รถไฟ (SRT D-Ticket)", url: SRT }, { label: "รถทัวร์ บขส.", url: BKS }],
      tips: ["เครื่องบิน: กดถามด้านล่างเพื่อเทียบสายการบิน", "ระวังเพจขายตั๋วปลอม ซื้อจากเว็บทางการเท่านั้น"] },
    en: { title: "Train & bus tickets", intro: "Book on the official sites.",
      links: [{ label: "Train — SRT D-Ticket", url: SRT }, { label: "Bus — Transport Co. (บขส.)", url: BKS }],
      tips: ["Flights: ask below to compare airlines.", "Beware of fake ticket pages. Buy only from official sites."] },
    zh: { title: "火车和巴士票", intro: "请在官方网站订票。",
      links: [{ label: "火车 — 泰国国铁 D-Ticket", url: SRT }, { label: "巴士 — 泰国国营巴士 (บขส.)", url: BKS }],
      tips: ["机票：点下方提问，比较航空公司。", "小心假售票页面，只在官网购买。"] },
  },
  money: {
    th: { title: "แลกเงิน", intro: "อัตราอ้างอิง ร้านแลกเงินจริงอาจต่างกันเล็กน้อย",
      links: [{ label: "ถามเรื่องแลกเงิน", url: SEARCH }],
      tips: ["แลกที่ร้านแลกเงินหรือธนาคารที่มีป้ายอัตราชัดเจน", "นับเงินต่อหน้าก่อนออกจากร้าน"] },
    en: { title: "Money & exchange", intro: "Reference rates. Exchange shops differ a little.",
      links: [{ label: "Ask about exchanging money", url: SEARCH }],
      tips: ["Use licensed exchange shops or banks with posted rates.", "Count your money before you leave the counter."] },
    zh: { title: "汇率与换钱", intro: "参考汇率，兑换店的实际价格略有不同。",
      links: [{ label: "咨询换钱问题", url: SEARCH }],
      tips: ["在有明码标价的正规兑换店或银行换钱。", "离开柜台前当面点清。"] },
  },
  help: {
    th: { title: "ฉุกเฉิน", intro: "กดเพื่อโทรได้เลย",
      links: [{ label: "ตำรวจท่องเที่ยว 1155", url: "tel:1155" }, { label: "การแพทย์ฉุกเฉิน 1669", url: "tel:1669" }, { label: "ตำรวจ 191", url: "tel:191" }, { label: "ดับเพลิง 199", url: "tel:199" }],
      tips: ["ตำรวจท่องเที่ยว 1155 พูดอังกฤษได้ ตลอด 24 ชั่วโมง"] },
    en: { title: "Emergency", intro: "Tap to call.",
      links: [{ label: "Tourist Police 1155 (English)", url: "tel:1155" }, { label: "Ambulance 1669", url: "tel:1669" }, { label: "Police 191", url: "tel:191" }, { label: "Fire 199", url: "tel:199" }],
      tips: ["Tourist Police 1155 speaks English, 24 hours."] },
    zh: { title: "紧急求助", intro: "点击即可拨打。",
      links: [{ label: "旅游警察 1155", url: "tel:1155" }, { label: "急救 1669", url: "tel:1669" }, { label: "报警 191", url: "tel:191" }, { label: "火警 199", url: "tel:199" }],
      tips: ["旅游警察 1155 提供英语服务，24 小时。"] },
  },
};
const UI = {
  th: { ask: "ถามเพิ่มเติม", rates: "บาทต่อ 1 หน่วย", updated: "อัปเดต", noRates: "ยังดึงอัตราไม่ได้ ลองใหม่อีกครั้ง", nav: { ride: "เรียกรถ", tickets: "ตั๋ว", money: "แลกเงิน", help: "ฉุกเฉิน" } },
  en: { ask: "Ask about this", rates: "Baht per 1 unit", updated: "Updated", noRates: "Rates are not available yet. Try again.", nav: { ride: "Ride", tickets: "Tickets", money: "Money", help: "Emergency" } },
  zh: { ask: "继续提问", rates: "1 单位可换泰铢", updated: "更新", noRates: "暂时无法获取汇率，请稍后再试。", nav: { ride: "打车", tickets: "车票", money: "换钱", help: "紧急" } },
};

export function goLang(search, phoneLang = "") {
  const asked = new URLSearchParams(search).get("lang");
  if (GO.help[asked]) return asked;
  const p = String(phoneLang).toLowerCase();
  return p.startsWith("zh") ? "zh" : p.startsWith("th") ? "th" : "en";
}

function render() {
  const params = new URLSearchParams(location.search);
  const topic = GO[params.get("t")] ? params.get("t") : "help";
  const lang = goLang(location.search, navigator.language);
  const page = GO[topic][lang];
  const ui = UI[lang];
  const el = (tag, props = {}, ...kids) => {
    const n = Object.assign(document.createElement(tag), props);
    n.append(...kids);
    return n;
  };
  document.documentElement.lang = lang;
  document.title = page.title;
  const main = document.querySelector("main");
  const nav = el("nav", { className: "topics" }, ...Object.keys(GO).map((k) =>
    el("a", { href: `/go?t=${k}&lang=${lang}`, className: k === topic ? "on" : "", textContent: ui.nav[k] })));
  const links = el("div", { className: "links" }, ...page.links.map((l) =>
    el("a", { className: "btn", href: l.url, textContent: l.label, ...(l.url.startsWith("http") ? { target: "_blank", rel: "noopener" } : {}) })));
  const tips = el("ul", { className: "tips" }, ...page.tips.map((t) => el("li", { textContent: t })));
  main.append(nav, el("h1", { textContent: page.title }), el("p", { className: "intro", textContent: page.intro }));
  if (topic === "money") {
    const box = el("div", { className: "rates", textContent: "…" });
    main.append(box);
    fetch("/api/fx").then((r) => (r.ok ? r.json() : Promise.reject())).then((fx) => {
      box.replaceChildren(el("p", { className: "small", textContent: `${ui.rates} · ${ui.updated} ${fx.at}` }),
        ...Object.entries(fx.thbPer).map(([c, v]) => el("div", { className: "rate" }, el("b", { textContent: c }), el("span", { textContent: `${v} ฿` }))));
    }).catch(() => { box.textContent = ui.noRates; });
  }
  main.append(links, tips);
  if (!page.links.some((l) => l.url === SEARCH)) main.append(el("a", { className: "btn ask", href: SEARCH, textContent: ui.ask }));
}
if (typeof document !== "undefined") render();
