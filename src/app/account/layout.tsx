import { cookies } from "next/headers";
import { requireSession } from "@/lib/auth-guard";
import { SessionProvider } from "@/lib/session-context";
import AppShell from "@/components/AppShell";
import { MODE_COOKIE, pickMode } from "@/lib/grants";

export default async function AccountLayout({ children }: { children: React.ReactNode }) {
  const session = await requireSession();
  // หน้าบัญชีอยู่ในโหมดที่ผู้ใช้มาจาก (จากคุกกี้) ไม่ใช่บทบาทในโปรไฟล์ และไม่เขียนคุกกี้ทับ
  const mode = pickMode((await cookies()).get(MODE_COOKIE)?.value, session.grants);
  return (
    <SessionProvider value={session}>
      <AppShell role={mode === "team" ? "admin" : mode} remember={false}>{children}</AppShell>
    </SessionProvider>
  );
}
