#!/usr/bin/env python3
"""把真机截图转成 App Store Connect 接受的 iPhone 截屏尺寸。

App Store Connect 对「带灵动岛的 iPhone（中等显示屏）」接受
2556×1179、1179×2556、2622×1206、1206×2622 四个尺寸。

缩放方式：等比缩放后居中放进目标画布，差出来的部分用背景色填满，
**不拉伸**（避免界面变形）。背景色取自 App 的米白主题。
"""

from __future__ import annotations

import argparse
import pathlib
import sys

from PIL import Image

# App 的米白背景（与 YiJieTheme 一致）
BACKGROUND = (246, 244, 235)

# ASC 接受的 iPhone 截屏尺寸（中等显示屏 6.1"/6.3"）
TARGETS = [(1179, 2556), (1206, 2622)]


def resize_fill(src: pathlib.Path, dst: pathlib.Path, target: tuple[int, int]) -> None:
    with Image.open(src) as raw:
        image = raw.convert("RGB")
        tw, th = target
        # 等比缩放到能完整放进画布的尺寸，不拉伸
        scale = min(tw / image.width, th / image.height)
        new_w = max(1, round(image.width * scale))
        new_h = max(1, round(image.height * scale))
        scaled = image.resize((new_w, new_h), Image.LANCZOS)
        canvas = Image.new("RGB", target, BACKGROUND)
        canvas.paste(scaled, ((tw - new_w) // 2, (th - new_h) // 2))
        dst.parent.mkdir(parents=True, exist_ok=True)
        canvas.save(dst, "PNG", optimize=True)
        pad = (tw - new_w, th - new_h)
        print(f"{src.name} -> {dst.name}  {target[0]}x{target[1]}  放大 {scale:.2f}x  填充 {pad[0]}x{pad[1]}px")


def main() -> None:
    parser = argparse.ArgumentParser()
    parser.add_argument("--src", required=True, help="源截图目录")
    parser.add_argument("--dst", required=True, help="输出目录")
    parser.add_argument("--target", default="1179x2556", help="目标尺寸，默认 1179x2556")
    args = parser.parse_args()

    tw, th = (int(v) for v in args.target.lower().split("x"))
    if (tw, th) not in TARGETS:
        print(f"warning: {tw}x{th} 不在 ASC 接受列表内", file=sys.stderr)

    src_dir = pathlib.Path(args.src)
    dst_dir = pathlib.Path(args.dst)
    sources = sorted(
        [p for p in src_dir.iterdir() if p.suffix.lower() in {".png", ".jpg", ".jpeg"}]
    )
    if not sources:
        raise SystemExit(f"no images found in {src_dir}")

    for index, src in enumerate(sources, start=1):
        resize_fill(src, dst_dir / f"{index:02d}-{src.stem[:24]}.png", (tw, th))


if __name__ == "__main__":
    main()
