#!/usr/bin/env python3
"""Redraws 水豚噜噜 as a pixel-art pack (2026-12-13, user request).

The other two bundled pets are pixel art; lulu was a smooth 192×208 render.
This script draws a 48×52 logical capybara with hard edges, upscales it 4×
nearest-neighbour to the same 192×208 cells the loader already expects, and
rewrites pack.json (pixelArt, scale, canvas, anchor, contentBox, hitBoxes).

Run from app/:  python3 tool/make_lulu_pixel.py
"""
from __future__ import annotations

import json
from pathlib import Path

from PIL import Image, ImageDraw

W, H, SCALE = 48, 52, 4
OUT = Path('assets/pets/lulu')

# Palette (kept small on purpose; a pixel-art pack reads as one family).
OUTLINE = (58, 36, 24, 255)
FUR_DARK = (150, 92, 52, 255)
FUR = (198, 137, 82, 255)
FUR_LIGHT = (226, 177, 122, 255)
BELLY = (241, 211, 168, 255)
MUZZLE = (214, 160, 112, 255)
NOSE = (92, 56, 38, 255)
EYE = (32, 22, 16, 255)
WHITE = (255, 250, 240, 255)
BLUSH = (232, 148, 118, 255)
LAPTOP = (74, 78, 87, 255)
LAPTOP_DARK = (48, 51, 58, 255)
SCREEN = (127, 211, 232, 255)
SCREEN_DARK = (58, 132, 156, 255)
PAPER = (248, 243, 232, 255)
PAPER_LINE = (196, 186, 168, 255)
SWEAT = (143, 215, 240, 255)
SHADOW = (60, 40, 28, 70)


def rr(d: ImageDraw.ImageDraw, box, radius, color):
    d.rounded_rectangle(box, radius=radius, fill=color)


