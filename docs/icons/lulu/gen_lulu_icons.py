#!/usr/bin/env python3
"""噜噜 launcher icon (桌面图标 的第 5 套) from the pet's own idle frame.

Run from the repo root (or anywhere, the script finds the project by itself):

    python3 docs/icons/lulu/gen_lulu_icons.py            # write the assets
    python3 docs/icons/lulu/gen_lulu_icons.py --check    # report what would change

Source: the high-resolution idle sheet `FINAL.png` (2100×330, seven 300×330 frames,
00–06) in the dsh-pet plugin, frame 01 (the roundest eyes). The sheet has a flat
dark background and no alpha, so the head is matted out of it here: the silhouette
comes from the background distance, holes (pupils) are filled from the border, the
edge colours are decontaminated with a normalised blur of the interior (so the cut
keeps the art's palette instead of a dark fringe) and only the boundary ring is
graded. A soft shadow, the same one the hand-made candidates carry, grounds the face.

What it writes (all under app/android/app/src/main/res):

    drawable/ic_launcher_lulu_background.xml            the mist gradient, copied from
                                                        ic_launcher_background.xml
    mipmap-{mdpi…xxxhdpi}/ic_launcher_lulu_foreground.png   108/162/216/324/432, face only
    mipmap-{mdpi…xxxhdpi}/ic_launcher_lulu.png              48/72/96/144/192, tile
    mipmap-{mdpi…xxxhdpi}/ic_launcher_lulu_round.png        the same, cut to a circle
    mipmap-anydpi-v26/ic_launcher_lulu{,_round}.xml         <adaptive-icon>
    drawable/ic_launcher_lulu_monochrome.xml                themed-icon silhouette

and, for the record only (never in the APK), next to this script: the source crop
(`lulu-head-frame01.png`), the silhouette's path data (`monochrome-path.txt`) and a
few previews.

Scale: the face (head + ears + 头顶小橘子) is 0.72 of the icon the person sees — the
72-unit visible window of an adaptive icon, and the whole 48…192 legacy tile. The
foreground layer therefore carries it at 0.72 × 72 = 51.84 of its 108 units: the
face's widest point sits ~26 units from the centre, inside the 66-unit safe circle,
so no launcher mask can clip the ears. The brand mark's ink is 49.5 units wide, so
噜噜 reads a touch larger — and 34.5 px at 48 px, which is what 0.72 buys.

Everything below is a parameter: the head/body split, the face's share, the shadow,
the corner radius and the silhouette's smoothing.
"""
from __future__ import annotations

import argparse
import io
import math
import os
import sys

import numpy as np
from PIL import Image, ImageDraw, ImageFilter

# ── parameters ────────────────────────────────────────────────────────────────
SOURCE = os.environ.get(
    'LULU_SOURCE',
    '/root/workspace/plugins/dsh-pet/images/lulu-idle-src/FINAL.png',
)
FRAME = 1                  # the frame whose eyes are roundest
FRAME_PX = 300             # the sheet's cell width

#: The head is the top part of the character's bounding box: the cut lands just under
#: the smile, where the silhouette pinches at the neck.
HEAD_CUT = 0.60

#: The face's share of the visible icon (an adaptive icon's 72-unit window, a legacy tile).
FACE_OF_VISIBLE = 0.72
VISIBLE = 72.0             # the adaptive icon's visible square, in the 108-unit layer
LAYER = 108.0              # the adaptive layer's own size, in units

#: The soft shadow under the face, in the layer's units (of the 108 grid).
SHADOW_SIGMA = 1.4
SHADOW_OFFSET_Y = 1.2
SHADOW_ALPHA = 0.18
SHADOW_COLOUR = (18, 22, 40)

#: Legacy tiles: the same corner radius as the dsh-pocket tiles (make_brand_assets.py).
CORNER_RATIO = 0.2237

#: The mist gradient of ic_launcher_background.xml: light top-left, deep bottom-right.
GRADIENT = ('#9AB0E8', '#405AAD')

DENSITIES = {'mdpi': 48, 'hdpi': 72, 'xhdpi': 96, 'xxhdpi': 144, 'xxxhdpi': 192}

#: The monochrome silhouette: outline resolution, smoothing rounds, simplification (units).
MONO_PX = 640
MONO_SMOOTH = 2
MONO_TOLERANCE = 0.05

