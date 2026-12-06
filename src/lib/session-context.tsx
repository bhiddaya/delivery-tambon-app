"use client";

import { createContext, useContext, type ReactNode } from "react";
import type { Tables } from "@/lib/types";
import type { Grant } from "@/lib/grants";

export type SessionValue = {
  userId: string;
  email: string | null;
  profile: Tables<"profiles">;
  grants: Grant[];
  /** ส่วนกลางกำลังดูแทนคนนี้ (อ่านอย่างเดียว) */
  viewAs?: boolean;
};

const SessionContext = createContext<SessionValue | null>(null);

export function SessionProvider({
  value,
  children,
}: {
  value: SessionValue;
  children: ReactNode;
}) {
  return <SessionContext.Provider value={value}>{children}</SessionContext.Provider>;
}

export function useSession(): SessionValue {
  const ctx = useContext(SessionContext);
  if (!ctx) throw new Error("useSession must be used within SessionProvider");
  return ctx;
}

/** สำหรับหน้าที่เปิดได้ทั้งตอนล็อกอินและตอนยังไม่ล็อกอิน (เช่น /shop/[id]) */
export function useOptionalSession(): SessionValue | null {
  return useContext(SessionContext);
}