def base(dy: int = 0, squash: int = 0, flip: bool = False) -> Image.Image:
    """One sitting capybara: flat head, tiny high eyes, blunt muzzle, potato body."""
    img = Image.new('RGBA', (W, H), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    y = dy
    # shadow
    d.ellipse((10, 47 + y, 38, 51 + y), fill=SHADOW)
    # feet
    rr(d, (14, 43 + y + squash, 21, 49 + y), 2, OUTLINE)
    rr(d, (27, 43 + y + squash, 34, 49 + y), 2, OUTLINE)
    rr(d, (15, 44 + y + squash, 20, 48 + y), 2, FUR_DARK)
    rr(d, (28, 44 + y + squash, 33, 48 + y), 2, FUR_DARK)
    # body
    rr(d, (11, 23 + y + squash, 37, 47 + y), 10, OUTLINE)
    rr(d, (12, 24 + y + squash, 36, 46 + y), 9, FUR)
    rr(d, (16, 32 + y + squash, 32, 45 + y), 7, FUR_LIGHT)
    rr(d, (18, 35 + y + squash, 30, 44 + y), 6, BELLY)
    # little arms
    rr(d, (9, 31 + y + squash, 12, 36 + y), 2, OUTLINE)
    rr(d, (10, 32 + y + squash, 11, 35 + y), 1, FUR)
    rr(d, (36, 31 + y + squash, 39, 36 + y), 2, OUTLINE)
    rr(d, (37, 32 + y + squash, 38, 35 + y), 1, FUR)
    # tiny ears at the top corners
    for ex in (9, 35):
        rr(d, (ex, 7 + y, ex + 3, 11 + y), 1, OUTLINE)
        rr(d, (ex + 1, 8 + y, ex + 2, 10 + y), 1, FUR_DARK)
    # head: wider than tall, flat top
    rr(d, (10, 9 + y, 38, 30 + y), 8, OUTLINE)
    rr(d, (11, 10 + y, 37, 29 + y), 7, FUR)
    rr(d, (13, 11 + y, 31, 24 + y), 5, FUR_LIGHT)
    # blunt capybara muzzle: same family as the face, no heavy frame
    rr(d, (16, 21 + y, 32, 29 + y), 3, MUZZLE)
    d.rectangle((21, 23 + y, 22, 24 + y), fill=NOSE)
    d.rectangle((26, 23 + y, 27, 24 + y), fill=NOSE)
    d.line((23, 27 + y, 26, 27 + y), fill=NOSE)
    # small, high eyes (3×2 keeps a dark pupil at pet size)
    for ex in (13, 31):
        d.rectangle((ex, 16 + y, ex + 2, 17 + y), fill=EYE)
        d.point((ex + 1, 16 + y), fill=WHITE)
    # blush
    d.point((11, 21 + y), fill=BLUSH)
    d.point((36, 21 + y), fill=BLUSH)
    # no chin line: the head melts into the body like a capybara's neck
    d.rectangle((12, 29 + y, 36, 30 + y), fill=FUR)
    if flip:
        img = img.transpose(Image.Transpose.FLIP_LEFT_RIGHT)
    return img


def blink(img: Image.Image, y: int = 0) -> Image.Image:
    d = ImageDraw.Draw(img)
    d.rectangle((13, 16 + y, 15, 17 + y), fill=FUR)
    d.rectangle((31, 16 + y, 33, 17 + y), fill=FUR)
    d.line((13, 17 + y, 15, 17 + y), fill=EYE)
    d.line((31, 17 + y, 33, 17 + y), fill=EYE)
    return img


def working(i: int) -> Image.Image:
    img = base(dy=0 if i % 2 == 0 else 1)
    d = ImageDraw.Draw(img)
    # laptop
    rr(d, (15, 34, 33, 44), 1, OUTLINE)
    rr(d, (16, 35, 32, 43), 1, LAPTOP)
    d.rectangle((18, 36, 30, 41), fill=SCREEN_DARK)
    d.rectangle((18, 36, 30, 40), fill=SCREEN if i % 3 else SCREEN_DARK)
    d.line((17, 42, 31, 42), fill=LAPTOP_DARK)
    d.line((13, 45, 35, 45), fill=OUTLINE)
    d.line((14, 46, 34, 46), fill=LAPTOP_DARK)
    # paws on the keyboard
    for px, off in ((16, i % 2), (27, (i + 1) % 2)):
        d.rectangle((px, 43 - off, px + 4, 44 - off), fill=FUR_DARK)
    return img


def reviewing(i: int) -> Image.Image:
    img = base(dy=0)
    d = ImageDraw.Draw(img)
    # paper
    d.rectangle((31, 30, 43, 44), fill=OUTLINE)
    d.rectangle((32, 31, 42, 43), fill=PAPER)
    for row in range(34, 42, 2):
        d.line((34, row, 40, row), fill=PAPER_LINE)
    # magnifier
    d.ellipse((33, 24, 41, 32), outline=OUTLINE, width=1)
    d.ellipse((34, 25, 40, 31), outline=SCREEN_DARK, width=1)
    d.line((41, 32, 44, 35), fill=OUTLINE)
    return img


def failed(i: int) -> Image.Image:
    img = base(dy=0 if i % 2 == 0 else -1)
    d = ImageDraw.Draw(img)
    # X eyes
    d.rectangle((12, 14, 17, 19), fill=FUR)
    d.rectangle((30, 14, 35, 19), fill=FUR)
    d.line((12, 14, 17, 19), fill=EYE)
    d.line((17, 14, 12, 19), fill=EYE)
    d.line((30, 14, 35, 19), fill=EYE)
    d.line((35, 14, 30, 19), fill=EYE)
    # sweat
    d.rectangle((36, 12 + i % 2, 37, 15 + i % 2), fill=SWEAT)
    d.point((35, 13 + i % 2), fill=SWEAT)
    return img


def waving(i: int) -> Image.Image:
    img = base(dy=0)
    d = ImageDraw.Draw(img)
    arm_x = [37, 38, 37, 36][i % 4]
    arm_y = [24, 20, 18, 20][i % 4]
    # one arm from the shoulder up past the cheek, so it reads as waving
    rr(d, (arm_x, arm_y, arm_x + 3, 35), 1, OUTLINE)
    rr(d, (arm_x + 1, arm_y + 1, arm_x + 2, 34), 1, FUR)
    # paw at the top
    rr(d, (arm_x - 1, arm_y - 3, arm_x + 4, arm_y), 1, OUTLINE)
    rr(d, (arm_x, arm_y - 2, arm_x + 3, arm_y - 1), 1, FUR)
    return img


def jumping(i: int) -> Image.Image:
    dy = [0, -4, -7, -4, 0][i]
    squash = 1 if i == 4 else 0
    img = base(dy=dy, squash=squash)
    d = ImageDraw.Draw(img)
    if i in (1, 2, 3):
        d.rectangle((9, 12 + dy, 12, 18 + dy), fill=FUR_DARK)
        d.rectangle((36, 12 + dy, 39, 18 + dy), fill=FUR_DARK)
    return img


def running(i: int) -> Image.Image:
    img = base(dy=0 if i % 2 == 0 else -1)
    d = ImageDraw.Draw(img)
    # legs alternate
    d.rectangle((14, 44, 21, 48), fill=OUTLINE)
    d.rectangle((27, 44, 34, 48), fill=OUTLINE)
    front = i % 4 < 2
    d.rectangle((13 if front else 16, 45, 19 if front else 22, 48), fill=FUR_DARK)
    d.rectangle((28 if front else 25, 45, 31 if front else 34, 48), fill=FUR_DARK)
    # motion lines
    if i % 2:
        d.line((4, 26, 8, 26), fill=SHADOW)
        d.line((2, 33, 7, 33), fill=SHADOW)
    return img


def waiting(i: int) -> Image.Image:
    dy = [0, 1, 1, 0, 0, 1][i]
    img = base(dy=dy)
    d = ImageDraw.Draw(img)
    shift = [0, 0, 1, 1, -1, -1][i]
    for ex in (13, 31):
        d.rectangle((ex, 16 + dy, ex + 2, 17 + dy), fill=FUR)
        d.rectangle((ex + shift, 16 + dy, ex + 2 + shift, 17 + dy), fill=EYE)
        d.point((ex + 1 + shift, 16 + dy), fill=WHITE)
    return img


ANIMS = {
    'idle': (6, lambda i: blink(base(dy=[0, 0, 1, 1, 0, 0][i]), y=[0, 0, 1, 1, 0, 0][i]) if i == 3 else base(dy=[0, 0, 1, 1, 0, 0][i])),
    'waiting': (6, waiting),
    'working': (6, working),
    'review': (6, reviewing),
    'failed': (8, failed),
    'wave': (4, waving),
    'jump': (5, jumping),
    'run-right': (8, running),
    'run-left': (8, lambda i: running(i).transpose(Image.Transpose.FLIP_LEFT_RIGHT)),
}


def main() -> None:
    pack_path = OUT / 'pack.json'
    pack = json.loads(pack_path.read_text(encoding='utf-8'))
    pack['pixelArt'] = True
    pack['scale'] = SCALE
    pack['canvas'] = {'w': W, 'h': H}
    pack['anchor'] = {'x': 24, 'baseline': 49}
    pack['contentBox'] = {'x': 8, 'y': 7, 'w': 32, 'h': 43}
    pack['hitBoxes'] = {
        'default': {'x': 10, 'y': 9, 'w': 28, 'h': 40},
        'wide': {'x': 6, 'y': 6, 'w': 36, 'h': 44},
        'byAnim': {
            'working': {'x': 10, 'y': 9, 'w': 28, 'h': 40},
            'wave': {'x': 10, 'y': 9, 'w': 30, 'h': 40},
        },
        'wideAnims': ['failed', 'jump'],
    }
    for name, (count, draw) in ANIMS.items():
        frames = [draw(i).resize((W * SCALE, H * SCALE), Image.Resampling.NEAREST) for i in range(count)]
        sheet = Image.new('RGBA', (W * SCALE * count, H * SCALE), (0, 0, 0, 0))
        for i, frame in enumerate(frames):
            sheet.paste(frame, (i * W * SCALE, 0))
        sheet.save(OUT / f'{name}.png', optimize=True)
        anim = pack['animations'][name]
        anim['frameW'] = W * SCALE
        anim['frameH'] = H * SCALE
        anim['cols'] = count
        anim['box'] = {'x': 0, 'y': 0, 'w': W, 'h': H}
    pack_path.write_text(json.dumps(pack, ensure_ascii=False, indent=2) + '\n', encoding='utf-8')
    print('wrote', len(ANIMS), 'sheets to', OUT)


if __name__ == '__main__':
    main()
