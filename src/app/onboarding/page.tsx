"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { phoneFromAuthEmail, formatPhoneLocal } from "@/lib/identifier";
import { nextParam, onboardingPath } from "@/lib/next-path";
import { Button, Card, Field, Input } from "@/components/ui";
import { AuthFrame } from "@/components/AuthFrame";

const ERRORS: Record<string, string> = {
  name_required: "ใส่ชื่ออย่างน้อย 2 ตัวอักษร",
  line_taken: "บัญชี LINE นี้ผูกกับบัญชีอื่นแล้ว เข้าสู่ระบบด้วย LINE แทน",
  bad_phone: "เบอร์โทรไม่ถูกต้อง",
};

/** ทางสมัครเดียว: ทุกคนเริ่มเป็นลูกค้า ร้าน/ไรเดอร์ขอสิทธิ์เพิ่มที่ /apply */
export default function OnboardingPage() {
  const router = useRouter();
  const [ready, setReady] = useState(false);
  const [phone, setPhone] = useState("");
  const [fullName, setFullName] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [loading, setLoading] = useState(false);

  async function start(name?: string, tel?: string) {
    const { data } = await createClient().rpc("start_customer_profile", {
      ...(name ? { p_full_name: name } : {}),
      ...(tel ? { p_phone: tel } : {}),
    });
    const result = data as { ok: boolean; error?: string } | null;
    if (result?.ok) {
      router.replace(nextParam() ?? "/");
      router.refresh();
      return true;
    }
    setError(ERRORS[result?.error ?? ""] ?? "ส่งไม่สำเร็จ ลองใหม่");
    return false;
  }

  useEffect(() => {
    (async () => {
      const db = createClient();
      const { data: { user } } = await db.auth.getUser();
      if (!user) { const next = nextParam(); router.replace(next ? `/login?next=${encodeURIComponent(onboardingPath(next))}` : "/login"); return; }
      const { data: existing } = await db.from("profiles").select("id").eq("id", user.id).maybeSingle();
      if (existing) { router.replace(nextParam() ?? "/"); return; }
      // เข้าด้วย LINE: ใช้ชื่อ LINE เริ่มเลย ไม่ถามอะไร (line_user_id ที่เชื่อถือได้อยู่ใน app_metadata เท่านั้น)
      if (user.app_metadata?.line_user_id) { if (!(await start())) setReady(true); return; }
      const fromSignup = (user.user_metadata?.phone as string | undefined) ?? phoneFromAuthEmail(user.email);
      if (fromSignup) setPhone(formatPhoneLocal(fromSignup));
      setReady(true);
    })();
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, []);

  async function handleSubmit(e: React.FormEvent) {
    e.preventDefault();
    setError(null);
    setLoading(true);
    await start(fullName.trim(), phone);
    setLoading(false);
  }

  return (
    <AuthFrame maxWidth="max-w-md">
      <div className="text-center mb-6">
        <h1 className="font-display text-3xl text-indigo">บวรไทย</h1>
      </div>
      <Card>
        {!ready ? (
          <p className="text-center text-sm text-ink-soft">กำลังเตรียมบัญชี…</p>
        ) : (
          <form onSubmit={handleSubmit}>
            {!error?.startsWith("บัญชี LINE") && (
              <Field label="ชื่อที่ให้ร้านและไรเดอร์เรียก">
                <Input required minLength={2} value={fullName} onChange={(e) => setFullName(e.target.value)} />
              </Field>
            )}
            {error && <p role="alert" className="text-clay text-sm mb-3">{error}</p>}
            {error?.startsWith("บัญชี LINE") ? (
              <Link href="/login" className="text-indigo underline">เข้าสู่ระบบ</Link>
            ) : (
              <Button type="submit" className="w-full" disabled={loading}>{loading ? "กำลังบันทึก..." : "เริ่มใช้งาน"}</Button>
            )}
          </form>
        )}
      </Card>
    </AuthFrame>
  );
}
