import type { Metadata } from "next";
import Link from "next/link";
import { ShoppingBag } from "lucide-react";
import AppShell from "@/components/AppShell";
import LineLoginButton from "@/components/LineLoginButton";
import { loadGrants } from "@/lib/grants";
import { SessionProvider, type SessionValue } from "@/lib/session-context";
import { createClient, isSupabaseConfigured } from "@/lib/supabase/server";
import OrderHome from "@/rebuilt/OrderHome";

export const dynamic = "force-dynamic";
export const metadata: Metadata = {
  title: "บวรไทย Delivery — ใกล้บ้าน ส่งถึงมือ",
  description: "บอกตำแหน่งหรือเลือกตำบลของคุณ แล้วสั่งอาหารและของใช้จากร้านในชุมชนผ่านบวรไทย พร้อมช่องทางสมัครร้านค้าและไรเดอร์",
};

/** หน้าลูกค้าหน้าเดียว: ปุ่ม LINE และแอปเปิดหน้านี้เหมือนกัน (ล็อกอินแล้วอยู่ในกรอบแอป ยังไม่ล็อกอินเห็นกรอบสาธารณะ) */
export default async function DeliveryPage() {
  let session: SessionValue | null = null;
  if (isSupabaseConfigured()) {
    try {
      const supabase = await createClient();
      const { data: { user } } = await supabase.auth.getUser();
      const { data: profile } = user ? await supabase.from("profiles").select("*").eq("id", user.id).maybeSingle() : { data: null };
      if (user && profile) {
        const grants = await loadGrants(supabase, profile.id);
        session = { userId: user.id, email: user.email ?? null, profile, grants };
      }
    } catch { /* อ่านบัญชีไม่ได้: แสดงกรอบสาธารณะ ยังสั่งได้ */ }
  }
  if (session) return <SessionProvider value={session}><AppShell role="customer"><OrderHome /></AppShell></SessionProvider>;
  return <div className="min-h-screen bg-[#fbfaf6] text-[#1c2333]">
    <header className="border-b border-[#e7e9e1] bg-white">
      <div className="mx-auto flex max-w-6xl flex-wrap items-center justify-between gap-4 px-5 py-4 sm:px-8">
        <Link href="/delivery" aria-label="บวรไทย Delivery หน้าหลัก" className="flex items-center gap-3">
          <span className="flex h-11 w-11 items-center justify-center rounded-2xl bg-[#2e3e68] text-white"><ShoppingBag size={24} aria-hidden="true" /></span>
          <span><span className="block font-display text-xl text-[#2e3e68]">บวรไทย</span><span className="text-[11px] tracking-widest text-[#5b6478]">DELIVERY • ชุมชนของเรา</span></span>
        </Link>
        <div className="flex flex-wrap items-center gap-3"><LineLoginButton hideInApp /><Link href="/login" className="inline-flex min-h-11 items-center text-sm font-semibold text-[#2e3e68]">เบอร์โทร หรือ อีเมล</Link></div>
      </div>
    </header>
    <main className="mx-auto max-w-6xl px-5 py-6 sm:px-8">
      <OrderHome />
      <p className="mt-8 flex flex-wrap gap-5 text-sm font-semibold text-[#2e3e68]"><Link href="/apply?kind=merchant" className="inline-flex min-h-11 items-center">อยากเปิดร้าน</Link><Link href="/apply?kind=driver" className="inline-flex min-h-11 items-center">อยากเป็นไรเดอร์</Link></p>
    </main>
  </div>;
}
