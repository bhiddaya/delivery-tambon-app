"use client";

import Link from "next/link";
import { useEffect, useState } from "react";
import { Card, EmptyState, PageHeading } from "@/components/ui";
import { AdminTambonPicker, useAdminTambon } from "@/components/AdminTambonPicker";
import { useTambonAdminData } from "@/components/useTambonAdminData";
import { PersonActions } from "@/components/AgentActions";
import { VEHICLE_LABEL, money } from "@/lib/domain";
import { countWaitingApproval, driverGaps, merchantGaps, ownerLabel, realRiders, realShops, telHref, withJobStatus } from "@/lib/tambon-admin";
import { useSession } from "@/lib/session-context";
import { createClient } from "@/lib/supabase/client";
import GrantActions from "@/components/GrantActions";
import { isOwner, type GrantKind, type GrantStatus } from "@/lib/grants";

type JobGrant = { id: string; kind: GrantKind; status: GrantStatus; profile_id: string };
const STATUS_TEXT: Record<GrantStatus, string> = { pending: "รออนุมัติ", approved: "อนุมัติแล้ว", rejected: "ไม่ผ่าน", suspended: "ถูกพักงาน" };

/** ส่วนกลางเปิดหน้าของคนนี้แบบอ่านอย่างเดียว — route handler จึงใช้ <a> ไม่ใช่ Link */
function ViewAsLink({ id }: { id: string }) {
  return <a href={`/view-as?id=${id}`} className="mt-1 inline-block text-xs font-semibold text-indigo">👁 ดูหน้าจริงแทน (อ่านอย่างเดียว) ›</a>;
}

/**
 * ร้านและไรเดอร์ของตำบล — ใครพร้อม ใครยังขาดอะไร พร้อมปุ่มโทรตาม · อนุมัติทำที่หน้า อนุมัติ
 * ระยะ 2: ระงับ/คืนสิทธิ์ และเปิดปิดร้านชั่วคราว (admin_set_suspended / admin_set_shop_open)
 */
