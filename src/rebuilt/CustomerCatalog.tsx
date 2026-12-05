"use client";

import { useCallback, useState } from "react";
import Link from "next/link";
import QuickActions from "@/components/QuickActions";
import { ArrowRight, LocateFixed, MapPin, Search, RefreshCw } from "lucide-react";
import { createClient } from "@/lib/supabase/client";
import { useSession } from "@/lib/session-context";
import { money, TYPE_LABEL } from "@/lib/domain";
import { readChosenTambonSlug, saveChosenTambonSlug, tambonDisplayName } from "@/lib/tambon-choice";
import type { Tables } from "@/lib/types";
import { StatusChip } from "@/components/ui";
import { useLiveData } from "./use-live-data";
import { DataState, EmptyPanel, PageIntro, Panel, ProductPhoto, inputClass, primaryButton, secondaryButton } from "./primitives";
import { clearSpot, distanceKm, readSpot, saveSpot } from "./customer-spot";
import { FAR_KM, loadDeliveryEstimate } from "./delivery-estimate";

export default function CustomerCatalog() {
  const { profile } = useSession();
  const [query, setQuery] = useState("");
  const [category, setCategory] = useState("");
  const [gps, setGps] = useState<"idle" | "loading" | "failed">("idle");
  // ตำแหน่งก่อนตำบล (spec ข้อ 2.1): มีตำแหน่งในเครื่อง → ร้านเปิดทุกตำบลในระยะ FAR_KM เรียงใกล้ไปไกล
  // ไม่มี → ตำบลจากลิงก์/QR หรือที่เลือกไว้ในเครื่อง แล้วจึงตำบลในบัญชี · ไม่เขียนอะไรลงบัญชี
  const loader = useCallback(async () => {
    const db = createClient();
    const spot = readSpot();
    const [orders, tambons] = await Promise.all([
      db.from("orders").select("*").eq("customer_id", profile.id).in("status", ["pending", "accepted", "in_progress"]).order("created_at", { ascending: false }),
      db.from("tambons").select("id,name,slug,is_active,intake_blocked,announcement").order("name"),
    ]);
    if (orders.error || tambons.error) throw new Error("catalog unavailable");
    const areas = [...(tambons.data ?? [])].sort((a, b) => Number(b.is_active) - Number(a.is_active));
    let shops: Tables<"merchants">[] = [];
    let area: (typeof areas)[number] | null = null;
    const distance: Record<string, { km: number; fee: number | null }> = {};
    if (spot) {
      const found = await db.from("merchants").select("*").eq("is_open", true).eq("is_test", profile.is_test).not("lat", "is", null);
      if (found.error) throw new Error("catalog unavailable");
      // ร้านในตำบลที่ยังไม่เปิดหรือพักรับออเดอร์ สั่งไม่ได้ จึงไม่ขึ้นในรายการใกล้คุณ
      const open = new Set(areas.filter(a => a.is_active && !a.intake_blocked).map(a => a.id));
      const near = (found.data ?? [])
        .filter(shop => open.has(shop.tambon_id))
        .flatMap(shop => shop.lat === null || shop.lng === null ? [] : [{ shop, km: distanceKm(spot, { lat: shop.lat, lng: shop.lng }) }])
        .filter(x => x.km <= FAR_KM)
        .sort((a, b) => a.km - b.km);
      // ponytail: ค่าส่งเรียกฐานทีละร้าน (20 ร้านแรก) ร้านใกล้มีมากขึ้นเมื่อไรค่อยทำฟังก์ชันรวมในฐาน
      const fees = await Promise.all(near.slice(0, 20).map(x => loadDeliveryEstimate(db, x.shop.id, spot)));
      near.forEach((x, i) => { distance[x.shop.id] = { km: x.km, fee: fees[i]?.fee ?? null }; });
      shops = near.map(x => x.shop);
    } else {
      const slug = readChosenTambonSlug();
      area = areas.find(a => slug !== null && a.slug === slug) ?? areas.find(a => a.id === profile.tambon_id) ?? null;
      if (area) {
        const found = await db.from("merchants").select("*").eq("tambon_id", area.id).eq("is_open", true).eq("is_test", profile.is_test).order("name");
        if (found.error) throw new Error("catalog unavailable");
        shops = found.data ?? [];
      }
    }
    const ids = shops.map(s => s.id);
    const menu = ids.length ? await db.from("menu_items").select("*").in("merchant_id", ids).eq("is_hidden", false).eq("is_available", true).order("name") : { data: [], error: null };
    if (menu.error) throw new Error("menu unavailable");
    return { near: Boolean(spot), shops, distance, orders: orders.data ?? [], area, areas, menu: menu.data ?? [] };
  }, [profile.id, profile.tambon_id, profile.is_test]);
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
  const search = query.trim().toLocaleLowerCase("th-TH");
  const categories = [...new Set(data?.shops.map(s => s.category).filter((x): x is string => Boolean(x)))];
  const visible = data?.shops.filter(s => (!category || s.category === category) &&
    (!search || [s.name, s.category, ...data.menu.filter(m => m.merchant_id === s.id).map(m => m.name)].some(t => t?.toLocaleLowerCase("th-TH").includes(search)))) ?? [];

  return <div>
    <PageIntro eyebrow="ใกล้บ้าน ส่งถึงมือ" title="วันนี้ อยากทานอะไร?" description="ร้านใกล้คุณทุกตำบล ดูเมนูและราคาล่าสุด แล้วจัดรายการที่อยากสั่ง" action={<button className={secondaryButton} onClick={refresh}><RefreshCw size={16} aria-hidden="true" />อัปเดต</button>} />
    <QuickActions role="customer" />
    {data?.near ? <div className="mb-5 flex flex-wrap items-center justify-between gap-3 rounded-2xl bg-indigo-tint px-4 py-3 text-sm">
      <p className="flex items-center gap-2 font-semibold"><MapPin size={18} aria-hidden="true" />ร้านใกล้คุณ · ทุกตำบลในระยะ {FAR_KM} กม.</p>
      <div className="flex flex-wrap gap-2"><button type="button" className={secondaryButton} disabled={gps === "loading"} onClick={locate}><LocateFixed size={16} aria-hidden="true" />{gps === "loading" ? "กำลังหาตำแหน่ง…" : "เปลี่ยนตำแหน่ง"}</button><button type="button" className={secondaryButton} onClick={byTambon}>เลือกตามตำบลแทน</button></div>
    </div> : <Panel className="mb-5">
      <p className="text-lg font-semibold">บอกตำแหน่ง เพื่อดูร้านใกล้คุณทุกตำบล</p>
      <p className="mt-1 text-sm leading-6 text-ink-soft">เห็นระยะทางและค่าส่งของแต่ละร้าน และใช้เป็นจุดส่งให้เลย · ตำแหน่งเก็บในเครื่องนี้ ไม่บันทึกในบัญชี</p>
      <button type="button" className={`${primaryButton} mt-4 w-full sm:w-auto`} disabled={gps === "loading"} onClick={locate}><LocateFixed size={18} aria-hidden="true" />{gps === "loading" ? "กำลังหาตำแหน่ง…" : "ใช้ตำแหน่งตอนนี้"}</button>
      <label className="mt-4 block text-sm font-medium">เลือกตำบลที่จะสั่ง<select className={`${inputClass} mt-2`} value={data?.area?.slug ?? ""} onChange={e => chooseTambon(e.target.value)}><option value="" disabled>เลือกตำบล</option>{data?.areas.filter(a => a.slug).map(a => <option key={a.id} value={a.slug ?? ""}>{tambonDisplayName(a.name)}{a.is_active ? "" : " (เตรียมเปิด)"}</option>)}</select></label>
    </Panel>}
    {gps === "failed" && <p role="status" className="mb-5 rounded-xl bg-marigold-tint p-4 text-sm leading-7">เปิดตำแหน่งไม่ได้ เลือกตำบลแทนได้ (หรืออนุญาตตำแหน่งให้เบราว์เซอร์/LINE แล้วลองใหม่)</p>}
    {!data?.near && data?.area && <div className="mb-5 flex flex-wrap items-center justify-between gap-3 rounded-2xl bg-indigo-tint px-4 py-3 text-sm">
      <p className="flex items-center gap-2"><MapPin size={18} aria-hidden="true" />{tambonDisplayName(data.area.name)}</p>
      {data.area.slug && <Link className="inline-flex min-h-11 items-center gap-2 font-semibold text-indigo" href={`/t/${data.area.slug}`}>ติดต่อ / ดูชุมชน<ArrowRight size={16} aria-hidden="true" /></Link>}
      {data.area.announcement && <p className="w-full leading-7 text-ink-soft">{data.area.announcement}</p>}
    </div>}
    {data?.area && !data.area.is_active && <p role="status" className="mb-5 rounded-xl bg-marigold-tint p-4 text-sm leading-7">ตำบลนี้กำลังเตรียมเปิดบริการ ดูเมนูได้ แต่ยังส่งรายการสั่งซื้อไม่ได้ {data.area.slug && <Link href={`/t/${data.area.slug}`} className="font-semibold text-indigo underline">ติดต่อผ่านหน้าชุมชน</Link>}</p>}
    <DataState loading={loading} error={error} retry={refresh} />
    {data && !error && <>
      {data.orders.length > 0 && <Panel className="mb-7"><div className="mb-4 flex items-center justify-between gap-3"><h2 className="text-lg font-semibold">กำลังดำเนินการ · {data.orders.length}</h2><Link href="/customer/orders" className="text-sm font-semibold text-indigo">ติดตามทั้งหมด</Link></div><div className="grid gap-3 lg:grid-cols-2">{data.orders.slice(0, 4).map(o => <Link key={o.id} href="/customer/orders" className="flex flex-wrap items-center justify-between gap-3 rounded-xl bg-surface-2 p-4"><div><p className="font-semibold">{TYPE_LABEL[o.type]} #{o.id}</p><p className="mt-1 line-clamp-1 text-xs text-ink-soft">{o.dropoff || "ดูรายละเอียดการจัดส่ง"}</p></div><StatusChip status={o.status} /></Link>)}</div></Panel>}
      <section id="shops" className="scroll-mt-24"><div className="mb-5 flex flex-wrap items-end justify-between gap-4"><div><h2 className="text-2xl font-semibold">{data.near ? "ร้านใกล้คุณ" : "ร้านที่เปิดในพื้นที่"}</h2><p className="mt-2 text-sm text-ink-soft">{data.shops.length} ร้าน · แสดงร้านที่เปิดขายตามข้อมูลล่าสุด</p></div><label className="relative w-full sm:w-80"><span className="sr-only">ค้นหาร้านหรือเมนู</span><Search className="absolute left-4 top-4 text-ink-soft" size={18} aria-hidden="true" /><input type="search" className={`${inputClass} pl-11`} placeholder="ค้นหาร้าน เมนู หรือของใช้" value={query} onChange={e => setQuery(e.target.value)} /></label></div>
      {categories.length > 0 && <div className="mb-5 flex flex-wrap gap-2" role="group" aria-label="หมวดร้านค้า">{["", ...categories].map(c => <button key={c} aria-pressed={category === c} onClick={() => setCategory(c)} className={`min-h-11 rounded-full border px-4 text-sm ${category === c ? "border-indigo bg-[#2e3e68] text-white" : "border-border bg-surface text-ink-soft"}`}>{c || "ทั้งหมด"}</button>)}</div>}
      {visible.length ? <div className="grid gap-5 sm:grid-cols-2 xl:grid-cols-3">{visible.map(shop => {
        const menu = data.menu.filter(m => m.merchant_id === shop.id);
        const price = menu.length ? Math.min(...menu.map(m => Number(m.price))) : null;
        const dist = data.distance[shop.id];
        return <Link key={shop.id} href={`/customer/merchants/${shop.id}`} className="group overflow-hidden rounded-2xl border border-border bg-surface shadow-sm transition hover:-translate-y-1 hover:shadow-md"><ProductPhoto src={menu.find(m => m.photo_url)?.photo_url ?? null} name={shop.name} className="aspect-[16/9]" /><div className="p-5"><div className="mb-3 flex items-center justify-between gap-2"><span className="rounded-full bg-jade-tint px-3 py-1 text-xs text-jade">เปิดขาย</span><span className="text-xs text-ink-soft">{menu.length} เมนูพร้อมขาย</span></div><h3 className="text-lg font-semibold">{shop.name}</h3><p className="mt-2 line-clamp-2 text-sm leading-6 text-ink-soft">{shop.category || "ร้านค้าในชุมชน"}</p>{dist && <p className="mt-1 text-sm font-semibold text-jade">{dist.km.toFixed(1)} กม.{dist.fee !== null ? ` · ค่าส่งประมาณ ${money(dist.fee)}` : ""}</p>}<div className="mt-5 flex items-center justify-between border-t border-border pt-4 text-sm"><span>{price !== null ? `เริ่ม ${money(price)}` : "ดูข้อมูลร้าน"}</span><span className="inline-flex items-center gap-2 font-semibold text-indigo">ดูเมนู<ArrowRight size={16} aria-hidden="true" /></span></div></div></Link>;
      })}</div> : <EmptyPanel title={query || category ? "ยังไม่พบร้านหรือเมนูที่ค้นหา" : data.near ? `ยังไม่มีร้านเปิดในระยะ ${FAR_KM} กม.` : data.area ? "ยังไม่มีร้านเปิดขายในพื้นที่นี้" : "บอกตำแหน่ง หรือเลือกตำบล เพื่อดูร้าน"} text={data.near ? "ลองเลือกตามตำบล หรือย้ายตำแหน่ง" : "ลองเปลี่ยนคำค้น หรือดูช่องทางติดต่อในหน้าชุมชนเพื่อสอบถามเวลาบริการ"} action={query || category ? <button className={secondaryButton} onClick={() => { setQuery(""); setCategory(""); }}>ล้างตัวกรอง</button> : data.near ? <button className={secondaryButton} onClick={byTambon}>เลือกตามตำบลแทน</button> : null} />}
      </section>
    </>}
  </div>;
}
