import { homePathFor, ROLE_LABEL, type UserRole } from "@/lib/domain";

/** ข้อความหน้า /no-access: ประโยคเดียวบอกเหตุผล + ปุ่มเดียวไปต่อ · ไม่แสดงค่า need ที่มาจาก URL */
export function noAccessMessage(need: string | undefined, mine: UserRole): { title: string; action: { href: string; label: string } } {
  if (need === "login") return { title: "หน้านี้ต้องเข้าด้วย LINE หรือรหัสผ่าน", action: { href: "/login", label: "เข้าสู่ระบบอีกครั้ง" } };
  const home = { href: homePathFor(mine), label: "ไปหน้าของฉัน" };
  if (need && Object.hasOwn(ROLE_LABEL, need)) return { title: `หน้านี้สำหรับ${ROLE_LABEL[need as UserRole]} บัญชีนี้เป็น${ROLE_LABEL[mine]}`, action: home };
  return { title: "เปิดหน้านี้ไม่ได้", action: home };
}
