// หน้าบริการทั้งหมดแบบเต็มจอใน LINE (LIFF 2011443365-Lbfb9wYm, endpoint /liff/services)
// ภาพปุ่มทั้งหมดคือภาพแบบของเจ้าของ (assets/liff-services.webp 941x1672) วางปุ่มโปร่งใสทับตามพิกัดภาพ
// กดปุ่ม = ส่งคำสั่งเดิมของริชเมนูเข้าแชท (liff.sendMessages ต้องมี scope chat_message.write) แล้วปิดหน้า บริการเดิมตอบในแชท
export const LIFF_ID = "2011443365-Lbfb9wYm";
export const IMG = { src: "/assets/liff-services.webp", w: 941, h: 1672 };
export const FOOD_LIFF = "https://liff.line.me/2011443365-RD1UinVM/liff";
export const VOICE_URL = "https://counsel.srv2091778.hstgr.cloud/?mode=search&voice=1"; // ไมค์ในหน้าต่าง LINE มักใช้ไม่ได้ จึงเปิดเบราว์เซอร์

const COLS = [12, 245, 475, 705];
const row = (y, h, items) => items.map(([label, act], i) => ({ label, x: COLS[i], y, w: 225, h, ...act }));
const say = (text) => ({ say: text });
const soon = { soon: true }; // ยังไม่มีหลังบ้าน: กดแล้วขึ้นภาพปุ่มไว้ก่อน (เจ้าของสั่ง 3 ธ.ค. 69)

export const TILES = [
  ...row(215, 168, [["สั่งอาหาร", { go: FOOD_LIFF }], ["สมัครใช้งาน", say("สมัครใช้งาน")], ["Auto Clip", say("คลิปสั้น")], ["เทียบราคาสินค้า", say("เทียบราคา")]]),
  ...row(392, 166, [["ค้นหาสถานที่", say("ค้นหาสถานที่")], ["จองตั๋วเดินทาง", say("จองตั๋วเดินทาง")], ["แปลภาษา", say("แปล")], ["จ่ายภาษี", say("จ่ายภาษี")]]),
  { label: "ที่ปรึกษากฎหมาย", x: 15, y: 577, w: 450, h: 273, ...say("ที่ปรึกษากฎหมาย") },
  { label: "เรียกรถการเกษตร", x: 476, y: 577, w: 450, h: 273, ...say("จ้างรถการเกษตร") },
  { label: "เรียกรถส่วนบุคคล", x: 15, y: 860, w: 450, h: 255, ...say("เรียกรถ/ส่งคน") },
  { label: "ปรึกษาปัญหาชีวิต", x: 476, y: 860, w: 450, h: 255, ...say("ปรึกษาปัญหาชีวิต") },
  { label: "กดพูด บอกสิ่งที่ต้องการ", x: 291, y: 686, w: 356, h: 356, round: true, open: VOICE_URL }, // อยู่หลังสี่ช่องกลาง จึงกดได้ก่อน
  ...row(1136, 182, [["ปลูกต้นไม้ตำบล", say("ปลูกต้นไม้ตำบล")], ["Auto Ebook", say("ทำ ebook")], ["เรียนรู้ตามลำดับ", say("เรียนรู้ตามลำดับ")], ["ธรรมะ", say("เรียนพุทธยาน")]]),
  ...row(1328, 172, [["งานของฉัน", soon], ["บัญชีของฉัน", soon], ["โหมดทำงาน", soon], ["ช่วยเหลือ", { sheet: "help" }]]),
  { label: "พิมพ์แทน", x: 35, y: 1525, w: 870, h: 112, close: true },
  { label: "ปิด", x: 35, y: 22, w: 90, h: 86, close: true },
  { label: "ค้นหาทั่วไทย", x: 762, y: 22, w: 86, h: 86, sheet: "search" },
  { label: "ช่วยเหลือ", x: 850, y: 22, w: 80, h: 86, sheet: "help" },
];

