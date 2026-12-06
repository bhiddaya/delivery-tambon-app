"use client";

import { useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { Button, Textarea } from "@/components/ui";
import type { GrantKind, GrantStatus } from "@/lib/grants";

const NEED_REASON = "ใส่เหตุผลอย่างน้อย 3 ตัวอักษร";
const ERRORS: Record<string, string> = {
  own_grant: "อนุมัติของตัวเองไม่ได้",
  shop_no_pin: "ร้านยังไม่ปักหมุด ให้ร้านปักหมุดก่อน",
  not_allowed: "เฉพาะเจ้าของจัดการทีมงานได้",
  bad_transition: "สถานะเปลี่ยนไปแล้ว กดโหลดใหม่",
  reason_required: NEED_REASON,
};

/** ปุ่มอนุมัติ/ไม่ผ่าน/พักงาน/คืนสิทธิ์ ของงานหนึ่งงาน (decide_grant) — ฐานข้อมูลตรวจสิทธิ์อีกชั้น */
export default function GrantActions({ grant, mine, onDone, noApprove = false }: {
  grant: { id: string; kind: GrantKind; status: GrantStatus; profile_id: string };
  mine: string;
  onDone: () => void;
  /** ปิดปุ่มอนุมัติ (เช่น ร้านยังไม่ปักหมุด) */
  noApprove?: boolean;
}) {
  const [ask, setAsk] = useState<"rejected" | "suspended" | null>(null);
  const [reason, setReason] = useState("");
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  if (grant.profile_id === mine) return <p className="text-ink-soft text-xs">อนุมัติของตัวเองไม่ได้</p>;

  async function decide(status: "approved" | "rejected" | "suspended") {
    const why = reason.trim();
    if (status !== "approved" && why.length < 3) return setError(NEED_REASON);
    setBusy(true); setError("");
    const { data, error: e } = await createClient().rpc("decide_grant", {
      p_grant_id: grant.id, p_status: status, ...(status === "approved" ? {} : { p_reason: why }),
    });
    setBusy(false);
    const res = data as { ok?: boolean; error?: string } | null;
    if (e || !res?.ok) return setError(ERRORS[res?.error ?? ""] ?? "ทำไม่สำเร็จ ลองใหม่");
    setAsk(null); setReason(""); onDone();
  }
  const err = error && <p role="alert" className="text-clay text-xs mt-1">{error}</p>;

  return (
    <div>
      <div className="flex flex-wrap gap-2">
        {grant.status === "pending" && (<>
          <Button onClick={() => decide("approved")} disabled={busy || noApprove}>อนุมัติ</Button>
          <Button variant="ghost" onClick={() => { setError(""); setAsk("rejected"); }} disabled={busy}>ไม่ผ่าน</Button>
        </>)}
        {grant.status === "approved" && <Button variant="ghost" onClick={() => { setError(""); setAsk("suspended"); }} disabled={busy}>พักงาน</Button>}
        {grant.status === "suspended" && <Button onClick={() => decide("approved")} disabled={busy}>คืนสิทธิ์</Button>}
      </div>
      {!ask && err}
      {ask && (
        <dialog ref={(d) => { if (d && !d.open) d.showModal(); }} onClose={() => setAsk(null)} className="rounded-xl p-4 w-80 max-w-full">
          <label className="block text-sm font-semibold mb-1">เหตุผล
            <Textarea value={reason} onChange={(e) => setReason(e.target.value)} rows={3} />
          </label>
          {err}
          <div className="flex gap-2 mt-3">
            <Button onClick={() => decide(ask)} disabled={busy}>{busy ? "กำลังบันทึก..." : "ยืนยัน"}</Button>
            <Button variant="ghost" onClick={() => setAsk(null)} disabled={busy}>ยกเลิก</Button>
          </div>
        </dialog>
      )}
    </div>
  );
}
