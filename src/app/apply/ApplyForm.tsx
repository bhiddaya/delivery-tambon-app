"use client";

import { useEffect, useState } from "react";
import Link from "next/link";
import { useRouter, useSearchParams } from "next/navigation";
import { createClient } from "@/lib/supabase/client";
import { useSession } from "@/lib/session-context";
import { grantStatus } from "@/lib/grants";
import { AGRI_VEHICLES, DELIVERY_VEHICLES, VEHICLE_LABEL, mapsLink, type VehicleType } from "@/lib/domain";
import { Card, Field, Input, PageHeading } from "@/components/ui";
import { primaryButton } from "@/rebuilt/primitives";

const ERRORS: Record<string, string> = {
  no_pin: "ต้องปักหมุดร้านก่อนส่ง",
  bad_phone: "เบอร์โทรไม่ถูกต้อง",
  bad_name: "ชื่อร้านต้องยาว 2–100 ตัวอักษร",
  bad_tambon: "เลือกตำบล",
  already_has: "บัญชีนี้มีงานนี้แล้ว",
  account_suspended: "บัญชีถูกพักใช้งาน ติดต่อทีมงาน",
  bad_vehicle: "เลือกยานพาหนะ",
};
const VEHICLES: VehicleType[] = [...DELIVERY_VEHICLES, ...AGRI_VEHICLES];
const selectClass = "min-h-12 w-full rounded-xl border border-border bg-surface px-4 text-base text-ink outline-none focus:border-indigo";
type Area = { id: string; name: string; slug: string | null; is_active: boolean };

export default function ApplyForm() {
  const kind = useSearchParams().get("kind");
  if (kind !== "merchant" && kind !== "driver") {
    return (
      <div>
        <PageHeading title="สมัครงานกับบวรไทย" />
        <div className="grid gap-3 sm:grid-cols-2">
          <Link href="/apply?kind=merchant" className={`${primaryButton} min-h-20 text-lg`}>อยากเปิดร้าน</Link>
          <Link href="/apply?kind=driver" className={`${primaryButton} min-h-20 text-lg`}>อยากเป็นไรเดอร์</Link>
        </div>
      </div>
    );
  }
  return <Form kind={kind} />;
}

