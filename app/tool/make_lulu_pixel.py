#!/usr/bin/env python3
"""水豚噜噜：把原来的 192×208 平滑帧 1:1 缩小成像素画（2026-12-13，用户要求）。

做法就是「缩小再放大」：每 4×4 物理像素取一个逻辑像素（BOX 平均），
量化到少量颜色，再用最近邻放大回 192×208。构图、姿势、道具都来自原图，
不做重绘。

Run from app/:  python3 tool/make_lulu_pixel.py
"""
from __future__ import annotations

import json
from pathlib import Path

from PIL import Image

CELL_W, CELL_H = 192, 208
LOGICAL_W, LOGICAL_H = 96, 104
SCALE = 2
COLORS = 64
ALPHA_CUT = 110
OUT = Path('assets/pets/lulu')


def pixelate(sheet: Image.Image) -> Image.Image:
    cols = sheet.width // CELL_W
    out = Image.new('RGBA', (sheet.width, CELL_H), (0, 0, 0, 0))
    for col in range(cols):
        cell = sheet.crop((col * CELL_W, 0, (col + 1) * CELL_W, CELL_H))
        small = cell.resize((LOGICAL_W, LOGICAL_H), Image.Resampling.BOX)
        # 半透明边缘先二值化，避免缩小后出现一圈灰边
        alpha = small.getchannel('A').point(lambda a: 255 if a >= ALPHA_CUT else 0)
        small.putalpha(alpha)
        quant = small.quantize(colors=COLORS, method=Image.Quantize.FASTOCTREE)
        quant = quant.convert('RGBA')
        quant.putalpha(alpha)
        out.paste(quant.resize((CELL_W, CELL_H), Image.Resampling.NEAREST), (col * CELL_W, 0))
    return out


def main() -> None:
    pack_path = OUT / 'pack.json'
    pack = json.loads(pack_path.read_text(encoding='utf-8'))
    pack['pixelArt'] = True
    pack['scale'] = SCALE
    pack['canvas'] = {'w': LOGICAL_W, 'h': LOGICAL_H}
    pack['anchor'] = {'x': 48, 'baseline': 102}
    pack['contentBox'] = {'x': 14, 'y': 2, 'w': 68, 'h': 100}
    for name, anim in pack['animations'].items():
        path = OUT / f"{name}.png"
        sheet = Image.open(path).convert('RGBA')
        pixelate(sheet).save(path, optimize=True)
        anim['frameW'] = CELL_W
        anim['frameH'] = CELL_H
        anim['cols'] = sheet.width // CELL_W
        anim['box'] = {'x': 0, 'y': 0, 'w': LOGICAL_W, 'h': LOGICAL_H}
    pack_path.write_text(json.dumps(pack, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print('pixelated', len(pack['animations']), 'sheets')


if __name__ == '__main__':
    main()
