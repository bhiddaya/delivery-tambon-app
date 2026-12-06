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
    // สมัครทางเดียว: หน้าสมัครเก่าไป /onboarding, สมัครเป็นตัวแทนตำบลไป /apply (ไฟล์หน้าเดิมยังอยู่ ไม่ลบ)
    { source: "/liff/register", destination: "/onboarding", permanent: true },
    { source: "/llp/register", destination: "/onboarding", permanent: true },
    { source: "/apply-tambon", destination: "/apply", permanent: true },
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
