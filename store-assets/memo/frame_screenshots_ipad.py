#!/usr/bin/env python3
"""
한지붕 메모 App Store iPad 13" 스크린샷 (가로 2752×2064).
아이폰용 frame_screenshots.py와 같은 색·글꼴, 앱 화면은 잘리지 않게 전부 보인다.

사용법 (저장소 맨 위에서)
  python3 store-assets/memo/frame_screenshots_ipad.py

입력: store-assets/memo/raw-ipad/01.png ... (e2e/store-memo-ipad.mjs가 2752×2064로 찍음)
출력: store-assets/memo/out/screenshots/appstore-ipad-13/01.png ...
"""
import argparse
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from frame_screenshots import gradient, load_font, rounded  # noqa: E402

HERE = os.path.dirname(os.path.abspath(__file__))

CAPTIONS = [
    ("글·체크·손글씨를 한 메모에", "글 사이에 체크 항목과 손글씨를 자유롭게"),
    ("애플펜슬로 바로 손글씨", "아래로 계속 늘어나는 종이, 같이 그려도 합쳐져요"),
    ("장보기는 체크리스트로", "누가 체크했는지 바로 보여요"),
    ("지금 누가 고치는지 보여요", "같은 메모를 열면 바로 알려줘요"),
    ("방장이 승인해야 들어와요", "초대코드 하나로 가족과 함께"),
]

SIZE = (2752, 2064)


def frame(raw_path, title, sub):
    W, H = SIZE
    canvas = gradient(W, H).convert("RGBA")
    draw = ImageDraw.Draw(canvas)

    title_font = load_font("bold", round(H * 0.058))
    sub_font = load_font("regular", round(H * 0.030))
    top = round(H * 0.045)
    draw.text((W / 2, top), title, font=title_font, fill="white", anchor="mt")
    tb = draw.textbbox((W / 2, top), title, font=title_font, anchor="mt")
    draw.text((W / 2, tb[3] + round(H * 0.014)), sub, font=sub_font, fill=(255, 255, 255, 225), anchor="mt")

    # 앱 화면: 캡션 아래 남은 높이에 전부 들어가게
    shot = Image.open(raw_path).convert("RGB")
    y = round(H * 0.215)
    sh = H - y - round(H * 0.05)
    sw = round(shot.width * sh / shot.height)
    shot = shot.resize((sw, sh), Image.LANCZOS)
    radius = round(sh * 0.035)
    shot_rgba, mask = rounded(shot, radius)
    x = (W - sw) // 2

    shadow = Image.new("RGBA", canvas.size, (0, 0, 0, 0))
    sm = Image.new("L", canvas.size, 0)
    sm.paste(mask, (x, y + round(H * 0.012)))
    shadow.putalpha(sm.filter(ImageFilter.GaussianBlur(H * 0.02)).point(lambda a: a * 0.35))
    canvas = Image.alpha_composite(canvas, shadow)

    border = round(H * 0.014)
    bezel = Image.new("RGBA", (sw + border * 2, sh + border * 2), (0, 0, 0, 0))
    ImageDraw.Draw(bezel).rounded_rectangle(
        (0, 0, bezel.width - 1, bezel.height - 1), radius=radius + border, fill=(28, 22, 18, 255)
    )
    canvas.alpha_composite(bezel, (x - border, y - border))
    canvas.alpha_composite(shot_rgba, (x, y))
    return canvas.convert("RGB")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--raw", default=os.path.join(HERE, "raw-ipad"))
    ap.add_argument("--out", default=os.path.join(HERE, "out", "screenshots", "appstore-ipad-13"))
    args = ap.parse_args()

    raws = sorted(f for f in os.listdir(args.raw) if f.lower().endswith(".png") and "error" not in f)
    if not raws:
        sys.exit(f"{args.raw} 폴더에 캡처가 없어요 (01.png, 02.png ...)")
    os.makedirs(args.out, exist_ok=True)
    for i, name in enumerate(raws[: len(CAPTIONS)]):
        title, sub = CAPTIONS[i]
        img = frame(os.path.join(args.raw, name), title, sub)
        dst = os.path.join(args.out, f"{i + 1:02d}.png")
        img.save(dst, optimize=True)
        print(f"[ok] {dst} {img.size[0]}x{img.size[1]}")


if __name__ == "__main__":
    main()
