"use client";
import { CustomerSlipCard } from "@/components/CustomerSlipCard";
import LlpPayCard from "@/components/LlpPayCard";
import { useLiffBase } from "@/lib/liff-base";
import type { Tables } from "@/lib/types";

/** LLP (Mini App) or NEXT_PUBLIC_PAYMENT_GATEWAY=opn pays through Opn and confirms itself; everything else sends a slip. Read per call so tests can flip it. */
export const paymentGatewayOn = (base: string) => base === "/llp" || process.env.NEXT_PUBLIC_PAYMENT_GATEWAY === "opn";

export default function PaymentStep({ order, tambon, onChanged }: { order: Tables<"orders">; tambon: Tables<"tambons">; onChanged: () => void }) {
  return paymentGatewayOn(useLiffBase())
    ? <LlpPayCard orderId={order.id} paid={Boolean(order.customer_paid_at)} onPaid={onChanged} />
    : <CustomerSlipCard order={order} tambon={tambon} onChanged={onChanged} />;
}
