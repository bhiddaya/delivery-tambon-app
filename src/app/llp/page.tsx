import type { Metadata } from "next";
import OrderHome from "@/rebuilt/OrderHome";

export const dynamic = "force-dynamic";
export const metadata: Metadata = {
  title: "สั่งอาหาร — บวรไทย",
  description: "ค้นหาร้านหรืออาหารใกล้คุณ ดูรูป ราคา แล้วสั่งได้เลย",
};

export default function LlpHome() { return <OrderHome />; }
