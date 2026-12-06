import type { NextConfig } from "next";

const nextConfig: NextConfig = {
  // ที่อยู่เก่าเด้งไปชื่อใหม่ ลิงก์เก่าในโค้ด ฐานข้อมูล บอท และแชต LINE จึงยังใช้ได้
  // /api ไม่เด้ง เพราะ LINE และ n8n เรียกตรงและอาจไม่ตาม redirect
  // ponytail: ชั่วคราว (307) เปลี่ยนเป็น permanent เมื่อชื่อใหม่ใช้ได้แน่นอนแล้ว
  async redirects() {
    return [{
      source: "/:path((?!api/).*)",
      has: [{ type: "host", value: "delivery-tambon-app-v3.vercel.app" }],
      destination: "https://www.borvornthai.com/:path",
      permanent: false,
    },
    // สมัครเป็นตัวแทนตำบลไป /apply (/liff/register และ /llp/register ยังต้องอยู่ จนกว่าจะย้ายการถามเบอร์ไปตอนสั่งครั้งแรก) (ไฟล์หน้าเดิมยังอยู่ ไม่ลบ)
    { source: "/apply-tambon", destination: "/apply", permanent: true },
    // หน้าลูกค้าหน้าเดียวคือ /delivery (เฉพาะ path ตรงตัว: /customer/orders ฯลฯ ไม่เด้ง · query ตามไปเอง)
    { source: "/liff", destination: "/delivery", permanent: true },
    { source: "/customer", destination: "/delivery", permanent: true },
    ];
  },
  async headers() {
    return [{
      source: "/sw.js",
      headers: [
        { key: "Cache-Control", value: "no-cache, no-store, must-revalidate" },
        { key: "Content-Type", value: "application/javascript; charset=utf-8" },
      ],
    }];
  },
};

export default nextConfig;
