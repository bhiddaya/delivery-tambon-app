"use client";

import { useCallback, useState } from "react";
import Link from "next/link";
import QuickActions from "@/components/QuickActions";
import LiffFoodBrowser from "@/components/LiffFoodBrowser";
import { LocateFixed, MapPin, RefreshCw } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { useOptionalSession } from "@/lib/session-context";
import { TYPE_LABEL } from "@/lib/domain";
import { readChosenTambonSlug, saveChosenTambonSlug, tambonDisplayName } from "@/lib/tambon-choice";
import type { Tables } from "@/lib/types";
import { StatusChip } from "@/components/ui";
import { useLiveData } from "./use-live-data";
import { DataState, EmptyPanel, PageIntro, Panel, inputClass, primaryButton, secondaryButton } from "./primitives";
import { clearSpot, readSpot, saveSpot } from "./customer-spot";

const FAR_KM = 15;
type Shop = { id: string; name: string; category: string | null; tambon_id: string; is_open: boolean; has_pin: boolean; distance_km: number | null; fee: number | null };
type Reply = { ok: boolean; error?: string; shops?: Shop[] };

/**
 * หน้าลูกค้าหน้าเดียว (/delivery, /llp): ตำแหน่งก่อน แล้วตำบลจาก ?t= หรือที่เลือกไว้
 * ร้านมาจาก RPC customer_shops (ไม่มีพิกัดร้าน) ทั้งตอนล็อกอินและไม่ล็อกอิน · ไม่เขียนอะไรลงบัญชี
 */
