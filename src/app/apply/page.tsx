import { cookies } from "next/headers";
import { requireSession } from "@/lib/auth-guard";
import { SessionProvider } from "@/lib/session-context";
import AppShell from "@/components/AppShell";
import { MODE_COOKIE, pickMode } from "@/lib/grants";
import ApplyForm from "./ApplyForm";

export default async function ApplyPage({ searchParams }: { searchParams: Promise<{ kind?: string | string[] }> }) {
  const { kind } = await searchParams;
  const session = await requireSession(typeof kind === "string" ? `/apply?kind=${kind}` : "/apply");
  const mode = pickMode((await cookies()).get(MODE_COOKIE)?.value, session.grants);
  return (
    <SessionProvider value={session}>
      <AppShell role={mode === "team" ? "admin" : mode} remember={false}><ApplyForm /></AppShell>
    </SessionProvider>
  );
}
