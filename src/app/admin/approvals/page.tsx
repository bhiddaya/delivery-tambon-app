"use client";

import { useEffect, useState } from "react";
import { createClient } from "@/lib/supabase/client";
import { Card, EmptyState, PageHeading } from "@/components/ui";
import GrantActions from "@/components/GrantActions";
import { ROLE_LABEL, VEHICLE_LABEL } from "@/lib/domain";
import type { GrantKind, GrantStatus } from "@/lib/grants";
import type { Tables } from "@/lib/types";
import { useSession } from "@/lib/session-context";
import { TambonApplications } from "./TambonApplications";
import { AdminTambonPicker, tambonName, useAdminTambon } from "@/components/AdminTambonPicker";

type Applicant = Pick<Tables<"profiles">, "id" | "full_name" | "phone" | "tambon_id" | "is_test" | "suspended_at">;
type Pending = { id: string; kind: GrantKind; status: GrantStatus; profile_id: string; profile: Applicant; merchant?: Tables<"merchants">; driver?: Tables<"drivers"> };

export default function ApprovalsPage() {
  const mine = useSession().profile.id;
  const [pending, setPending] = useState<Pending[]>([]);
  const { tambons, slug, setSlug, selected } = useAdminTambon();
  const tambonOf = (id: string | null) => tambonName(tambons.find((t) => t.id === id));
  const placeOf = (p: Pending) => p.merchant?.tambon_id ?? p.profile.tambon_id;
  const shown = pending.filter((p) => !selected || placeOf(p) === selected.id);
  const shownDrivers = shown.filter((p) => p.kind === "driver");
  const shownMerchants = shown.filter((p) => p.kind === "merchant");

  async function load() {
    const supabase = createClient();
    // role_grants มี 2 FK ไป profiles จึงระบุชื่อ FK ของเจ้าของคำขอ
    const { data } = await supabase
      .from("role_grants")
      .select("id, kind, status, profile_id, profiles!role_grants_profile_id_fkey(id, full_name, phone, tambon_id, is_test, suspended_at)")
      .eq("status", "pending")
      .in("kind", ["merchant", "driver"]);
    // บัญชีทดสอบไม่ต้องให้ตัวแทนอนุมัติ
    const rows = ((data ?? []) as unknown as (Omit<Pending, "profile"> & { profiles: Applicant | null })[]).filter((g) => g.profiles && !g.profiles.is_test);
    const ids = rows.map((g) => g.profile_id);
    const [m, d] = ids.length
      ? await Promise.all([supabase.from("merchants").select("*").in("profile_id", ids), supabase.from("drivers").select("*").in("profile_id", ids)])
      : [{ data: [] }, { data: [] }];
    setPending(rows.map(({ profiles, ...g }) => ({
      ...g,
      profile: profiles as Applicant,
      merchant: g.kind === "merchant" ? (m.data ?? []).find((x) => x.profile_id === g.profile_id) : undefined,
      driver: g.kind === "driver" ? (d.data ?? []).find((x) => x.profile_id === g.profile_id) : undefined,
    })));
  }

  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- initial data load on mount
    load();
  }, []);

  return (
    <div>
      <PageHeading title="รออนุมัติ" subtitle="ไรเดอร์และร้านค้าที่สมัครใหม่ ต้องอนุมัติก่อนจึงจะรับงาน/ขายของได้" />
      <AdminTambonPicker tambons={tambons} slug={slug} onChange={setSlug} />

      <h2 className="font-head font-semibold text-sm mb-2">{ROLE_LABEL.driver} ({shownDrivers.length})</h2>
      {shownDrivers.length === 0 ? (
        <EmptyState>ไม่มีไรเดอร์รออนุมัติ</EmptyState>
      ) : (
        <ul className="flex flex-col gap-2 mb-6">
          {shownDrivers.map((g) => (
            <li key={g.id} data-grant={g.id}>
              <Card>
                <div className="font-head font-semibold text-sm">{g.profile.full_name}{g.profile.suspended_at && <span className="ml-2 text-xs text-clay">บัญชีถูกพัก</span>}</div>
                <div className="text-ink-soft text-xs mb-2">
                  {tambonOf(placeOf(g))} · {g.driver ? VEHICLE_LABEL[g.driver.vehicle_type] : "-"} · ทะเบียน {g.driver?.plate_number ?? "-"} · {g.profile.phone}
                </div>
                <GrantActions grant={g} mine={mine} onDone={load} />
              </Card>
            </li>
          ))}
        </ul>
      )}

      <h2 className="font-head font-semibold text-sm mb-2">{ROLE_LABEL.merchant} ({shownMerchants.length})</h2>
      {shownMerchants.length === 0 ? (
        <EmptyState>ไม่มีร้านค้ารออนุมัติ</EmptyState>
      ) : (
        <ul className="flex flex-col gap-2">
          {shownMerchants.map((g) => {
            const pinned = g.merchant?.lat != null && g.merchant?.lng != null;
            return (
              <li key={g.id} data-grant={g.id}>
                <Card>
                  <div className="font-head font-semibold text-sm">{g.merchant?.name ?? "-"}{g.profile.suspended_at && <span className="ml-2 text-xs text-clay">บัญชีถูกพัก</span>}</div>
                  <div className="text-ink-soft text-xs">
                    {tambonOf(placeOf(g))} · {g.merchant?.category} · เจ้าของ: {g.profile.full_name} · {g.profile.phone}
                  </div>
                  <div className={`text-xs mb-2 ${pinned ? "text-jade" : "text-clay"}`}>{pinned ? "ปักหมุดแล้ว" : "ยังไม่ปักหมุด"}</div>
                  <GrantActions grant={g} mine={mine} onDone={load} noApprove={!pinned} />
                </Card>
              </li>
            );
          })}
        </ul>
      )}

      <TambonApplications />
    </div>
  );
}
