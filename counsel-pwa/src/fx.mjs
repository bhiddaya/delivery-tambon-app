// อัตราแลกเปลี่ยนอ้างอิง (ไม่ใช่ราคาร้านแลกเงิน) สำหรับปุ่มแลกเงินของเมนูต่างชาติ (/go?t=money)
// และการ์ดอัตราแลกเปลี่ยนในแชท LINE (แทนข้อความ "เร็ว ๆ นี้") แหล่งฟรีไม่ต้องสมัคร อัปเดตวันละครั้ง
// เก็บไว้ 1 ชม. แหล่งล่มให้ค่าล่าสุดที่มี พร้อม stale: true
const SOURCE = "https://open.er-api.com/v6/latest/THB";
export const CURRENCIES = ["USD", "CNY", "EUR", "JPY", "GBP", "KRW"];
// บาทต่อ 1 หน่วย: ตั้งแต่ 1 บาทเก็บ 2 ตำแหน่ง ต่ำกว่า 1 บาท (เยน วอน) เก็บ 4 ตำแหน่ง ไม่งั้น 0.0236 กลายเป็น 0.03
const roundRate = (n) => (n >= 1 ? Math.round(n * 100) / 100 : Math.round(n * 10_000) / 10_000);

export function createFx({ fetchFn = fetch, now = Date.now, ttlMs = 3_600_000 } = {}) {
  let last = null; // { at, source, thbPer }
  let fetchedAt = -Infinity;
  return {
    async rates() {
      if (last && now() - fetchedAt < ttlMs) return { ...last, stale: false };
      try {
        const res = await fetchFn(SOURCE, { signal: AbortSignal.timeout(10_000) });
        const body = await res.json();
        if (!res.ok || body.result !== "success") throw new Error(`fx HTTP ${res.status}`);
        const thbPer = Object.fromEntries(CURRENCIES.map((c) => [c, roundRate(1 / body.rates[c])]));
        last = { at: body.time_last_update_utc, source: "open.er-api.com", thbPer };
        fetchedAt = now();
        return { ...last, stale: false };
      } catch (e) {
        if (last) return { ...last, stale: true };
        throw e;
      }
    },
  };
}
