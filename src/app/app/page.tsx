import { cookies } from "next/headers";
import { redirect } from "next/navigation";
import { createClient, isSupabaseConfigured } from "@/lib/supabase/server";
import { requireSession } from "@/lib/auth-guard";
import { MODE_COOKIE, modeHome, pickMode } from "@/lib/grants";

export default async function AppEntry() {
  if (!isSupabaseConfigured()) redirect("/delivery");
  const {
    data: { user },
  } = await (await createClient()).auth.getUser();
  if (!user) redirect("/delivery");
  const { grants } = await requireSession();
  // Destination layouts enforce each mode's guard and password checks.
  redirect(modeHome(pickMode((await cookies()).get(MODE_COOKIE)?.value, grants)));
}
