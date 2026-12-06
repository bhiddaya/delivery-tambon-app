import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { createClient, isSupabaseConfigured } from "@/lib/supabase/server";
import type { UserRole } from "@/lib/domain";
import type { Tables } from "@/lib/types";
import { isOwner, loadGrants, modesFor, type Grant, type Mode } from "@/lib/grants";

/**
 * บทบาทที่มี "หลังบ้าน" ของตัวเอง — เงิน ราคาสินค้า การรับงาน การอนุมัติคน
 *
 * เจ้าของอนุมัติ 14 ต.ค. 2569: ใช้ LINE ที่ยืนยันตัวตนแล้วเข้าบัญชีเดิมได้
 * สิทธิ์ดู/แก้ไขยังตรวจบทบาท การแต่งตั้ง และ RLS เดิม ไม่เชื่อ LINE ID จาก URL
 */
const BACK_OFFICE_ROLES: UserRole[] = ["driver", "merchant", "admin", "superadmin"];

/** บทบาทที่ส่วนกลางเปิดดูแทนได้ — ตั้ง cookie ที่ /view-as */
export const VIEW_AS_COOKIE = "view_as";
const VIEW_AS_ROLES: UserRole[] = ["merchant", "driver", "customer"];

/**
 * ตรวจสอบว่าผู้ใช้ล็อกอินแล้ว มีโปรไฟล์ และบทบาทตรงกับที่หน้านี้ต้องการ
 * ถ้าไม่ผ่านเงื่อนไข จะ redirect ไปหน้าที่เหมาะสมให้อัตโนมัติ
 */
export async function requireRole(role: UserRole, nextPath?: string): Promise<{
  userId: string;
  email: string | null;
  profile: Tables<"profiles">;
  grants: Grant[];
  viewAs?: boolean;
}> {
  // ยังไม่ได้ตั้งค่า — ส่งกลับหน้าแรกที่อธิบายวิธีแก้ไว้แล้ว
  if (!isSupabaseConfigured()) redirect("/");

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) redirect(nextPath ? `/login?next=${encodeURIComponent(nextPath)}` : "/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("*")
    .eq("id", user.id)
    .maybeSingle();

  if (!profile) redirect("/onboarding");

  // ระวัง: นี่คุมแค่ "เข้าหน้าไหนได้" เท่านั้น สิทธิ์เห็นข้อมูลจริง ๆ ยังคุมด้วย RLS ที่ฐานข้อมูล
  // สิทธิ์มาจาก role_grants (ไม่อ่าน profile.role / admin_scopes แล้ว)
  const grants = await loadGrants(supabase, profile.id);
  const modes = modesFor(grants);
  //
  // โหมด "ดูแทน" (13 ต.ค. 2569): เจ้าของเลือกคนจากหน้า ร้านและไรเดอร์ → cookie view_as
  // แล้วเปิดหน้าของโหมดนั้นด้วยโปรไฟล์ของเขา AppShell ปิดทุกปุ่ม (อ่านอย่างเดียว)
  // ข้อมูลที่เห็นยังคุมด้วย RLS ของเจ้าของเอง ไม่ได้สวมสิทธิ์ของคนนั้น
  let viewAs: { profile: Tables<"profiles">; grants: Grant[] } | null = null;
  if (isOwner(grants) && VIEW_AS_ROLES.includes(role)) {
    const id = (await cookies()).get(VIEW_AS_COOKIE)?.value;
    const { data } = id ? await supabase.from("profiles").select("*").eq("id", id).maybeSingle() : { data: null };
    if (data) {
      const theirs = await loadGrants(supabase, data.id); // ทีมงานอ่าน grant ของคนอื่นได้ตาม RLS
      if (role === "customer" || modesFor(theirs).includes(role as Mode)) viewAs = { profile: data, grants: theirs };
    }
  }
  // หน้าทีมงาน (/admin) = โหมด team (staff หรือ owner อนุมัติ) · ตัวแทนตำบลยกเลิกแล้วตาม decision c4a4fa4c
  const own =
    role === "customer" ? true
    : role === "merchant" || role === "driver" ? modes.includes(role)
    : role === "admin" ? modes.includes("team")
    : isOwner(grants);
  const allowed = own || viewAs !== null;
  // ไม่เด้งเงียบ: บอกเหตุผลที่ /no-access (หน้านั้นใช้ requireSession จึงไม่วน)
  if (!allowed) redirect(`/no-access?need=${role}`);

  // Password หรือ LINE ที่ server ยืนยันแล้ว และ session ต้องยังไม่ถูกเพิกถอน
  if (BACK_OFFICE_ROLES.includes(role)) {
    const { data: validSession, error } = await supabase.rpc("backoffice_session_valid");
    if (error || validSession !== true) redirect("/no-access?need=login");
  }

  if (viewAs) return { userId: viewAs.profile.id, email: null, profile: viewAs.profile, grants: viewAs.grants, viewAs: true };
  return { userId: user.id, email: user.email ?? null, profile, grants };
}

/**
 * เหมือน requireRole แต่ไม่สนว่าบทบาทไหน — ขอแค่ล็อกอินและมีโปรไฟล์แล้ว
 *
 * ใช้กับหน้าที่ทุกบทบาทเข้าได้เหมือนกัน เช่นหน้าบัญชีของฉัน
 * แยกออกมาแทนที่จะให้ requireRole รับ array เพราะเจตนาต่างกันชัดเจน:
 * อันนั้นคือ "หน้านี้ของบทบาทนี้" อันนี้คือ "หน้านี้ของทุกคน"
 */
export async function requireSession(nextPath?: string): Promise<{
  userId: string;
  email: string | null;
  profile: Tables<"profiles">;
  grants: Grant[];
}> {
  if (!isSupabaseConfigured()) redirect("/");

  const supabase = await createClient();
  const {
    data: { user },
  } = await supabase.auth.getUser();

  if (!user) redirect(nextPath ? `/login?next=${encodeURIComponent(nextPath)}` : "/login");

  const { data: profile } = await supabase
    .from("profiles")
    .select("*")
    .eq("id", user.id)
    .maybeSingle();

  if (!profile) redirect(nextPath ? `/onboarding?next=${encodeURIComponent(nextPath)}` : "/onboarding");

  return { userId: user.id, email: user.email ?? null, profile, grants: await loadGrants(supabase, profile.id) };
}
