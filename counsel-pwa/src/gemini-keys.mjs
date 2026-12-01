// คีย์ Gemini: ใช้แผนฟรีก่อน โควตาฟรีหมดแล้วใช้แผนเสียเงิน (เจ้าของสั่ง 25 พ.ย. 2569)
// เห็น error โควตา (429 / RESOURCE_EXHAUSTED / "exceeded your current quota") -> ใช้คีย์เสียเงิน PAID_HOURS ชั่วโมง
// แล้วกลับไปลองคีย์ฟรีใหม่ (โควตาฟรีรีเซ็ตรายวันและรายนาที) ไม่มีคีย์เสียเงิน = ใช้คีย์ฟรีอย่างเดียวเหมือนเดิม
// ponytail: จำสถานะในหน่วยความจำของเซิร์ฟเวอร์ รีสตาร์ตแล้วเริ่มที่คีย์ฟรีใหม่
export const PAID_HOURS = 1;
export const isQuotaError = (message) => /quota|RESOURCE_EXHAUSTED|\b429\b/i.test(String(message || ""));

// Paxa / ElevenLabs: 429 = แผนฟรีทำพร้อมกันไม่ได้ (ยังไม่หมด) ไม่ใช่โควตาหมด  หมดจริง = 402 / เครดิต / quota_exceeded
export const isOutOfCredits = (message) => /quota|credit|402/i.test(String(message || ""));

// กติกาเจ้าของ 1 ธ.ค. 2569 ใช้กับ Gemini, Paxa และ ElevenLabs: ใช้แบบฟรีก่อน หมดแล้วจึงใช้แบบจ่ายเงิน
export function createKeyPicker(freeKey, paidKey, now = () => Date.now(), isQuota = isQuotaError) {
  let paidUntil = 0;
  return {
    current: () => (paidKey && now() < paidUntil ? paidKey : freeKey),
    // true = เพิ่งสลับไปคีย์เสียเงิน (ควรต่อใหม่)
    noteError(message) {
      if (!paidKey || !isQuota(message) || now() < paidUntil) return false;
      paidUntil = now() + PAID_HOURS * 3_600_000;
      console.log(`gemini: free quota hit (${String(message).slice(0, 80)}), paid key for ${PAID_HOURS} h`);
      return true;
    },
  };
}

// ทำงานด้วยคีย์ที่ใช้อยู่ ถ้าคีย์ฟรีหมดโควตา สลับไปคีย์เสียเงินแล้วทำงานเดิมซ้ำทันที (ผู้ใช้ไม่เห็นว่าล้ม)
// keys = ตัวเลือกคีย์ หรือคีย์เดียว (ข้อความ) ก็ได้
export async function withKeys(keys, job) {
  const picker = typeof keys === "string" ? { current: () => keys, noteError: () => false } : keys;
  const key = picker.current();
  try {
    return await job(key);
  } catch (e) {
    picker.noteError(e.message);
    if (picker.current() !== key) return job(picker.current());
    throw e;
  }
}