HEAD_ARCHIVE = 'lulu-head-frame01.png'

HERE = os.path.dirname(os.path.abspath(__file__))          # docs/icons/lulu
APP = os.path.dirname(os.path.dirname(os.path.dirname(HERE)))  # the repo root
RES = os.path.join(APP, 'app', 'android', 'app', 'src', 'main', 'res')
DART_GLYPH_FILE = os.path.join(
    APP, 'app', 'lib', 'ui', 'settings', 'appearance', 'app_icon_lulu.g.dart')


# ── matting ───────────────────────────────────────────────────────────────────
BG = np.array([24, 24, 28], np.float32)      # the sheet's background


def _component(mask: np.ndarray) -> np.ndarray:
    """The mask's 4-connected region through its centroid, holes filled."""
    ys, xs = np.nonzero(mask)
    img = Image.fromarray((mask * 255).astype('uint8'), 'L').copy()
    ImageDraw.floodfill(img, (int(xs.mean()), int(ys.mean())), 200, thresh=0)
    img = Image.fromarray(((np.array(img) == 200) * 255).astype('uint8'), 'L').copy()
    ImageDraw.floodfill(img, (0, 0), 128, thresh=0)     # the background, from the border
    return np.array(img) != 128


def _morph(mask: np.ndarray, px: int, kind: str) -> np.ndarray:
    filt = (ImageFilter.MaxFilter if kind == 'dilate' else ImageFilter.MinFilter)(2 * px + 1)
    return np.array(Image.fromarray((mask * 255).astype('uint8'), 'L').filter(filt)) > 127


def blur2(a: np.ndarray, sigma: float) -> np.ndarray:
    """Gaussian blur of a 2-D float array (separable; no scipy)."""
    r = max(1, int(3 * sigma + 0.5))
    x = np.arange(-r, r + 1, dtype=np.float32)
    k = np.exp(-0.5 * (x / sigma) ** 2)
    k /= k.sum()
    out = a.astype(np.float32)
    for axis in (0, 1):
        pad = [(0, 0), (0, 0)]
        pad[axis] = (r, r)
        ap = np.pad(out, pad, mode='edge')
        acc = np.zeros_like(out)
        for i, kv in enumerate(k):
            sl = [slice(None), slice(None)]
            sl[axis] = slice(i, i + out.shape[axis])
            acc += kv * ap[tuple(sl)]
        out = acc
    return out


def head_image() -> Image.Image:
    """The face: frame 01 of the sheet, matted, cut under the smile, tightly cropped."""
    src = np.array(Image.open(SOURCE).convert('RGB')).astype(np.float32)
    f = src[:, FRAME_PX * FRAME:FRAME_PX * (FRAME + 1)]
    dist = np.linalg.norm(f - BG, axis=2)
    dist[:26, :44] = 0.0                          # the sheet's frame number
    comp = _component(dist > 14)
    inside = _morph(comp, 2, 'erode')
    w = inside.astype(np.float32)
    bleed = np.dstack([blur2(f[..., i] * w, 3) for i in range(3)]) / np.maximum(blur2(w, 3), 1e-4)[..., None]
    fg = np.where(inside[..., None], f, bleed)    # sharp inside, no dark fringe at the edge
    fb = fg - BG
    den = np.maximum((fb * fb).sum(axis=2), 1e-6)
    alpha = np.clip(((f - BG) * fb).sum(axis=2) / den, 0, 1)
    alpha[~_morph(comp, 2, 'dilate')] = 0.0
    alpha[inside] = 1.0
    alpha[alpha < 0.06] = 0.0
    rgba = np.dstack([np.clip(fg, 0, 255), alpha * 255]).astype('uint8')

    ys, _ = np.nonzero(alpha > 0.01)
    top, bottom = int(ys.min()), int(ys.max())
    cut = int(round(top + HEAD_CUT * (bottom - top + 1)))
    head = rgba[:cut]
    ys, xs = np.nonzero(head[..., 3] > 0.01)
    return Image.fromarray(head, 'RGBA').crop(
        (int(xs.min()), int(ys.min()), int(xs.max()) + 1, int(ys.max()) + 1)
    )