export default function OrderHome() {
  const session = useOptionalSession();
  const customerId = session?.profile.id ?? null;
  const [gps, setGps] = useState<"idle" | "loading" | "failed">("idle");
  const loader = useCallback(async () => {
    const db = createClient();
    const spot = readSpot();
    const slug = spot ? null : readChosenTambonSlug();
    const [orders, tambons] = await Promise.all([
      customerId
        ? db.from("orders").select("*").eq("customer_id", customerId).in("status", ["pending", "accepted", "in_progress"]).order("created_at", { ascending: false })
        : Promise.resolve({ data: [] as Tables<"orders">[], error: null }),
      db.from("tambons").select("id,name,slug,is_active").not("slug", "is", null).order("is_active", { ascending: false }).order("name"),
    ]);
    if (orders.error || tambons.error) throw new Error("home unavailable");
    let shops: Shop[] = [];
    if (spot || slug) {
      const found = await db.rpc("customer_shops", spot ? { p_lat: spot.lat, p_lng: spot.lng } : { p_tambon: slug ?? undefined });
      const reply = found.data as unknown as Reply | null;
      if (found.error || !reply?.ok) throw new Error("shops unavailable");
      shops = reply.shops ?? [];
    }
    const ids = shops.map(s => s.id);
    const menu = ids.length ? await db.from("menu_items").select("*").in("merchant_id", ids).eq("is_available", true).eq("is_hidden", false).order("name") : { data: [], error: null };
    if (menu.error) throw new Error("menu unavailable");
    const areas = tambons.data ?? [];
    return { near: Boolean(spot), slug, area: areas.find(a => a.slug === slug) ?? null, areas, shops, orders: orders.data ?? [], menu: menu.data ?? [] };
  }, [customerId]);
  const { data, loading, error, refresh } = useLiveData(loader, "merchants,menu_items,orders");

  function locate() {
    if (typeof navigator === "undefined" || !navigator.geolocation) { setGps("failed"); return; }
    setGps("loading");
    navigator.geolocation.getCurrentPosition(
      position => {
        const accuracy = position.coords.accuracy;
        saveSpot({ lat: position.coords.latitude, lng: position.coords.longitude, accuracy: Number.isFinite(accuracy) ? accuracy : null });
        setGps("idle");
        refresh();
      },
      () => setGps("failed"),
      { enableHighAccuracy: true, timeout: 15000, maximumAge: 30000 },
    );
  }
  function byTambon() { clearSpot(); setGps("idle"); refresh(); }
  function chooseTambon(slug: string) {
    saveChosenTambonSlug(slug);
    // ?t= ในลิงก์ชนะที่จำไว้เสมอ ต้องลบออกก่อน ไม่งั้นเลือกตำบลอื่นแล้วเด้งกลับ
    if (window.location.search.includes("t=")) window.history.replaceState(null, "", window.location.pathname);
    refresh();
  }
  const label = data?.near ? "ร้านใกล้คุณ" : tambonDisplayName(data?.area?.name ?? data?.slug ?? "");
  const groups = data && data.shops.length ? [{
    id: data.near ? "near" : data.slug ?? "area",
    label,
    shops: data.shops.map(s => ({
      id: s.id, name: s.name, category: s.category, isOpen: s.is_open, hasPin: s.has_pin,
      note: s.distance_km === null ? undefined : `${s.distance_km.toFixed(1)} กม.${s.fee === null ? "" : ` · ค่าส่งประมาณ ${s.fee} บาท`}`,
    })),
  }] : [];
  const shopById = new Map(data?.shops.map(s => [s.id, s]));
  const items = data?.menu.flatMap(m => {
    const s = shopById.get(m.merchant_id);
    return s ? [{ id: m.id, name: m.name, price: Number(m.price), photo: m.photo_url, description: m.description, shopId: s.id, shopName: s.name, shopOpen: s.is_open, shopPin: s.has_pin }] : [];
  }) ?? [];

  return <div>
    <PageIntro eyebrow="ใกล้บ้าน ส่งถึงมือ" title="วันนี้ อยากทานอะไร?" description="ร้านใกล้คุณ ดูเมนูและราคาล่าสุด แล้วจัดรายการที่อยากสั่ง" action={<button className={secondaryButton} onClick={refresh}><RefreshCw size={16} aria-hidden="true" />อัปเดต</button>} />
    {customerId && <QuickActions role="customer" />}
    {data?.near ? <div className="mb-5 flex flex-wrap items-center justify-between gap-3 rounded-2xl bg-indigo-tint px-4 py-3 text-sm">
      <p className="flex items-center gap-2 font-semibold"><MapPin size={18} aria-hidden="true" />ร้านใกล้คุณ · ทุกตำบลในระยะ {FAR_KM} กม.</p>
      <div className="flex flex-wrap gap-2"><button type="button" className={secondaryButton} disabled={gps === "loading"} onClick={locate}><LocateFixed size={16} aria-hidden="true" />{gps === "loading" ? "กำลังหาตำแหน่ง…" : "เปลี่ยนตำแหน่ง"}</button><button type="button" className={secondaryButton} onClick={byTambon}>เลือกตามตำบลแทน</button></div>
    </div> : <Panel className="mb-5">
      <p className="text-lg font-semibold">บอกตำแหน่ง เพื่อดูร้านใกล้คุณทุกตำบล</p>
      <p className="mt-1 text-sm leading-6 text-ink-soft">เห็นระยะทางและค่าส่งของแต่ละร้าน และใช้เป็นจุดส่งให้เลย · ตำแหน่งเก็บในเครื่องนี้ ไม่บันทึกในบัญชี</p>
      <button type="button" className={`${primaryButton} mt-4 w-full sm:w-auto`} disabled={gps === "loading"} onClick={locate}><LocateFixed size={18} aria-hidden="true" />{gps === "loading" ? "กำลังหาตำแหน่ง…" : "ใช้ตำแหน่งตอนนี้"}</button>
      <label className="mt-4 block text-sm font-medium">เลือกตำบลที่จะสั่ง<select className={`${inputClass} mt-2`} value={data?.area?.slug ?? ""} onChange={e => chooseTambon(e.target.value)}><option value="" disabled>เลือกตำบล</option>{data?.areas.map(a => <option key={a.id} value={a.slug ?? ""}>{tambonDisplayName(a.name)}{a.is_active ? "" : " (เตรียมเปิด)"}</option>)}</select></label>
    </Panel>}
    {gps === "failed" && <p role="status" className="mb-5 rounded-xl bg-marigold-tint p-4 text-sm leading-7">เปิดตำแหน่งไม่ได้ เลือกตำบลแทนได้</p>}
    {data?.area && !data.area.is_active && <p role="status" className="mb-5 rounded-xl bg-marigold-tint p-4 text-sm leading-7">ตำบลนี้กำลังเตรียมเปิดบริการ ยังไม่มีร้านให้สั่ง <Link href={`/t/${data.area.slug}`} className="font-semibold text-indigo underline">ติดต่อผ่านหน้าชุมชน</Link></p>}
    <DataState loading={loading} error={error} retry={refresh} />
    {data && !error && <>
      {data.orders.length > 0 && <Panel className="mb-7"><div className="mb-4 flex items-center justify-between gap-3"><h2 className="text-lg font-semibold">ออเดอร์ที่กำลังส่ง · {data.orders.length}</h2><Link href="/customer/orders" className="text-sm font-semibold text-indigo">ติดตามทั้งหมด</Link></div><div className="grid gap-3 lg:grid-cols-2">{data.orders.slice(0, 4).map(o => <Link key={o.id} href="/customer/orders" className="flex flex-wrap items-center justify-between gap-3 rounded-xl bg-surface-2 p-4"><div><p className="font-semibold">{TYPE_LABEL[o.type]} #{o.id}</p><p className="mt-1 line-clamp-1 text-xs text-ink-soft">{o.dropoff || "ดูรายละเอียดการจัดส่ง"}</p></div><StatusChip status={o.status} /></Link>)}</div></Panel>}
      <section id="shops" className="scroll-mt-24">
        {data.near && <h2 className="text-2xl font-semibold">ร้านใกล้คุณ</h2>}
        {groups.length ? <LiffFoodBrowser groups={groups} items={items} /> : (data.near || data.slug) && <EmptyPanel title={data.near ? `ยังไม่มีร้านเปิดในระยะ ${FAR_KM} กม.` : "ยังไม่มีร้านเปิดขายในพื้นที่นี้"} text={data.near ? "ลองเลือกตามตำบล หรือย้ายตำแหน่ง" : "กลับมาดูใหม่ภายหลัง หรือลองเลือกตำบลอื่น"} action={data.near ? <button className={secondaryButton} onClick={byTambon}>เลือกตามตำบลแทน</button> : null} />}
      </section>
    </>}
  </div>;
}
