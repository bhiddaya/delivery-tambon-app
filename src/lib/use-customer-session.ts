"use client";
import { useCallback, useEffect, useState } from "react";
import { useLiff } from "@/components/LiffProvider";
import { useLiffBase } from "@/lib/liff-base";
import { useLineSession } from "@/lib/use-line-session";
import { createClient } from "@/lib/supabase/client";
import type { LiffContextValue } from "@/components/LiffProvider";
import type { Tables } from "@/lib/types";

type Web = { profile: Tables<"profiles"> | null; user: boolean; ready: boolean; error: string };

/** One customer session for LINE, the app and the web: inside LINE the LINE token decides, elsewhere the browser's Supabase user does. Both hooks run every render (rules of hooks). */
export function useCustomerSession(): { ready: boolean; profile: Tables<"profiles"> | null; needLogin: boolean; error: string; reload: () => void; liff: LiffContextValue } {
  // The LINE token is exchanged only inside LINE or the Mini App (/llp); on the web a leftover LIFF login must not replace the browser's account.
  const liff = useLiff();
  const base = useLiffBase();
  const inLine = liff.isInClient || base === "/llp";
  const line = useLineSession(inLine);
  const [web, setWeb] = useState<Web>({ profile: null, user: false, ready: false, error: "" });
  const [tick, setTick] = useState(0);
  useEffect(() => {
    if (inLine) return;
    let live = true;
    (async () => {
      try {
        const db = createClient();
        const { data: { user } } = await db.auth.getUser();
        if (!user) { if (live) setWeb({ profile: null, user: false, ready: true, error: "" }); return; }
        const r = await db.from("profiles").select("*").eq("id", user.id).maybeSingle();
        if (r.error) throw new Error("โหลดข้อมูลบัญชีไม่ได้");
        if (live) setWeb({ profile: r.data, user: true, ready: true, error: "" });
      } catch (e) { if (live) setWeb({ profile: null, user: false, ready: false, error: e instanceof Error ? e.message : "เข้าสู่ระบบไม่สำเร็จ" }); }
    })();
    return () => { live = false; };
  }, [inLine, tick]);
  const reload = useCallback(() => setTick(n => n + 1), []);
  if (line.liff.status === "loading") return { ready: false, profile: null, needLogin: false, error: "", reload, liff: line.liff };
  if (inLine) return { ready: line.ready, profile: line.profile, needLogin: line.liff.status === "ready" && !line.liff.isLoggedIn, error: line.error, reload, liff: line.liff };
  return { ready: web.ready && web.user, profile: web.profile, needLogin: web.ready && !web.user, error: web.error, reload, liff: line.liff };
}