# ── layers ────────────────────────────────────────────────────────────────────
def gradient_image(size: int) -> Image.Image:
    """The mist gradient, corner to corner like ic_launcher_background.xml's vector."""
    n = np.arange(size, dtype=np.float32) / max(1, size - 1)
    t = (n[:, None] + n[None, :]) / 2.0
    top = np.array([int(GRADIENT[0][i:i + 2], 16) for i in (1, 3, 5)], np.float32)
    bottom = np.array([int(GRADIENT[1][i:i + 2], 16) for i in (1, 3, 5)], np.float32)
    px = top[None, None, :] + (bottom - top)[None, None, :] * t[:, :, None]
    return Image.fromarray(px.round().astype('uint8'), 'RGB').convert('RGBA')


def scale_face(head: Image.Image, box: float) -> Image.Image:
    """The face scaled so that its longer side is [box] px."""
    w, h = head.size
    k = box / max(w, h)
    return head.resize((max(1, round(w * k)), max(1, round(h * k))), Image.LANCZOS)


def face_layer(head: Image.Image, size: int, box: float, shadow: bool = True) -> Image.Image:
    """[size] square, transparent: the face (longer side [box] px) centred, soft shadow under it."""
    face = scale_face(head, box)
    layer = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    at = ((size - face.width) // 2, (size - face.height) // 2)
    if shadow:
        silhouette = Image.new('RGBA', (size, size), (0, 0, 0, 0))
        silhouette.paste(face, (at[0], at[1] + round(SHADOW_OFFSET_Y / LAYER * size)), face)
        sigma = max(0.5, SHADOW_SIGMA / LAYER * size)
        a = np.clip(blur2(np.array(silhouette.split()[3], dtype=np.float32) / 255.0, sigma), 0, 1)
        a = a * SHADOW_ALPHA
        shade = np.zeros((size, size, 4), np.uint8)
        shade[..., 0], shade[..., 1], shade[..., 2] = SHADOW_COLOUR
        shade[..., 3] = (a * 255).round().astype('uint8')
        layer.alpha_composite(Image.fromarray(shade, 'RGBA'))
    layer.alpha_composite(face, at)
    return layer


def shape_mask(size: int, round_icon: bool) -> Image.Image:
    m = Image.new('L', (size, size), 0)
    d = ImageDraw.Draw(m)
    if round_icon:
        d.ellipse([0, 0, size - 1, size - 1], fill=255)
    else:
        d.rounded_rectangle([0, 0, size - 1, size - 1], radius=int(size * CORNER_RATIO), fill=255)
    return m


def tile(head: Image.Image, size: int, round_icon: bool) -> Image.Image:
    """A legacy launcher icon: the gradient tile, cut to its shape, the face on top."""
    out = Image.new('RGBA', (size, size), (0, 0, 0, 0))
    out.paste(gradient_image(size), (0, 0), shape_mask(size, round_icon))
    out.alpha_composite(face_layer(head, size, size * FACE_OF_VISIBLE))
    return out


def foreground(head: Image.Image, size: int) -> Image.Image:
    """The adaptive foreground: the face at 0.72 of the visible 72-unit window, centred."""
    return face_layer(head, size, size * FACE_OF_VISIBLE * VISIBLE / LAYER)


# ── the monochrome silhouette ─────────────────────────────────────────────────
def _trace(mask: np.ndarray) -> list[tuple[float, float]]:
    """Moore-neighbour outline of [mask]'s outer boundary, in pixel coordinates."""
    h, w = mask.shape
    steps = [(0, -1), (-1, -1), (-1, 0), (-1, 1), (0, 1), (1, 1), (1, 0), (1, -1)]
    ys, xs = np.nonzero(mask)
    start = (int(ys[0]), int(xs[0]))                 # first pixel in row-major order
    solid = set(zip(ys.tolist(), xs.tolist()))

    def step(i: int) -> tuple[int, int]:
        return steps[i % 8]

    back = (start[0], start[1] - 1)                  # we arrive from the west
    current = start
    points = [(start[1] + 0.5, start[0] + 0.5)]
    seen = set()
    while (current, back) not in seen:
        seen.add((current, back))
        d = steps.index((back[0] - current[0], back[1] - current[1]))
        nxt, prev = None, back
        for i in range(1, 9):
            cand = step(d + i)
            nb = (current[0] + cand[0], current[1] + cand[1])
            if nb in solid:
                nxt = nb
                break
            prev = nb
        if nxt is None:
            break
        back = prev
        current = nxt
        points.append((current[1] + 0.5, current[0] + 0.5))
        if current == start:
            break
    return points


def _chaikin(points: list[tuple[float, float]], rounds: int) -> list[tuple[float, float]]:
    for _ in range(rounds):
        out = []
        n = len(points)
        for i in range(n):
            (x0, y0), (x1, y1) = points[i], points[(i + 1) % n]
            out.append((0.75 * x0 + 0.25 * x1, 0.75 * y0 + 0.25 * y1))
            out.append((0.25 * x0 + 0.75 * x1, 0.25 * y0 + 0.75 * y1))
        points = out
    return points


def _rdp(points: list[tuple[float, float]], eps: float) -> list[tuple[float, float]]:
    if len(points) < 3:
        return points
    stack, keep = [(0, len(points) - 1)], {0, len(points) - 1}
    while stack:
        i, j = stack.pop()
        (x0, y0), (x1, y1) = points[i], points[j]
        dx, dy = x1 - x0, y1 - y0
        n = math.hypot(dx, dy) or 1e-9
        best, at = -1.0, -1
        for k in range(i + 1, j):
            px, py = points[k]
            d = abs(dy * (px - x0) - dx * (py - y0)) / n
            if d > best:
                best, at = d, k
        if best > eps:
            keep.add(at)
            stack += [(i, at), (at, j)]
    return [points[i] for i in sorted(keep)]


def mono_outline(head: Image.Image) -> list[tuple[float, float]]:
    """The face's outline in the 108 grid — head, the two ears, the orange on the crown."""
    w, h = head.size
    k = MONO_PX / max(w, h)
    small = head.split()[3].resize((max(1, round(w * k)), max(1, round(h * k))), Image.LANCZOS)
    points = _trace(np.array(small) > 128)
    box = FACE_OF_VISIBLE * VISIBLE
    scale = box / max(small.size)
    x0 = (LAYER - small.width * scale) / 2
    y0 = (LAYER - small.height * scale) / 2
    points = [(x0 + x * scale, y0 + y * scale) for x, y in points]
    points = _rdp(_chaikin(points, MONO_SMOOTH), MONO_TOLERANCE)
    if len(points) < 8:
        raise SystemExit('monochrome: the face outline did not trace')
    return points


def _fmt(v: float) -> str:
    s = f'{v:.2f}'.rstrip('0').rstrip('.')
    return '0' if s in ('-0', '') else s


def path_data(points: list[tuple[float, float]]) -> str:
    d = ['M%s,%s' % (_fmt(points[0][0]), _fmt(points[0][1]))]
    d += ['L%s,%s' % (_fmt(x), _fmt(y)) for x, y in points[1:]]
    return ''.join(d) + 'Z'


def path_dart(points: list[tuple[float, float]]) -> str:
    d = ['\n    ..moveTo(%s, %s)' % (_fmt(points[0][0]), _fmt(points[0][1]))]
    d += ['\n    ..lineTo(%s, %s)' % (_fmt(x), _fmt(y)) for x, y in points[1:]]
    return ''.join(d) + '\n    ..close()'


# ── the appearance page's preview geometry ────────────────────────────────────
def _span(points: list[tuple[float, float]], y: float) -> tuple[float, float]:
    """The outline's left and right edge at height [y] (the x of each crossing)."""
    xs = []
    n = len(points)
    for i in range(n):
        (x0, y0), (x1, y1) = points[i], points[(i + 1) % n]
        if (y0 <= y < y1) or (y1 <= y < y0):
            xs.append(x0 + (y - y0) / (y1 - y0) * (x1 - x0))
    return min(xs), max(xs)


def art_geometry(head: Image.Image) -> dict:
    """The muzzle, the eyes and the orange on the crown, in the 108 grid.

    The picker draws 桌面图标 的 preview itself (AppIconPreview), so 噜噜's must be drawn
    too: same footprint as the raster (the traced outline), with these few shapes inside.
    """
    a = np.array(head)
    rgb = a[..., :3].astype(int)
    al = a[..., 3]
    h, w = al.shape
    box = FACE_OF_VISIBLE * VISIBLE
    s = box / max(w, h)
    x0, y0 = (LAYER - w * s) / 2, (LAYER - h * s) / 2

    def gx(fx: float) -> float:
        return x0 + fx * w * s

    def gy(fy: float) -> float:
        return y0 + fy * h * s

    # the eyes: the only near-black pixels
    dark = (rgb.sum(axis=2) < 200) & (al > 200)
    ys, xs = np.nonzero(dark)
    mid = float(np.median(xs))
    eyes = []
    for side in (xs < mid, xs >= mid):
        if not side.any():
            continue
        eyes.append(dict(
            cx=gx(xs[side].mean() / w), cy=gy(ys[side].mean() / h),
            r=float(max(xs[side].max() - xs[side].min(), ys[side].max() - ys[side].min()) / 2 * s),
        ))
    eyes.sort(key=lambda e: e['cx'])
    # the muzzle: an orange band whose top edge starts under the eyes and which the head's
    # outline clips at the sides and the flat bottom
    orange = (rgb[..., 0] > 225) & (rgb[..., 1] > 80) & (rgb[..., 1] < 205) & (rgb[..., 2] < 95) & (al > 200)
    centre = orange[int(0.35 * h):, int(0.45 * w):int(0.55 * w)]
    top_row = int(np.argmax(centre.any(axis=1))) if centre.any() else int(0.5 * h)
    top = gy((int(0.35 * h) + top_row) / h)
    muzzle = dict(top=top, bottom=gy(1.0) + 6.0)
    # the orange on the crown: the only orange above the head's shoulders
    widths = np.array([float((al[y] > 128).sum()) for y in range(h)], np.float32)
    crown = int(np.nonzero(widths > 0.6 * float(widths.max()))[0].min())
    ys, xs = np.nonzero(orange[:crown])
    fruit = dict(cx=gx((xs.min() + xs.max() + 1) / 2 / w), cy=gy((ys.min() + ys.max() + 1) / 2 / h),
                 rx=float((xs.max() - xs.min() + 1) / 2 * s), ry=float((ys.max() - ys.min() + 1) / 2 * s))
    # the stem: whatever stands above it
    stem_rows = [y for y in range(int(ys.min())) if widths[y] > 0.8]
    stem_xs = [np.nonzero(al[y] > 128)[0] for y in stem_rows]
    sx = float(np.mean([float(x.mean()) for x in stem_xs])) if stem_xs else w / 2
    stem = dict(x=gx(sx / w), top=gy((min(stem_rows) if stem_rows else int(ys.min())) / h),
                bottom=gy(int(ys.min()) / h), w=1.2)
    return dict(muzzle=muzzle, eyes=eyes, fruit=fruit, stem=stem)


DART_GLYPH = '''// GENERATED by docs/icons/lulu/gen_lulu_icons.py from the pet's frame 01 — do not edit;
// change the art or the parameters there and run it again.
//
// 噜噜 for the 桌面图标 picker's preview: the head's outline (crown, the two ears, the flat cut
// under the smile) traced from the raster, and the few shapes inside it (the orange on the
// crown with its stem, the eyes, the muzzle), all in the launcher's 108 grid at the placement
// mipmap-*/ic_launcher_lulu_foreground.png uses.

// dart format off
import 'dart:ui' show Offset, Path, Rect;

/// 噜噜, in the 108 grid (see `app_icon_picker.dart`).
abstract final class LuluGlyph {
  /// The face: crown, ears, the flat cut under the smile.
  static final Path head = Path()%(path)s;

  /// The orange on the crown, and its stem.
  static const fruit = Rect.fromLTRB(%(fruit_l).4f, %(fruit_t).4f, %(fruit_r).4f, %(fruit_b).4f);
  static const stem = Rect.fromLTRB(%(stem_l).4f, %(stem_t).4f, %(stem_r).4f, %(stem_b).4f);

  /// The muzzle: the band under the eyes, clipped by [head] at the sides and the bottom.
  static const muzzle = Rect.fromLTRB(%(muzzle_l).4f, %(muzzle_t).4f, %(muzzle_r).4f, %(muzzle_b).4f);
  static const muzzleRadius = %(muzzle_r2).4f;

  /// The eyes, and the radius of their glints.
  static const eyes = [%(eyes)s];
  static const eyeRadius = %(eye_r).4f;
  static const glintRadius = %(glint_r).4f;
}
'''


def dart_glyph(head: Image.Image, points: list[tuple[float, float]]) -> str:
    g = art_geometry(head)
    f, s, m = g['fruit'], g['stem'], g['muzzle']
    # The eyes stand on the muzzle's edge in the raster; the preview keeps a hair of the
    # crown under them, and the muzzle's ends round off inside the outline rather than
    # running past it (a band wider than the head would be cut square by the clip).
    if g['eyes']:
        lowest = max(e['cy'] + e['r'] for e in g['eyes'])
        m['top'] = max(m['top'], lowest + 1.3)
    left, right = _span(points, m['top'])
    m['left'] = left + 1.6
    m['right'] = right - 1.6
    m['radius'] = 0.24 * (m['right'] - m['left'])
    eyes = ',\n    '.join('Offset(%.4f, %.4f)' % (e['cx'], e['cy']) for e in g['eyes'])
    return DART_GLYPH % dict(
        path=path_dart(points),
        fruit_l=f['cx'] - f['rx'], fruit_t=f['cy'] - f['ry'],
        fruit_r=f['cx'] + f['rx'], fruit_b=f['cy'] + f['ry'],
        stem_l=s['x'] - s['w'], stem_t=s['top'], stem_r=s['x'] + s['w'], stem_b=s['bottom'],
        muzzle_l=m['left'], muzzle_t=m['top'], muzzle_r=m['right'], muzzle_b=m['bottom'],
        muzzle_r2=m['radius'],
        eyes=eyes,
        eye_r=g['eyes'][0]['r'] if g['eyes'] else 2.4,
        glint_r=0.9,
    )


# ── the XML assets ────────────────────────────────────────────────────────────
BACKGROUND_XML = '''<?xml version="1.0" encoding="utf-8"?>
<!-- 噜噜's launcher background: the mist gradient copied from ic_launcher_background.xml,
     light top-left to deep bottom-right, so 雾蓝 and 噜噜 differ only in the face.
     Authored by docs/icons/lulu/gen_lulu_icons.py. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    xmlns:aapt="http://schemas.android.com/aapt"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path android:pathData="M0,0h108v108h-108z">
        <aapt:attr name="android:fillColor">
            <gradient
                android:type="linear"
                android:startX="7.57"
                android:startY="-5.87"
                android:endX="100.43"
                android:endY="113.87">
                <item android:offset="0" android:color="#FF9AB0E8" />
                <item android:offset="1" android:color="#FF405AAD" />
            </gradient>
        </aapt:attr>
    </path>
</vector>
'''

ADAPTIVE_XML = '''<?xml version="1.0" encoding="utf-8"?>
<!-- Adaptive launcher icon (API 26+): the mist gradient background, 噜噜's face foreground
     (mipmap-*/ic_launcher_lulu_foreground.png), vector silhouette for themed icons. -->
<adaptive-icon xmlns:android="http://schemas.android.com/apk/res/android">
    <background android:drawable="@drawable/ic_launcher_lulu_background" />
    <foreground android:drawable="@mipmap/ic_launcher_lulu_foreground" />
    <monochrome android:drawable="@drawable/ic_launcher_lulu_monochrome" />
</adaptive-icon>
'''

MONO_XML = '''<?xml version="1.0" encoding="utf-8"?>
<!-- Themed-icon (Android 13+) layer: 噜噜's face as one closed silhouette on the 108 grid —
     head, the two ears and the orange with its stem on the crown — at the same placement as
     mipmap/ic_launcher_lulu_foreground.png (0.72 of the visible 72-unit window). The eyes,
     muzzle and mouth are painted colour, so they drop out of a silhouette.
     Authored by docs/icons/lulu/gen_lulu_icons.py. -->
<vector xmlns:android="http://schemas.android.com/apk/res/android"
    android:width="108dp"
    android:height="108dp"
    android:viewportWidth="108"
    android:viewportHeight="108">
    <path
        android:fillColor="#FFFFFFFF"
        android:pathData="%s" />
</vector>
'''


# ── writing ───────────────────────────────────────────────────────────────────
def png(im: Image.Image) -> bytes:
    buf = io.BytesIO()
    im.save(buf, format='PNG', optimize=True)
    return buf.getvalue()


def res_files(head: Image.Image, mono: str) -> dict[str, bytes]:
    """{path under res/: the bytes it should hold}."""
    out = {
        'drawable/ic_launcher_lulu_background.xml': BACKGROUND_XML.encode(),
        'drawable/ic_launcher_lulu_monochrome.xml': (MONO_XML % mono).encode(),
        'mipmap-anydpi-v26/ic_launcher_lulu.xml': ADAPTIVE_XML.encode(),
        'mipmap-anydpi-v26/ic_launcher_lulu_round.xml': ADAPTIVE_XML.encode(),
    }
    for dens, px in DENSITIES.items():
        out[f'mipmap-{dens}/ic_launcher_lulu.png'] = png(tile(head, px, round_icon=False))
        out[f'mipmap-{dens}/ic_launcher_lulu_round.png'] = png(tile(head, px, round_icon=True))
        out[f'mipmap-{dens}/ic_launcher_lulu_foreground.png'] = png(foreground(head, px * 9 // 4))
    return {os.path.join(RES, k): v for k, v in out.items()}


def preview_files(head: Image.Image, points: list[tuple[float, float]]) -> dict[str, bytes]:
    """Eyeball sheets for this folder (never in the APK)."""
    shots = {
        'preview-tile-192.png': tile(head, 192, round_icon=False),
        'preview-round-192.png': tile(head, 192, round_icon=True),
    }
    # What a circle-masking launcher makes of the adaptive icon: background + foreground.
    icon = gradient_image(192)
    icon.alpha_composite(foreground(head, 192))
    circle = shape_mask(192, round_icon=True)
    masked = Image.new('RGBA', (192, 192), (0, 0, 0, 0))
    masked.paste(icon, (0, 0), circle)
    shots['preview-adaptive-circle-192.png'] = masked
    # The shipped sizes side by side, at their own resolution.
    width = sum(DENSITIES.values()) + 8 * (len(DENSITIES) - 1)
    sizes = Image.new('RGBA', (width, 192), (0, 0, 0, 0))
    x = 0
    for px in DENSITIES.values():
        sizes.alpha_composite(tile(head, px, round_icon=False), (x, 0))
        x += px + 8
    shots['preview-sizes.png'] = sizes
    # The vector silhouette, filled, over a dark themed-icon field.
    mono = Image.new('RGBA', (192, 192), (0, 0, 0, 0))
    ImageDraw.Draw(mono).polygon([(x * 192 / LAYER, y * 192 / LAYER) for x, y in points], fill=(255, 255, 255, 255))
    field = Image.new('RGBA', (192, 192), (41, 43, 48, 255))
    field.alpha_composite(mono)
    shots['preview-monochrome-192.png'] = field
    return {os.path.join(HERE, k): png(v) for k, v in shots.items()}


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument('--check', action='store_true', help='write nothing, report the files that would change')
    args = ap.parse_args()

    if not os.path.exists(SOURCE):
        raise SystemExit(f'no source sheet at {SOURCE} (set LULU_SOURCE)')
    head = head_image()
    points = mono_outline(head)
    mono = path_data(points)

    files = res_files(head, mono)
    files.update(preview_files(head, points))
    files[os.path.join(HERE, 'monochrome-path.txt')] = (mono + '\n').encode()
    files[os.path.join(HERE, HEAD_ARCHIVE)] = png(head)
    files[DART_GLYPH_FILE] = dart_glyph(head, points).encode()

    changed = []
    for path, data in files.items():
        old = open(path, 'rb').read() if os.path.exists(path) else None
        if old != data:
            changed.append(os.path.relpath(path, APP))
            if not args.check:
                os.makedirs(os.path.dirname(path), exist_ok=True)
                open(path, 'wb').write(data)

    print(f'噜噜: face {head.size[0]}×{head.size[1]} px, outline {len(points)} points / '
          f'{len(mono)} chars, {len(files)} files')
    if changed:
        print(('would write' if args.check else 'wrote') + f' {len(changed)}:')
        for c in changed:
            print('  ', c)
    else:
        print('everything up to date')
    return 0


if __name__ == '__main__':
    sys.exit(main())
