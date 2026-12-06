"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { useSession } from "@/lib/session-context";
import { grantStatus, modeHome, modesFor, MODE_LABEL, type Mode } from "@/lib/grants";

/** ปุ่มสลับโหมดในแถบบน: ซ่อนเมื่อบัญชีมีโหมดเดียว */
export default function ModeSwitch({ current }: { current: Mode }) {
  const { profile, grants } = useSession();
  const [open, setOpen] = useState(false);
  const [shopName, setShopName] = useState("");
  const modes = modesFor(grants);
  const hasShop = modes.includes("merchant");
  useEffect(() => {
    if (!hasShop) return;
    let live = true;
    createClient().from("merchants").select("name").eq("profile_id", profile.id).order("created_at").limit(1)
      .then(({ data }) => { if (live && data?.[0]?.name) setShopName(data[0].name); });
    return () => { live = false; };
  }, [hasShop, profile.id]);
  if (modes.length === 1) return null;
  const label = (mode: Mode) => {
    const base = mode === "merchant" ? `ร้านของฉัน${shopName ? ` (${shopName})` : ""}` : mode === "driver" ? "งานไรเดอร์" : MODE_LABEL[mode];
    const kind = mode === "merchant" || mode === "driver" ? mode : null;
    return kind && grantStatus(grants, kind) === "pending" ? `${base} · รออนุมัติ` : base;
  };
  return <div className="relative">
    <button type="button" aria-label="สลับโหมด" aria-haspopup="menu" aria-expanded={open} onClick={() => setOpen(o => !o)} className="flex min-h-11 items-center rounded-xl border border-border px-3 text-sm font-semibold">{MODE_LABEL[current]} ▾</button>
    {open && <div role="menu" className="absolute right-0 top-full z-40 mt-2 w-64 rounded-xl border border-border bg-surface p-1 shadow-lg">
      {modes.map(mode => <Link key={mode} role="menuitem" href={modeHome(mode)} onClick={() => setOpen(false)} aria-current={mode === current ? "true" : undefined} className={`flex min-h-11 items-center rounded-lg px-3 text-sm ${mode === current ? "bg-indigo-tint font-semibold text-indigo" : "text-ink-soft hover:bg-surface-2 hover:text-ink"}`}>{label(mode)}</Link>)}
    </div>}
  </div>;
}
