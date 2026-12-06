import { Bike, CheckCircle2, ClipboardList, LayoutDashboard, MapPin, Newspaper, Settings, Store, UserRound, Wallet, type LucideIcon } from "lucide-react";
import type { UserRole } from "@/lib/domain";

export type NavItem = { href: string; label: string; icon: LucideIcon };

// เมนูล่างไม่เกิน 4 ปุ่ม รวมปุ่ม "เพิ่มเติม" (main = ปุ่มล่าง, more = อยู่ใน "เพิ่มเติม")
// หน้าตัวแทนตำบล (/admin/workspace, /admin/accounts) ซ่อนจากเมนูตาม decision c4a4fa4c แต่หน้ายังเปิดด้วย URL ได้
const account: NavItem = { href: "/account", label: "บัญชี", icon: UserRound };
const teamMain: NavItem[] = [
  { href: "/admin", label: "วันนี้", icon: LayoutDashboard },
  { href: "/admin/orders", label: "ออเดอร์", icon: ClipboardList },
  { href: "/admin/people", label: "คน", icon: Store },
];
const teamMore: NavItem[] = [
  { href: "/admin/approvals", label: "อนุมัติสมาชิก", icon: CheckCircle2 },
  { href: "/admin/board", label: "ประกาศและเรื่องร้องเรียน", icon: Newspaper },
  { href: "/admin/tambon-page", label: "ข้อมูลหน้าตำบล", icon: MapPin },
  { href: "/admin/settings", label: "ตั้งค่าตำบล", icon: Settings },
  { href: "/admin/referrals", label: "ส่วนแบ่งผู้แนะนำ", icon: Wallet },
  { href: "/account", label: "บัญชีของฉัน", icon: UserRound },
];

const NAV: Record<UserRole, { main: NavItem[]; more: NavItem[] }> = {
  customer: { main: [{ href: "/delivery", label: "สั่ง", icon: Store }, { href: "/customer/orders", label: "ออเดอร์", icon: ClipboardList }, account], more: [] },
  merchant: { main: [{ href: "/merchant/orders", label: "ออเดอร์เข้า", icon: ClipboardList }, { href: "/merchant", label: "เมนูร้าน", icon: Store }, { href: "/merchant/earnings", label: "รายรับ", icon: Wallet }, account], more: [] },
  driver: { main: [{ href: "/driver", label: "งาน", icon: Bike }, { href: "/driver/earnings", label: "รายรับ", icon: Wallet }, account], more: [] },
  admin: { main: teamMain, more: teamMore },
  superadmin: { main: teamMain, more: [...teamMore, { href: "/finance/cashbook", label: "บัญชีโครงการดิลิเวอรี่", icon: Wallet }] },
};

export function navFor(role: UserRole): { main: NavItem[]; more: NavItem[] } {
  return NAV[role];
}
