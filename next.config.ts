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
    }];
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
