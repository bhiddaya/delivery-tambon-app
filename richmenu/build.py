"""สร้างภาพและพื้นที่กดของริชเมนู SUPER VOICE (เมนูไทย thai-main-v16, เมนูต่างชาติ world-v1)
ไอคอนตัดจากภาพตัวอย่างของเจ้าของ (richmenu/source) ตัวหนังสือเขียนใหม่ให้คม
จัดหน้าเป็น HTML แล้วถ่ายภาพด้วย Edge แบบไม่เปิดหน้าต่าง: Pillow บนเครื่องนี้ไม่มี raqm วาดวรรณยุกต์ไทยซ้อนไม่ได้
("สั่ง" กลายเป็น "สัง") เบราว์เซอร์จัดตัวอักษรไทยและจีนถูกต้อง
ขนาด 1200x810: ไอคอนต้นฉบับกว้าง ~200 px ขยายเป็น 2500x1686 แล้วเบลอ (LINE รับทั้งสองขนาด)
รัน: python richmenu/build.py  ->  richmenu/out/*.png + richmenu/menus.json  แล้ว python richmenu/test_build.py
แบบ: docs/superpowers/specs/2026-12-01-tourist-voice-richmenu-design.md
"""
import json
from pathlib import Path

import subprocess
import tempfile
import time

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

HERE = Path(__file__).parent
W, H = 1200, 810
SITE = "https://counsel.srv2091778.hstgr.cloud/"
EDGE_BROWSER = "C:/Program Files (x86)/Microsoft/Edge/Application/msedge.exe"
BG, GOLD = "#0c462a", "#e8b931"

# ไอคอน: (ภาพต้นฉบับ, x0, y0, x1, y1) ปรับตำแหน่งได้โดยดูภาพที่ได้
CROPS = {
    "food": ("p1", 25, 220, 225, 312),
    "tickets": ("p1", 255, 392, 460, 468),
    "translate": ("p1", 480, 394, 692, 474),
    "search": ("p1", 28, 392, 206, 466),
    "price": ("p1", 718, 218, 917, 306),
    "places": ("p1", 25, 1138, 225, 1240),
    "car": ("p1", 60, 888, 288, 1004),
    "mic": ("p1", 345, 720, 575, 850),
    "report": ("p2", 713, 1137, 922, 1215),
    "bell": ("p2", 518, 1314, 682, 1395),
    "money": ("popular", 60, 452, 215, 545),
    "all": ("popular", 772, 1366, 868, 1446),
}
SOURCES = {"p1": "super-voice-p1.webp", "p2": "super-voice-p2.webp", "popular": "super-voice-popular.webp"}


SERVICES_LIFF = "https://liff.line.me/2011443365-Lbfb9wYm"


def msg(text):
    return {"type": "message", "text": text}


def post(data, shown):
    return {"type": "postback", "data": data, "displayText": shown}


def uri(path):
    return {"type": "uri", "uri": SITE + path + ("&" if "?" in path else "?") + "openExternalBrowser=1"}


