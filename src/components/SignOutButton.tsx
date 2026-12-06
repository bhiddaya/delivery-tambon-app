"use client";

import { useState } from "react";
import { useRouter } from "next/navigation";
import { LogOut } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { useLiff } from "@/components/LiffProvider";
import { clearSpot } from "@/rebuilt/customer-spot";

/** ปุ่มออกจากระบบ ใช้ทั้งเมนูของ AppShell และหน้าบัญชีของฉัน */
export default function SignOutButton({ className }: { className?: string }) {
  const router = useRouter();
  const liff = useLiff();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  async function signOut() {
    setBusy(true); setError("");
    try {
      const result = await createClient().auth.signOut();
      if (result.error) { setError("ออกจากระบบไม่สำเร็จ ลองอีกครั้ง"); return; }
      if (!liff.isInClient) liff.logout(); // ออกจาก LINE ในเบราว์เซอร์ด้วย ไม่งั้นคนถัดไปบนเครื่องนี้โดนเข้าเป็นคนเดิม
      clearSpot(); // คนถัดไปที่ใช้เครื่องนี้ต้องไม่ได้ตำแหน่งของคนก่อน
      router.push("/delivery"); router.refresh();
    } catch { setError("ออกจากระบบไม่สำเร็จ ลองอีกครั้ง"); }
    finally { setBusy(false); }
  }
  return <>
    <button type="button" onClick={signOut} disabled={busy} className={className}><LogOut size={18} aria-hidden="true" />{busy ? "กำลังออก…" : "ออกจากระบบ"}</button>
    {error && <p role="alert" className="mt-2 text-sm text-clay">{error}</p>}
  </>;
}
