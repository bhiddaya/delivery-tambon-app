import type { SupabaseClient } from "@supabase/supabase-js";
import type { Database } from "@/lib/types";

export type GrantKind = "merchant" | "driver" | "staff" | "owner";
export type GrantStatus = "pending" | "approved" | "rejected" | "suspended";
export type Grant = { id: string; kind: GrantKind; status: GrantStatus; reason: string | null; created_at: string; approved_at: string | null };
/** โหมดที่ผู้ใช้สลับใช้งานได้ในบัญชีเดียว */
export type Mode = "customer" | "merchant" | "driver" | "team";

/** จำโหมดล่าสุดของเครื่องนี้ (ตั้งโดย ModeSwitch) */
export const MODE_COOKIE = "bowon_mode";
export const MODE_LABEL: Record<Mode, string> = { customer: "ลูกค้า", merchant: "ร้านค้า", driver: "ไรเดอร์", team: "ทีมงาน" };

export function grantStatus(grants: Grant[], kind: GrantKind): GrantStatus | null {
  return grants.find((g) => g.kind === kind)?.status ?? null;
}

export const isOwner = (grants: Grant[]): boolean => grantStatus(grants, "owner") === "approved";

/** ลูกค้าเสมอ · ร้านค้า/ไรเดอร์ เมื่อสมัครแล้ว (รออนุมัติ/อนุมัติ/ถูกพัก) · ทีมงานเมื่อ staff หรือ owner อนุมัติ */
export function modesFor(grants: Grant[]): Mode[] {
  const applied = (k: GrantKind) => ["pending", "approved", "suspended"].includes(grantStatus(grants, k) ?? "");
  const modes: Mode[] = ["customer"];
  if (applied("merchant")) modes.push("merchant");
  if (applied("driver")) modes.push("driver");
  if (grantStatus(grants, "staff") === "approved" || isOwner(grants)) modes.push("team");
  return modes;
}

// ponytail: customer ยังชี้ /customer จนกว่า 2C ย้ายหน้าแรกลูกค้าเป็น /delivery
export function modeHome(mode: Mode): string {
  return { customer: "/customer", merchant: "/merchant/orders", driver: "/driver", team: "/admin" }[mode];
}

/** โหมดที่จำไว้ถ้ายังใช้ได้ ไม่งั้น ร้านค้า > ไรเดอร์ > ลูกค้า (ไม่เลือกทีมงานให้เอง) */
export function pickMode(saved: string | undefined, grants: Grant[]): Mode {
  const modes = modesFor(grants);
  const found = modes.find((m) => m === saved);
  if (found) return found;
  return modes.includes("merchant") ? "merchant" : modes.includes("driver") ? "driver" : "customer";
}

/** อ่านตาม RLS: เจ้าของบัญชีเห็นของตัวเอง ทีมงานเห็นทุกคน */
export async function loadGrants(db: SupabaseClient<Database>, profileId: string): Promise<Grant[]> {
  const { data, error } = await db.from("role_grants").select("id, kind, status, reason, created_at, approved_at").eq("profile_id", profileId);
  if (error) throw new Error("โหลดสิทธิ์ไม่สำเร็จ");
  return (data ?? []) as Grant[];
}
