import { ROLE_LABEL, type UserRole } from "@/lib/domain";
import { MODE_LABEL, modeHome, type GrantStatus, type Mode } from "@/lib/grants";

const APPLY = {
  merchant: { title: "หน้านี้สำหรับร้านค้า บัญชีนี้ยังไม่ได้เปิดร้าน", action: { href: "/apply?kind=merchant", label: "สมัครเปิดร้าน" } },
  driver: { title: "หน้านี้สำหรับไรเดอร์ บัญชีนี้ยังไม่ได้สมัครไรเดอร์", action: { href: "/apply?kind=driver", label: "สมัครเป็นไรเดอร์" } },
};

/** ข้อความหน้า /no-access: ประโยคเดียวบอกเหตุผล + ปุ่มเดียวไปต่อ · ไม่แสดงค่า need ที่มาจาก URL */
export function noAccessMessage(need: string | undefined, mode: Mode, applied: GrantStatus | null): { title: string; action: { href: string; label: string } } {
  if (need === "login") return { title: "หน้านี้ต้องเข้าด้วย LINE หรือรหัสผ่าน", action: { href: "/login", label: "เข้าสู่ระบบอีกครั้ง" } };
  if ((need === "merchant" || need === "driver") && (applied === null || applied === "rejected")) return APPLY[need];
  const home = { href: modeHome(mode), label: "ไปหน้าของฉัน" };
  if (need && Object.hasOwn(ROLE_LABEL, need)) return { title: `หน้านี้สำหรับ${ROLE_LABEL[need as UserRole]} บัญชีนี้ใช้งานเป็น${MODE_LABEL[mode]}`, action: home };
  return { title: "เปิดหน้านี้ไม่ได้", action: home };
}