TALK = "talk"
# แต่ละเมนู: 9 ช่อง (แถวละ 3 จากบนลงล่าง) = (ไอคอน, ป้าย, ป้ายรอง, action)
MENUS = {
    "thai-main-v16": {
        "chatBarText": "เมนู · กดพูด",
        "tiles": [
            # สั่งอาหารคง action เดิมของเมนู v15 (เปิดแอปสั่งอาหาร LIFF ในหน้าต่าง LINE) ดู live-2026-12-01.json
            ("food", "สั่งอาหาร", "", {"type": "uri", "uri": "https://liff.line.me/2011443365-RD1UinVM/liff"}),
            ("car", "เรียกรถ", "", msg("เรียกรถ/ส่งคน")),
            ("places", "ที่เที่ยว/ร้าน", "ใกล้ฉัน", msg("ค้นหาสถานที่")),
            ("search", "ค้นหาทั่วไทย", "", post("search=ask", "ค้นหาทั่วไทย")),
            (TALK, "กดพูด", "บอกสิ่งที่ต้องการ", uri("?mode=search&voice=1")),
            ("translate", "แปลภาษา", "", msg("แปล")),
            ("tickets", "ตั๋วเดินทาง", "", msg("จองตั๋วเดินทาง")),
            ("report", "แจ้งเรื่อง", "", msg("แจ้งเรื่อง")),
            # เปิดหน้าบริการทั้งหมดแบบเต็มจอ (LIFF 2011443365-Lbfb9wYm = counsel-pwa /liff/services) เจ้าของสั่ง 3 ธ.ค. 69 แทนหน้า 2 เดิม
            ("all", "บริการทั้งหมด", "", {"type": "uri", "uri": SERVICES_LIFF}),
        ],
        "strip": None,
    },
    "world-v1": {
        "chatBarText": "Menu · 菜单",
        "tiles": [
            ("translate", "Translate", "翻译", uri("?mode=interpret")),
            ("car", "Ride", "打车", uri("go?t=ride")),
            ("food", "Food & places", "美食景点", uri("?mode=search&q=places")),
            ("search", "Ask Thailand", "问泰国", uri("?mode=search")),
            (TALK, "Talk", "说话", uri("?mode=search&voice=1")),
            ("price", "Price check", "防骗查价", uri("?mode=search&q=price")),
            ("tickets", "Tickets", "车票", uri("go?t=tickets")),
            ("money", "Money", "汇率", uri("go?t=money")),
            ("bell", "Emergency 1155", "紧急求助", uri("go?t=help")),
        ],
        "strip": ("ภาษาไทย · Thai menu", {"type": "richmenuswitch", "richMenuAliasId": "bowon-main", "data": "menu=thai"}),
    },
}


