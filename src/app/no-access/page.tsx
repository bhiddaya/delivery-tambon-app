import Link from "next/link";
import { Lock } from "lucide-react";
import { requireSession } from "@/lib/auth-guard";
import { noAccessMessage } from "@/lib/no-access";
import { primaryButton } from "@/rebuilt/primitives";

// ปลายทางของ requireRole เมื่อเข้าไม่ได้ — ห้ามเรียก requireRole ที่นี่ ไม่งั้นวน
export default async function NoAccessPage({ searchParams }: { searchParams: Promise<{ need?: string | string[] }> }) {
  const { need } = await searchParams;
  const { profile } = await requireSession();
  const { title, action } = noAccessMessage(typeof need === "string" ? need : undefined, profile.role);
  return <main className="flex min-h-dvh flex-col items-center justify-center gap-5 bg-paper px-6 text-center text-ink">
    <Lock size={48} className="text-ink-soft" aria-hidden="true" />
    <h1 className="max-w-md text-2xl font-semibold leading-snug">{title}</h1>
    <Link href={action.href} className={`${primaryButton} w-full max-w-xs`}>{action.label}</Link>
  </main>;
}
