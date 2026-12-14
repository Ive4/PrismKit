#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
#
# 从 Resources/AppIcon.svg（1024 × 1024 的折光 P 母版）生成小尺寸 SVG、
# 应用打包用的 AppIcon.icns 和 README 用的 docs/images/icon.png。
# 用法：scripts/make-icon.py（只需要 Command Line Tools）

import os
import subprocess
import tempfile
import xml.etree.ElementTree as ET

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "Resources")
MASTER = os.path.join(OUT, "AppIcon.svg")
DOC_ICON = os.path.join(ROOT, "docs", "images", "icon.png")
ET.register_namespace("", "http://www.w3.org/2000/svg")

# 各尺寸的底板边距和圆角半径，单位为输出像素。
SMALL = {16: (1, 3), 24: (1, 5), 32: (2, 7), 48: (3, 10)}

ICONSET = {
    "icon_16x16.png": (16, 16), "icon_16x16@2x.png": (32, 32),
    "icon_32x32.png": (32, 32), "icon_32x32@2x.png": (None, 64),
    "icon_128x128.png": (None, 128), "icon_128x128@2x.png": (None, 256),
    "icon_256x256.png": (None, 256), "icon_256x256@2x.png": (None, 512),
    "icon_512x512.png": (None, 512), "icon_512x512@2x.png": (None, 1024),
}


def write_small_svg(size, dest):
    tree = ET.parse(MASTER)
    root = tree.getroot()
    root.set("width", str(size))
    root.set("height", str(size))

    # 沿用母版坐标系，底板边缘对齐整像素，内侧留 0.4 像素的描边。
    unit = 1024 / size
    margin, radius = SMALL[size]
    for name, inset in (("plate-rim", 0), ("plate-face", 0.4)):
        edge = (margin + inset) * unit
        side = 1024 - edge * 2
        rect = root.find(f"./*[@id='{name}']")
        rect.attrib.update(x=f"{edge:g}", y=f"{edge:g}", width=f"{side:g}", height=f"{side:g}",
                           rx=f"{(radius - inset) * unit:g}")

    # 小图放大 P，让竖笔画左边缘落在画布宽度的 1/4，给三角形留出足够空间。
    mark = root.find("./*[@id='mark']")
    mark.set("transform", "translate(93.04 96.24) scale(0.84)")
    tree.write(dest, encoding="utf-8")


def main():
    paths = {None: MASTER}
    for size in SMALL:
        paths[size] = os.path.join(OUT, f"AppIcon-{size}.svg")
        write_small_svg(size, paths[size])

    with tempfile.TemporaryDirectory() as tmp:
        # qlmanage 渲染的缩略图带白底、16px 会坏，所以用 NSImage 自己渲染
        renderer = os.path.join(tmp, "svg2png")
        subprocess.run(["swiftc", "-O", os.path.join(ROOT, "scripts", "svg2png.swift"), "-o", renderer], check=True)
        iconset = os.path.join(tmp, "AppIcon.iconset")
        os.mkdir(iconset)
        for name, (src, px) in ICONSET.items():
            subprocess.run([renderer, paths[src], str(px), os.path.join(iconset, name)], check=True)
        subprocess.run(["iconutil", "-c", "icns", "-o", os.path.join(OUT, "AppIcon.icns"), iconset], check=True)
        subprocess.run([renderer, paths[None], "256", DOC_ICON], check=True)
    print("已生成：Resources/AppIcon-{16,24,32,48}.svg、AppIcon.icns、docs/images/icon.png")


if __name__ == "__main__":
    main()