def icon(sources, key, height, max_w):
    """ไอคอนขยายเป็นความสูงที่ต้องการ ขอบจางเป็นโปร่งใส -> (ไฟล์ PNG, สีพื้นเดิมของไอคอน) พื้นปุ่มใช้สีนี้ ไอคอนจึงกลืนกับปุ่ม"""
    src, x0, y0, x1, y1 = CROPS[key]
    im = sources[src].crop((x0, y0, x1, y1))
    a = np.asarray(im)
    border = np.concatenate([a[0], a[-1], a[:, 0], a[:, -1]])
    bg = "#%02x%02x%02x" % tuple(int(v) for v in np.median(border, axis=0))
    scale = min(height / im.height, max_w / im.width)  # ไอคอนกว้าง (แปลภาษา ตั๋ว) ต้องไม่ล้นขอบปุ่ม
    im = im.resize((round(im.width * scale), round(im.height * scale)), Image.LANCZOS)
    im = im.filter(ImageFilter.UnsharpMask(radius=1.2, percent=60, threshold=2)).convert("RGBA")
    feather = max(6, min(im.size) // 10)
    mask = Image.new("L", im.size, 255)
    d = ImageDraw.Draw(mask)
    for i in range(feather):
        d.rectangle((i, i, im.width - 1 - i, im.height - 1 - i), outline=round(255 * (i / feather) ** 1.5))
    im.putalpha(mask)
    path = HERE / "out" / "icons" / f"{key}.png"
    path.parent.mkdir(parents=True, exist_ok=True)
    im.save(path)
    return path.as_uri(), bg


def tile_html(sources, rect, tile):
    key, label, sub, _ = tile
    x0, y0, x1, y1 = rect
    pad = 6
    w, h = x1 - x0 - 2 * pad, y1 - y0 - 2 * pad
    pos = f"left:{x0 + pad}px;top:{y0 + pad}px;width:{w}px;height:{h}px"
    if key == TALK:
        r = min(w, h)
        src, bg = icon(sources, "mic", r * 0.36, r * 0.62)
        return (f'<div class="talk" style="{pos}"><div class="ring" style="width:{r}px;height:{r}px;background:{bg}">'
                f'<img src="{src}" ><b>{label}</b><small>{sub}</small></div></div>')
    label_h = 88 if sub else 58
    src, bg = icon(sources, key, h - label_h - 14, w - 28)
    subline = f"<small>{sub}</small>" if sub else ""
    return (f'<div class="tile" style="{pos};background:linear-gradient(180deg,{bg} 0%,{bg} 70%,rgba(0,0,0,.12) 100%),{bg}">'
            f'<img src="{src}"><b>{label}</b>{subline}</div>')


STYLE = """
* { margin:0; box-sizing:border-box; }
body { width:1200px; height:810px; overflow:hidden; background:%s; position:relative;
  font-family:"Leelawadee UI","Microsoft YaHei",sans-serif; color:#fff; }
.tile, .talk { position:absolute; display:flex; flex-direction:column; align-items:center; justify-content:flex-start; }
.tile { border-radius:22px; border:2px solid rgba(255,255,255,.22); padding-top:8px; }
.tile img { display:block; }
.tile b { font-size:40px; line-height:1.15; margin-top:auto; white-space:nowrap; text-shadow:0 2px 0 rgba(0,40,20,.7); }
.tile small { font-size:30px; line-height:1.15; color:#ffecaa; margin-bottom:8px; white-space:nowrap; }
.tile b:last-child { margin-bottom:10px; }
.talk { justify-content:center; }
.ring { border-radius:50%%; border:12px solid %s; display:flex; flex-direction:column; align-items:center; justify-content:center; gap:2px; }
.ring b { font-size:50px; line-height:1.1; text-shadow:0 2px 0 rgba(0,40,20,.7); }
.ring small { font-size:22px; color:%s; }
.strip { position:absolute; left:8px; right:8px; bottom:6px; height:48px; border-radius:18px; background:#f5ecce; color:#145032;
  font-size:28px; font-weight:700; display:flex; align-items:center; justify-content:center; }
""" % (BG, GOLD, GOLD)


def build(name, spec, sources):
    strip = spec["strip"]
    grid_h = H - 60 if strip else H
    xs, ys = [0, 400, 800, 1200], [round(grid_h * i / 3) for i in range(4)]
    parts, areas = [], []
    for i, tile in enumerate(spec["tiles"]):
        r, c = divmod(i, 3)
        rect = (xs[c], ys[r], xs[c + 1], ys[r + 1])
        parts.append(tile_html(sources, rect, tile))
        areas.append({"bounds": {"x": rect[0], "y": rect[1], "width": rect[2] - rect[0], "height": rect[3] - rect[1]}, "action": tile[3]})
    if strip:
        label, action = strip
        parts.append(f'<div class="strip">{label}</div>')
        areas.append({"bounds": {"x": 0, "y": grid_h, "width": W, "height": H - grid_h}, "action": action})
    html = HERE / "out" / f"{name}.html"
    html.write_text(f'<!doctype html><meta charset="utf-8"><style>{STYLE}</style><body>{"".join(parts)}</body>', encoding="utf-8")
    shot = HERE / "out" / f"{name}.shot.png"
    subprocess.run([EDGE_BROWSER, "--headless=new", "--disable-gpu", "--hide-scrollbars", "--force-device-scale-factor=1",
                    # โปรไฟล์ใหม่ทุกครั้ง: โปรไฟล์ที่ Edge ตัวอื่นเปิดอยู่ คำสั่งจะส่งต่อให้ตัวนั้นแล้วจบทันทีโดยยังไม่มีภาพ
                    f"--user-data-dir={tempfile.mkdtemp(prefix='richmenu-edge-')}", f"--window-size={W},{H}", f"--screenshot={shot}", html.as_uri()], check=True, capture_output=True, timeout=60)
    for _ in range(60):  # Edge ปิดตัวเรียกก่อนเขียนภาพเสร็จ รอไฟล์ภาพสูงสุด 30 วินาที
        if shot.exists() and shot.stat().st_size:
            break
        time.sleep(0.5)
    time.sleep(0.5)
    out = HERE / "out" / f"{name}.png"
    Image.open(shot).convert("RGB").crop((0, 0, W, H)).save(out, optimize=True)
    shot.unlink()
    return {"size": {"width": W, "height": H}, "selected": False, "name": name, "chatBarText": spec["chatBarText"], "areas": areas}


def main():
    sources = {k: Image.open(HERE / "source" / v).convert("RGB") for k, v in SOURCES.items()}
    (HERE / "out").mkdir(exist_ok=True)
    menus = {name: build(name, spec, sources) for name, spec in MENUS.items()}
    (HERE / "menus.json").write_text(json.dumps(menus, ensure_ascii=False, indent=2), encoding="utf-8")
    for name in menus:
        print(name, (HERE / "out" / f"{name}.png").stat().st_size, "bytes")


if __name__ == "__main__":
    main()
