import type { Pin } from "./order-message";

/**
 * ตำแหน่งของลูกค้า เก็บในเครื่องนี้เท่านั้น (spec ข้อ 2.1) — ไม่เขียนลงบัญชี
 * ใช้เรียงร้านใกล้ไปไกลในหน้า "สั่ง" และเป็นหมุดจุดส่งตั้งต้นในหน้าร้าน
 */
export const SPOT_KEY = "bowon.spot";
/** ตำแหน่งที่เก่ากว่านี้ไม่ใช้ (ไม่เป็นจุดส่งเงียบๆ) — ลูกค้ากด "ใช้ตำแหน่งตอนนี้" ใหม่ครั้งเดียว */
export const SPOT_MAX_AGE_MS = 3 * 60 * 60 * 1000;

export function readSpot(): Pin | null {
  if (typeof window === "undefined") return null;
  try {
    const v = JSON.parse(window.localStorage.getItem(SPOT_KEY) ?? "null") as (Partial<Pin> & { at?: unknown }) | null;
    if (!v || typeof v.at !== "number" || !(Date.now() - v.at <= SPOT_MAX_AGE_MS)) return null;
    if (typeof v.lat !== "number" || typeof v.lng !== "number" || !Number.isFinite(v.lat) || !Number.isFinite(v.lng)) return null;
    if (Math.abs(v.lat) > 90 || Math.abs(v.lng) > 180) return null;
    return { lat: v.lat, lng: v.lng, accuracy: typeof v.accuracy === "number" && Number.isFinite(v.accuracy) ? v.accuracy : null };
  } catch {
    return null;
  }
}

export function saveSpot(pin: Pin): void {
  try { window.localStorage.setItem(SPOT_KEY, JSON.stringify({ ...pin, at: Date.now() })); } catch { /* เครื่องปิดที่เก็บข้อมูล: ใช้ได้แค่รอบนี้ */ }
}

export function clearSpot(): void {
  try { window.localStorage.removeItem(SPOT_KEY); } catch { /* เครื่องปิดที่เก็บข้อมูล */ }
}

/** ระยะเส้นตรง (haversine) เป็นกิโลเมตร — ค่าส่งจริงยังคิดที่ฐานข้อมูล (estimate_delivery_fee) */
export function distanceKm(a: { lat: number; lng: number }, b: { lat: number; lng: number }): number {
  const rad = (d: number) => (d * Math.PI) / 180;
  const h = Math.sin(rad(b.lat - a.lat) / 2) ** 2 + Math.cos(rad(a.lat)) * Math.cos(rad(b.lat)) * Math.sin(rad(b.lng - a.lng) / 2) ** 2;
  return 2 * 6371 * Math.asin(Math.sqrt(h));
}