export default function AdminPeoplePage() {
  const { tambons, slug, setSlug, selected } = useAdminTambon();
  const data = useTambonAdminData(selected?.id ?? null);
  const [tab, setTab] = useState<"shops" | "riders">("shops");
  // ปุ่มไรเดอร์ในเมนู LINE ของเจ้าของเปิดมาที่แท็บไรเดอร์ (?tab=riders)
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- read the initial tab from the address after mount
    if (new URLSearchParams(window.location.search).get("tab") === "riders") setTab("riders");
  }, []);
  const q = selected?.slug ? `?t=${selected.slug}` : "";
  const shops = realShops(data.merchants);
  const { profile: me, grants: myGrants } = useSession();
  const isSuper = isOwner(myGrants);
  const [jobs, setJobs] = useState<JobGrant[]>([]);
  async function loadJobs() {
    const { data } = await createClient().from("role_grants").select("id, kind, status, profile_id").in("kind", ["merchant", "driver"]);
    setJobs((data ?? []) as JobGrant[]);
  }
  useEffect(() => {
    // eslint-disable-next-line react-hooks/set-state-in-effect -- initial data load on mount
    loadJobs();
  }, []);
  const statusOf = (profileId: string, kind: GrantKind) => jobs.find((j) => j.profile_id === profileId && j.kind === kind)?.status;
  // ไรเดอร์ = ทุกบัญชีที่มีงานไรเดอร์ (role_grants) ไม่ว่า profiles.role จะเป็นอะไร · งานที่ไม่ผ่านไม่แสดง
  const riders = realRiders(
    jobs.filter((j) => j.kind === "driver" && j.status !== "rejected").flatMap((j) => {
      const profile = data.profiles[j.profile_id];
      return profile ? [{ profile, driver: data.driverRows.find((d) => d.profile_id === j.profile_id) }] : [];
    }).sort((a, b) => a.profile.full_name.localeCompare(b.profile.full_name, "th"))
  );
  const shopView = (m: (typeof shops)[number]) => ({ ...m, profile: m.profile && withJobStatus(m.profile, statusOf(m.profile.id, "merchant")) });
  const riderView = (d: (typeof riders)[number]) => ({ ...d, profile: withJobStatus(d.profile, statusOf(d.profile.id, "driver")) });
  const waiting = countWaitingApproval(
    shops.filter((m) => !m.profile || statusOf(m.profile.id, "merchant") !== "rejected").map(shopView),
    riders.map(riderView)
  );
  const reload = () => { data.reload(); loadJobs(); };
  const job = (profileId: string, kind: GrantKind) => {
    const g = jobs.find((j) => j.profile_id === profileId && j.kind === kind);
    return g && (
      <div className="mt-2 pt-2 border-t border-border" data-grant={g.id}>
        <p className="text-xs font-semibold mb-1">งาน{kind === "merchant" ? "ร้านค้า" : "ไรเดอร์"}: {STATUS_TEXT[g.status]}</p>
        <GrantActions grant={g} mine={me.id} onDone={reload} />
      </div>
    );
  };

  return (
    <div>
      <PageHeading title="ร้านและไรเดอร์" subtitle="ใครพร้อมรับงาน ใครยังขาดอะไร" />
      <AdminTambonPicker tambons={tambons} slug={slug} onChange={setSlug} />

      {waiting > 0 && (
        <Link href={`/admin/approvals${q}`}>
          <Card className="mb-3 flex items-center justify-between">
            <span className="text-sm text-ink">รออนุมัติ {waiting} ราย</span>
            <span className="text-indigo text-sm font-semibold">ไปอนุมัติ ›</span>
          </Card>
        </Link>
      )}

      <div className="flex gap-1.5 mb-3">
        {(
          [
            ["shops", `ร้านค้า (${shops.length})`],
            ["riders", `ไรเดอร์ (${riders.length})`],
          ] as const
        ).map(([k, label]) => (
          <button
            key={k}
            onClick={() => setTab(k)}
            className={`text-xs font-head font-semibold rounded-full px-3 py-1.5 border ${
              tab === k ? "bg-indigo text-white border-indigo" : "border-border text-ink-soft"
            }`}
          >
            {label}
          </button>
        ))}
      </div>

      {data.loading ? (
        <p className="text-ink-soft text-sm">กำลังโหลด…</p>
      ) : tab === "shops" ? (
        shops.length === 0 ? (
          <EmptyState>ยังไม่มีร้านในตำบลนี้</EmptyState>
        ) : (
          <div className="flex flex-col gap-2">
            {shops.map((m) => {
              const gaps = m.profile && statusOf(m.profile.id, "merchant") === "rejected" ? ["ไม่ผ่าน"] : merchantGaps(shopView(m));
              const owner = ownerLabel(m.merchant.name, m.profile?.full_name);
              const tel = telHref(m.profile?.phone);
              return (
                <Card key={m.merchant.id}>
                  <div className="flex items-center justify-between gap-2">
                    <span className="font-head font-semibold text-sm">{m.merchant.name}</span>
                    <span className={`text-[11px] font-head font-semibold ${m.merchant.is_open ? "text-jade" : "text-ink-soft"}`}>
                      {m.merchant.is_open ? "เปิดอยู่" : "ปิด"}
                    </span>
                  </div>
                  <p className="text-ink-soft text-xs">
                    {owner ? `${owner} · ` : ""}เมนู {m.menuCount}
                    {tel && (
                      <a href={tel} className="text-indigo font-semibold ml-2">
                        โทร {m.profile?.phone}
                      </a>
                    )}
                  </p>
                  {gaps.length ? (
                    <p className="text-clay text-xs mt-1">ยังขาด: {gaps.join(" · ")}</p>
                  ) : (
                    <p className="text-jade text-xs mt-1">✓ พร้อมรับออเดอร์</p>
                  )}
                  {isSuper && m.profile && <ViewAsLink id={m.profile.id} />}
                  {m.profile && job(m.profile.id, "merchant")}
                  {m.profile && (m.profile.approved || m.profile.suspended_at) && (
                    <>
                    <p className="mt-2 text-xs font-semibold">พักทั้งบัญชี</p>
                    <PersonActions
                      profileId={m.profile.id}
                      suspended={!!m.profile.suspended_at}
                      merchant={{ id: m.merchant.id, is_open: m.merchant.is_open }}
                      onDone={reload}
                    />
                    </>
                  )}
                </Card>
              );
            })}
          </div>
        )
      ) : riders.length === 0 ? (
        <EmptyState>ยังไม่มีไรเดอร์ในตำบลนี้</EmptyState>
      ) : (
        <div className="flex flex-col gap-2">
          {riders.map((d) => {
            const gaps = statusOf(d.profile.id, "driver") === "rejected" ? ["ไม่ผ่าน"] : driverGaps(riderView(d));
            const tel = telHref(d.profile.phone);
            return (
              <Card key={d.profile.id}>
                <div className="flex items-center justify-between gap-2">
                  <span className="font-head font-semibold text-sm">{d.profile.full_name}</span>
                  <span
                    className={`text-[11px] font-head font-semibold ${d.driver?.is_online ? "text-jade" : "text-ink-soft"}`}
                  >
                    {d.driver?.is_online ? "ออนไลน์" : "ออฟไลน์"}
                  </span>
                </div>
                <p className="text-ink-soft text-xs">
                  {d.driver ? VEHICLE_LABEL[d.driver.vehicle_type] : "-"} · วันนี้ {d.driver?.today_jobs ?? 0} งาน ·{" "}
                  {money(Number(d.driver?.today_earn ?? 0))} · ★ {d.profile.rating}
                  {tel && (
                    <a href={tel} className="text-indigo font-semibold ml-2">
                      โทร {d.profile.phone}
                    </a>
                  )}
                </p>
                {gaps.length ? (
                  <p className="text-clay text-xs mt-1">ยังขาด: {gaps.join(" · ")}</p>
                ) : (
                  <p className="text-jade text-xs mt-1">✓ พร้อมรับงาน</p>
                )}
                {isSuper && <ViewAsLink id={d.profile.id} />}
                {job(d.profile.id, "driver")}
                {(d.profile.approved || d.profile.suspended_at) && (
                  <>
                    <p className="mt-2 text-xs font-semibold">พักทั้งบัญชี</p>
                    <PersonActions profileId={d.profile.id} suspended={!!d.profile.suspended_at} onDone={reload} />
                  </>
                )}
              </Card>
            );
          })}
        </div>
      )}
    </div>
  );
}