function Form({ kind }: { kind: "merchant" | "driver" }) {
  const router = useRouter();
  const { profile, grants } = useSession();
  const [areas, setAreas] = useState<Area[]>([]);
  const [tambon, setTambon] = useState("");
  const [phone, setPhone] = useState("");
  const [name, setName] = useState("");
  const [category, setCategory] = useState("");
  const [address, setAddress] = useState("");
  const [pin, setPin] = useState<{ lat: number; lng: number } | null>(null);
  const [pinError, setPinError] = useState(false);
  const [vehicle, setVehicle] = useState<VehicleType>("motorcycle");
  const [plate, setPlate] = useState("");
  const [error, setError] = useState<string | null>(null);
  const [busy, setBusy] = useState(false);
  const merchant = kind === "merchant";
  const existing = grantStatus(grants, kind);

  useEffect(() => {
    const db = createClient();
    db.from("tambons").select("id,name,slug,is_active").not("slug", "is", null).then(({ data }) => {
      setAreas(((data ?? []) as Area[]).sort((a, b) => Number(b.is_active) - Number(a.is_active) || a.name.localeCompare(b.name, "th")));
    });
    // สมัครไว้แล้วรอผล/ไม่ผ่าน: เติมของเดิม แก้แล้วส่งใหม่ได้
    if (existing !== "pending" && existing !== "rejected") return;
    if (merchant) {
      db.from("merchants").select("*").eq("profile_id", profile.id).order("created_at").limit(1).maybeSingle().then(({ data }) => {
        if (!data) return;
        setName(data.name); setCategory(data.category ?? ""); setAddress(data.address ?? ""); setTambon(data.tambon_id);
        if (data.lat != null && data.lng != null) setPin({ lat: data.lat, lng: data.lng });
      });
    } else {
      db.from("drivers").select("*").eq("profile_id", profile.id).maybeSingle().then(({ data }) => {
        if (!data) return;
        setVehicle(data.vehicle_type); setPlate(data.plate_number ?? ""); setTambon(profile.tambon_id ?? "");
      });
    }
  }, [existing, merchant, profile.id, profile.tambon_id]);

  function locate() {
    setPinError(false);
    navigator.geolocation?.getCurrentPosition(
      (p) => setPin({ lat: p.coords.latitude, lng: p.coords.longitude }),
      () => setPinError(true),
      { enableHighAccuracy: true, timeout: 15000 },
    );
    if (!navigator.geolocation) setPinError(true);
  }

  async function submit(e: React.FormEvent) {
    e.preventDefault();
    setError(null);
    setBusy(true);
    const details = {
      tambon_id: tambon,
      ...(profile.phone ? {} : { phone }),
      ...(merchant ? { name, category, address, lat: pin?.lat, lng: pin?.lng } : { vehicle_type: vehicle, plate_number: plate }),
    };
    const { data } = await createClient().rpc("apply_for_grant", { p_kind: kind, p_details: details });
    setBusy(false);
    const result = data as { ok: boolean; error?: string } | null;
    if (result?.ok) { router.push("/account"); return; }
    setError(ERRORS[result?.error ?? ""] ?? "ส่งไม่สำเร็จ ลองใหม่");
  }

  return (
    <div>
      <PageHeading title={merchant ? "สมัครเปิดร้าน" : "สมัครเป็นไรเดอร์"} />
      <Card>
        <form onSubmit={submit}>
          {merchant ? (
            <>
              <Field label="ชื่อร้าน"><Input required value={name} onChange={(e) => setName(e.target.value)} /></Field>
              <Field label="ประเภทร้าน"><Input required placeholder="เช่น อาหารตามสั่ง, ของชำ" value={category} onChange={(e) => setCategory(e.target.value)} /></Field>
              <Field label="ที่อยู่ร้าน"><Input required value={address} onChange={(e) => setAddress(e.target.value)} /></Field>
            </>
          ) : (
            <>
              <Field label="ยานพาหนะ">
                <select value={vehicle} onChange={(e) => setVehicle(e.target.value as VehicleType)} className={selectClass}>
                  {VEHICLES.map((v) => <option key={v} value={v}>{VEHICLE_LABEL[v]}</option>)}
                </select>
              </Field>
              <Field label="ทะเบียนรถ"><Input value={plate} onChange={(e) => setPlate(e.target.value)} /></Field>
            </>
          )}
          <Field label={merchant ? "ตำบลของร้าน" : "ตำบลที่รับงานเป็นหลัก"}>
            <select required value={tambon} onChange={(e) => setTambon(e.target.value)} className={selectClass}>
              <option value="">เลือกตำบล</option>
              {areas.map((a) => <option key={a.id} value={a.id}>{a.name}</option>)}
            </select>
          </Field>
          {!profile.phone && <Field label="เบอร์โทร"><Input required inputMode="tel" value={phone} onChange={(e) => setPhone(e.target.value)} /></Field>}
          {merchant && (
            <div className="mb-4">
              <button type="button" onClick={locate} className="inline-flex min-h-11 items-center rounded-xl border border-border bg-surface px-4 text-sm font-semibold">ปักหมุดร้านจากตำแหน่งตอนนี้</button>
              {pin && (
                <p className="mt-2 text-sm">ปักหมุดแล้ว{" "}
                  <a href={mapsLink(`${pin.lat},${pin.lng}`)!} target="_blank" rel="noreferrer" className="text-indigo underline">ดูบนแผนที่</a>
                </p>
              )}
              {pinError && <p role="status" className="mt-2 text-sm text-clay">เปิดตำแหน่งไม่ได้ ยืนที่ร้านแล้วลองใหม่</p>}
            </div>
          )}
          {error && <p role="alert" className="mb-3 text-sm text-clay">{error}</p>}
          <button type="submit" className={`${primaryButton} w-full`} disabled={busy || (merchant && !pin)}>{busy ? "กำลังส่ง…" : "ส่งใบสมัคร"}</button>
        </form>
      </Card>
    </div>
  );
}
