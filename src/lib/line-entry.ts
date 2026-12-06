import { isOwner, modeHome, modesFor, pickMode, type Grant } from "@/lib/grants";

export type LineEntryRole = "auto" | "admin" | "merchant" | "driver" | "customer";

export function lineEntryRole(value: unknown): LineEntryRole {
  if (value === "agent" || value === "superadmin" || value === "admin") return "admin";
  return value === "merchant" || value === "driver" || value === "customer" ? value : "auto";
}

export type MissingRole = "merchant" | "driver" | "admin";

/**
 * ปุ่มที่กดเป็นโหมดที่บัญชีนี้ไม่มี → ให้บอกตรงๆ แทนการพาไปหน้าอื่นเงียบๆ
 * เจ้าของไม่ถือว่าขาดโหมด (ปุ่มร้านค้า/ไรเดอร์ของเจ้าของเปิดหน้าดูแทน) · สิทธิ์อ่านจาก role_grants ผ่าน modesFor
 */
export function lineEntryMissingRole(grants: Grant[], requested: LineEntryRole): MissingRole | null {
  if (isOwner(grants)) return null;
  const modes = modesFor(grants);
  if (requested === "merchant" && !modes.includes("merchant")) return "merchant";
  if (requested === "driver" && !modes.includes("driver")) return "driver";
  if (requested === "admin" && !modes.includes("team")) return "admin";
  return null;
}

/** Requested menu items choose a destination, never grant a role or area. */
export function lineEntryPath(grants: Grant[], requested: LineEntryRole): string {
  // เจ้าของไม่มีหน้าร้านหรือหน้าไรเดอร์ของตัวเอง: ปุ่มร้านค้า/ไรเดอร์ เปิดหน้าของร้าน/ไรเดอร์จริงแบบอ่านอย่างเดียว (ดู /view-as?demo=)
  if (isOwner(grants) && (requested === "merchant" || requested === "driver")) return `/view-as?demo=${requested}`;
  if (requested === "admin" && modesFor(grants).includes("team")) return "/admin";
  if (requested === "customer") return modeHome("customer");
  if (requested === "merchant" || requested === "driver") return modeHome(requested);
  return modeHome(pickMode(undefined, grants));
}
