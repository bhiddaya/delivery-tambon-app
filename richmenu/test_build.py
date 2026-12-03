"""Checks for the SUPER VOICE rich menus (run: python richmenu/test_build.py after python richmenu/build.py)."""
import json
import os
from pathlib import Path

from PIL import Image

HERE = Path(__file__).parent
MENUS = json.loads((HERE / "menus.json").read_text(encoding="utf-8"))
# ข้อความที่ router เดิมรู้จัก (เตรียมเลือกบริการจากภาษาพูด MENU) ปุ่มไทยที่ส่งข้อความต้องเป็นคำเหล่านี้
ROUTER_TEXTS = {"เรียกรถ/ส่งคน", "ค้นหาสถานที่", "แปล", "จองตั๋วเดินทาง", "แจ้งเรื่อง"}
# ปุ่มสั่งอาหารเดิมเปิดแอปสั่งอาหาร (LIFF) ในหน้าต่าง LINE: ปุ่มที่ไม่เปลี่ยนต้องคง action เดิม (live-2026-12-01.json)
FOOD_LIFF = "https://liff.line.me/2011443365-RD1UinVM/liff"
SERVICES_LIFF = "https://liff.line.me/2011443365-Lbfb9wYm"  # หน้าบริการทั้งหมดแบบเต็มจอ (counsel-pwa /liff/services)
SITE = "https://counsel.srv2091778.hstgr.cloud/"


def test_images_are_line_size():
    for name, menu in MENUS.items():
        png = HERE / "out" / f"{name}.png"
        with Image.open(png) as im:
            assert im.size == (1200, 810), (name, im.size)
        assert os.path.getsize(png) <= 1_000_000, (name, os.path.getsize(png))
        assert menu["size"] == {"width": 1200, "height": 810}


def test_areas_inside_and_not_overlapping():
    for name, menu in MENUS.items():
        areas = [a["bounds"] for a in menu["areas"]]
        assert 1 <= len(areas) <= 20, name
        for b in areas:
            assert b["x"] >= 0 and b["y"] >= 0 and b["x"] + b["width"] <= 1200 and b["y"] + b["height"] <= 810, (name, b)
        for i, a in enumerate(areas):
            for b in areas[i + 1:]:
                overlap = a["x"] < b["x"] + b["width"] and b["x"] < a["x"] + a["width"] and a["y"] < b["y"] + b["height"] and b["y"] < a["y"] + a["height"]
                assert not overlap, (name, a, b)
        covered = sum(b["width"] * b["height"] for b in areas)
        assert covered == 1200 * 810, (name, covered)  # ไม่มีช่องว่างที่กดแล้วไม่เกิดอะไร


def test_every_uri_is_allowed_and_external():
    for name, menu in MENUS.items():
        for a in menu["areas"]:
            act = a["action"]
            if act["type"] == "uri" and act["uri"] not in (FOOD_LIFF, SERVICES_LIFF):  # LIFF เปิดในหน้าต่าง LINE เอง
                assert act["uri"].startswith(SITE), act
                assert "openExternalBrowser=1" in act["uri"], act


def test_thai_keeps_existing_texts():
    thai = MENUS["thai-main-v16"]["areas"]
    texts = [a["action"]["text"] for a in thai if a["action"]["type"] == "message"]
    assert set(texts) == ROUTER_TEXTS, texts
    posts = {a["action"]["data"] for a in thai if a["action"]["type"] == "postback"}
    assert posts == {"search=ask"}, posts
    uris = [a["action"]["uri"] for a in thai if a["action"]["type"] == "uri"]
    # บริการทั้งหมด = หน้าเต็มจอ LIFF (แทนหน้า 2 เดิม จึงไม่มี richmenuswitch ในเมนูไทย)
    assert uris == [FOOD_LIFF, SITE + "?mode=search&voice=1&openExternalBrowser=1", SERVICES_LIFF], uris
    assert not [a for a in thai if a["action"]["type"] == "richmenuswitch"]


def test_world_has_thai_switch_and_nine_links():
    world = MENUS["world-v1"]["areas"]
    switch = [a["action"] for a in world if a["action"]["type"] == "richmenuswitch"]
    assert switch == [{"type": "richmenuswitch", "richMenuAliasId": "bowon-main", "data": "menu=thai"}], switch
    assert sum(a["action"]["type"] == "uri" for a in world) == 9


if __name__ == "__main__":
    for fn in [v for k, v in dict(globals()).items() if k.startswith("test_")]:
        fn()
        print("ok", fn.__name__)