export const SHEETS = {
  search: { title: "ค้นหาทั่วไทย", note: "ถามเรื่องที่เที่ยว ร้าน ที่พัก การเดินทาง อากาศ หรือข่าว แล้วระบบตอบในแชท", ask: "ค้นหา " },
  help: {
    title: "ช่วยเหลือ",
    note: "กดปุ่มบริการ แล้วระบบตอบในแชท\nกดพูด: คุยด้วยเสียงในเบราว์เซอร์\nพิมพ์แทน: กลับไปพิมพ์ในแชท",
    options: [["ติดต่อทีมบวรไทย", "ส่งข้อความ"]],
  },
};

const pct = (v, of) => `${((v / of) * 100).toFixed(3)}%`;

function render() {
  const board = document.querySelector(".board");
  const sheet = document.querySelector("#sheet");
  const ready = (async () => {
    try { await liff.init({ liffId: LIFF_ID }); return true; } catch { return false; }
  })();
  const inLine = async () => (await ready) && liff.isInClient();

  function show(title, note, build) {
    sheet.querySelector("h2").textContent = title;
    sheet.querySelector("p").textContent = note;
    const box = sheet.querySelector(".opts");
    box.replaceChildren();
    build?.(box);
    sheet.showModal();
  }

  async function send(text) {
    if (!(await inLine())) return show("เปิดจาก LINE", `เปิดหน้านี้จากเมนูในแชท LINE บวรไทย หรือพิมพ์ "${text}" ในแชท`);
    try {
      await liff.sendMessages([{ type: "text", text }]);
      liff.closeWindow();
    } catch {
      show("ส่งไม่ได้", `พิมพ์ "${text}" ในแชทแทนได้เลยครับ`);
    }
  }

  const button = (label, onClick) => {
    const b = document.createElement("button");
    b.className = "opt";
    b.textContent = label;
    b.onclick = onClick;
    return b;
  };

  function openSheet(name) {
    const s = SHEETS[name];
    show(s.title, s.note, (box) => {
      if (s.ask) {
        const input = Object.assign(document.createElement("input"), { type: "search", placeholder: "เช่น พรุ่งนี้ฝนตกที่ภูเก็ตไหม", enterKeyHint: "send" });
        const go = () => input.value.trim() && send(s.ask + input.value.trim());
        input.onkeydown = (e) => e.key === "Enter" && go();
        box.append(input, button("ส่งคำถาม", go));
        setTimeout(() => input.focus(), 50);
      }
      for (const [label, text] of s.options || []) box.append(button(label, () => send(text)));
    });
  }

  function soonSheet(t) {
    show(t.label, "บริการนี้ยังไม่เปิด กำลังเตรียมให้ใช้ได้ครับ", (box) => {
      const pic = document.createElement("div");
      pic.className = "pic";
      pic.style.aspectRatio = `${t.w} / ${t.h}`;
      pic.style.backgroundImage = `url(${IMG.src})`;
      pic.style.backgroundSize = `${(IMG.w / t.w) * 100}% auto`;
      pic.style.backgroundPosition = `${(t.x / (IMG.w - t.w)) * 100}% ${(t.y / (IMG.h - t.h)) * 100}%`;
      box.append(pic);
    });
  }

  async function act(t) {
    if (t.say) return send(t.say);
    if (t.soon) return soonSheet(t);
    if (t.sheet) return openSheet(t.sheet);
    if (t.go) return void (location.href = t.go);
    if (t.open) return (await inLine()) ? liff.openWindow({ url: t.open, external: true }) : void (location.href = t.open);
    if (t.close) return (await inLine()) ? liff.closeWindow() : history.back();
  }

  for (const t of TILES) {
    const b = document.createElement("button");
    b.setAttribute("aria-label", t.label);
    if (t.round) b.className = "round";
    Object.assign(b.style, { left: pct(t.x, IMG.w), top: pct(t.y, IMG.h), width: pct(t.w, IMG.w), height: pct(t.h, IMG.h) });
    b.onclick = () => act(t);
    board.append(b);
  }
}

if (typeof document !== "undefined") render();
