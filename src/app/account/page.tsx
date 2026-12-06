"use client";

import { useSearchParams } from "next/navigation";
import { Suspense } from "react";
import Link from "next/link";
import { useSession } from "@/lib/session-context";
import { Card, PageHeading } from "@/components/ui";
import LinkLineCard from "@/components/LinkLineCard";
import PaymentQrCard from "@/components/PaymentQrCard";
import { PromptPayCard } from "@/components/PromptPayCard";
import InstallPwa from "@/components/InstallPwa";
import SignOutButton from "@/components/SignOutButton";
import ChangePasswordCard from "@/components/ChangePasswordCard";
import SetPhonePasswordCard from "@/components/SetPhonePasswordCard";
import { dateStr } from "@/lib/domain";
import { grantStatus, type Grant, type GrantKind } from "@/lib/grants";
import { formatPhoneLocal, isPhoneAuthEmail, normalizePhone } from "@/lib/identifier";

/** โดเมนอีเมลแฝงของบัญชีที่เกิดจากปุ่ม LINE — ต้องตรงกับ ALIAS_DOMAIN ใน Edge Function */
const LINE_ALIAS_DOMAIN = "@line.invalid";

export default function AccountPage() {
  return (
    // useSearchParams ต้องอยู่ใน Suspense เสมอ ไม่งั้น build จะไม่ผ่าน
    <Suspense fallback={null}>
      <AccountView />
    </Suspense>
  );
}

/** แถวสิทธิ์ของร้านค้า/ไรเดอร์ ตามสถานะใบสมัคร */
function Applied({ grants, kind, label, apply }: { grants: Grant[]; kind: GrantKind; label: string; apply: string }) {
  const g = grants.find((x) => x.kind === kind);
  const href = `/apply?kind=${kind}`;
  const link = (text: string) => <Link href={href} className="ml-2 text-indigo underline">{text}</Link>;
  if (g?.status === "approved") return <li className="py-1.5">✓ {label}</li>;
  if (g?.status === "pending") return <li className="py-1.5">{`${label}: รออนุมัติ (ส่ง ${dateStr(g.created_at)})`}</li>;
  if (g?.status === "suspended") return <li className="py-1.5">{`${label}: พักงาน (${g.reason})`}</li>;
  if (g?.status === "rejected") return <li className="py-1.5">{`${label}: ไม่ผ่าน (${g.reason})`}{link("สมัครใหม่")}</li>;
  return <li className="py-1.5">{label}:{link(apply)}</li>;
}

function AccountView() {
  const { profile, email, grants } = useSession();
  const searchParams = useSearchParams();

  // รองรับลิงก์คำแนะนำเก่า ก่อนเปิดให้ LINE เข้าหน้าทำงานตามสิทธิ์
  const needsPassword = searchParams.get("need") === "password";

  // บัญชี LINE ตั้งเบอร์/รหัสผ่านเพิ่มเป็นทางเข้าสำรองได้
  const lineOnlyAccount = Boolean(email?.endsWith(LINE_ALIAS_DOMAIN));

  // อีเมลแฝงของผู้ที่สมัครด้วยเบอร์ไม่ใช่อีเมลจริง อย่าเอาไปโชว์ให้สับสน
  const realEmail = isPhoneAuthEmail(email) ? null : email;
  const normalized = profile.phone ? normalizePhone(profile.phone) : null;

  return (
    <div>
      <PageHeading title="บัญชีของฉัน" />

      <Card className="mb-4">
        <dl className="text-sm">
          <div className="flex justify-between py-1.5">
            <dt className="text-ink-soft">ชื่อ</dt>
            <dd className="font-head font-semibold">{profile.full_name}</dd>
          </div>
          <div className="flex justify-between py-1.5 border-t border-border">
            <dt className="text-ink-soft">เบอร์โทร</dt>
            <dd className="tabular-nums">
              {normalized ? formatPhoneLocal(normalized) : profile.phone || "—"}
            </dd>
          </div>
          {realEmail && (
            <div className="flex justify-between py-1.5 border-t border-border">
              <dt className="text-ink-soft">อีเมล</dt>
              <dd className="truncate max-w-[60%]">{realEmail}</dd>
            </div>
          )}
        </dl>
      </Card>

      <Card className="mb-4">
        <p className="mb-2 font-head font-semibold">สิทธิ์ของฉัน</p>
        <ul className="text-sm">
          <li className="py-1.5">✓ ลูกค้า</li>
          <Applied grants={grants} kind="merchant" label="ร้านค้า" apply="สมัครเปิดร้าน" />
          <Applied grants={grants} kind="driver" label="ไรเดอร์" apply="สมัครเป็นไรเดอร์" />
          {grantStatus(grants, "staff") === "approved" && <li className="py-1.5">✓ ทีมงาน</li>}
          {grantStatus(grants, "owner") === "approved" && <li className="py-1.5">✓ เจ้าของ</li>}
        </ul>
      </Card>

      {(profile.role === "driver" || profile.role === "merchant") && (
        <><PromptPayCard profileId={profile.id} initial={profile.promptpay_id} /><PaymentQrCard profile={profile} /></>
      )}

      {needsPassword && (
        <Card className="mb-4 border-marigold">
          <p className="font-head font-semibold mb-1">เข้าหน้าทำงานผ่าน LINE ได้แล้ว</p>
          <p className="text-ink-soft text-sm">
            ใช้บัญชี LINE ที่ผูกไว้เพื่อเปิดหน้าตามสิทธิ์ของคุณ หรือใช้เบอร์โทรและรหัสผ่านเป็นทางเข้าสำรอง
          </p>
          <Link href="/liff/entry" className="mt-3 inline-block text-indigo underline">เปิดหน้าของฉันผ่าน LINE</Link>
        </Card>
      )}

      <LinkLineCard linked={Boolean(profile.line_user_id)} />

      {/* เข้าด้วย LINE อย่างเดียว (ทุกบทบาทรวมลูกค้า): ตั้งเบอร์และรหัสผ่านสำรองแทนการสมัครบัญชีที่สอง */}
      {lineOnlyAccount ? (
        <SetPhonePasswordCard
          lineUserId={profile.line_user_id}
          highlight={false}
        />
      ) : (
        <ChangePasswordCard />
      )}

      <Card className="mb-4">
        <Link href="/account/cashbook" className="flex min-h-11 items-center font-head font-semibold text-indigo">รายรับ–รายจ่ายส่วนตัว</Link>
      </Card>
      <div className="mb-4"><InstallPwa /></div>
      <SignOutButton className="flex min-h-12 w-full items-center gap-3 rounded-xl bg-clay-tint px-4 text-sm font-semibold text-clay" />
    </div>
  );
}
