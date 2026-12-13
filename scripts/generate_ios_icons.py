#!/usr/bin/env python3
"""Zero-dependency pure-Python generator for RunNote iOS `Assets.xcassets` (1024x1024 Glacial-Jade AppIcon + AccentColor)."""

from __future__ import annotations

import json
import math
import struct
import zlib
from pathlib import Path


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack(">I", len(data)) + tag + data + struct.pack(">I", crc)


def _encode_rgb_png(width: int, height: int, rows: list[bytes]) -> bytes:
    ihdr = struct.pack(">IIBBBBB", width, height, 8, 2, 0, 0, 0)
    raw = b"".join(b"\x00" + row for row in rows)
    idat = zlib.compress(raw, level=9)
    return b"\x89PNG\r\n\x1a\n" + _png_chunk(b"IHDR", ihdr) + _png_chunk(b"IDAT", idat) + _png_chunk(b"IEND", b"")


def _sd_segment(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    vx, vy = bx - ax, by - ay
    wx, wy = px - ax, py - ay
    denom = vx * vx + vy * vy
    t = 0.0 if denom == 0.0 else max(0.0, min(1.0, (wx * vx + wy * vy) / denom))
    proj_x = ax + t * vx
    proj_y = ay + t * vy
    return math.hypot(px - proj_x, py - proj_y)


def _sample_qbez(
    p0: tuple[float, float],
    p1: tuple[float, float],
    p2: tuple[float, float],
    segments: int = 48,
) -> list[tuple[float, float, float, float]]:
    pts: list[tuple[float, float]] = []
    for i in range(segments + 1):
        t = i / float(segments)
        mt = 1.0 - t
        pts.append(
            (
                mt * mt * p0[0] + 2.0 * mt * t * p1[0] + t * t * p2[0],
                mt * mt * p0[1] + 2.0 * mt * t * p1[1] + t * t * p2[1],
            )
        )
    return [(pts[i][0], pts[i][1], pts[i + 1][0], pts[i + 1][1]) for i in range(segments)]


def _point_in_polygon(px: float, py: float, poly: list[tuple[float, float]]) -> bool:
    inside = False
    n = len(poly)
    j = n - 1
    for i in range(n):
        xi, yi = poly[i]
        xj, yj = poly[j]
        if ((yi > py) != (yj > py)) and (px < (xj - xi) * (py - yi) / ((yj - yi) or 1e-12) + xi):
            inside = not inside
        j = i
    return inside


def _smooth_alpha(sd: float, aa: float = 1.5) -> float:
    if sd <= -aa:
        return 1.0
    if sd >= aa:
        return 0.0
    t = (sd + aa) / (2.0 * aa)
    return 1.0 - (t * t * (3.0 - 2.0 * t))


def _blend(bg: tuple[float, float, float], fg: tuple[float, float, float], alpha: float) -> tuple[float, float, float]:
    if alpha <= 0.0:
        return bg
    if alpha >= 1.0:
        return fg
    inv = 1.0 - alpha
    return (bg[0] * inv + fg[0] * alpha, bg[1] * inv + fg[1] * alpha, bg[2] * inv + fg[2] * alpha)


def render_app_icon_png(size: int = 1024) -> bytes:
    """Render a crisp 1024x1024 Glacial-Jade monogram icon matching Desktop & Android v4.9.x."""
    scale = float(size) / 108.0
    lx, rx = 44.5 * scale, 63.5 * scale
    ty, by = 26.5 * scale, 81.5 * scale
    hx0, hx1, hy = 27.5 * scale, 80.5 * scale, 54.0 * scale
    c1 = (73.8 * scale, 38.8 * scale)
    c2 = (34.2 * scale, 69.2 * scale)
    stroke_r = 2.7 * scale
    shadow_dy = 1.6 * scale

    top_curve_segs = _sample_qbez((rx, ty), c1, (hx1, hy), segments=40)
    bot_curve_segs = _sample_qbez((hx0, hy), c2, (lx, by), segments=40)
    all_segs: list[tuple[float, float, float, float]] = [
        (lx, ty, lx, by),
        (rx, ty, rx, by),
        (hx0, hy, hx1, hy),
        *top_curve_segs,
        *bot_curve_segs,
    ]
    top_wing_poly = [(s[0], s[1]) for s in top_curve_segs] + [(hx1, hy), (rx, hy)]
    bot_wing_poly = [(s[0], s[1]) for s in bot_curve_segs] + [(lx, by), (lx, hy)]

    min_x = hx0 - stroke_r - 12.0
    max_x = hx1 + stroke_r + 12.0
    min_y = ty - stroke_r - 12.0
    max_y = by + stroke_r + shadow_dy + 12.0

    wing_top_col = (230.0, 253.0, 253.0)
    wing_bot_col = (208.0, 248.0, 250.0)
    shadow_col = (7.0, 30.0, 36.0)
    stroke_col = (244.0, 254.0, 254.0)

    inv_s = 1.0 / float(size)
    rows: list[bytes] = []

    for y in range(size):
        fy = float(y)
        ny = fy * inv_s
        in_y = min_y <= fy <= max_y
        row = bytearray(size * 3)
        idx = 0
        for x in range(size):
            fx = float(x)
            nx = fx * inv_s

            # Glacial-jade gradient: #7DD0CE -> #2E8B8A -> #154752
            t_diag = min(1.0, max(0.0, (nx + ny * 1.08) / 2.08))
            glow_d = math.hypot((nx - 0.28) / 0.62, (ny - 0.22) / 0.56)
            glow = max(0.0, 1.0 - glow_d) ** 1.9

            r_bg = 96.0 * (1.0 - t_diag) + 21.0 * t_diag + 34.0 * glow
            g_bg = 192.0 * (1.0 - t_diag) + 76.0 * t_diag + 32.0 * glow
            b_bg = 190.0 * (1.0 - t_diag) + 86.0 * t_diag + 30.0 * glow

            sheen_base = max(0.0, 1.0 - (nx + ny * 0.85) / 1.15)
            sheen = (sheen_base ** 2.4) * 0.14
            r_bg = r_bg * (1.0 - sheen) + 230.0 * sheen
            g_bg = g_bg * (1.0 - sheen) + 252.0 * sheen
            b_bg = b_bg * (1.0 - sheen) + 252.0 * sheen
            col = (r_bg, g_bg, b_bg)

            if in_y and min_x <= fx <= max_x:
                if rx <= fx <= hx1 and ty <= fy <= hy and _point_in_polygon(fx, fy, top_wing_poly):
                    col = _blend(col, wing_top_col, 0.28)
                elif hx0 <= fx <= lx and hy <= fy <= by and _point_in_polygon(fx, fy, bot_wing_poly):
                    col = _blend(col, wing_bot_col, 0.22)

                min_d = 1e9
                min_sh_d = 1e9
                sh_fy = fy - shadow_dy
                for ax, ay, bx, by_seg in all_segs:
                    d = _sd_segment(fx, fy, ax, ay, bx, by_seg)
                    if d < min_d:
                        min_d = d
                    ds = _sd_segment(fx, sh_fy, ax, ay, bx, by_seg)
                    if ds < min_sh_d:
                        min_sh_d = ds

                sh_alpha = _smooth_alpha(min_sh_d - (stroke_r + 1.8), aa=6.0) * 0.26
                if sh_alpha > 0.0:
                    col = _blend(col, shadow_col, sh_alpha)

                st_alpha = _smooth_alpha(min_d - stroke_r, aa=1.5)
                if st_alpha > 0.0:
                    col = _blend(col, stroke_col, st_alpha)

            row[idx] = max(0, min(255, int(col[0] + 0.5)))
            row[idx + 1] = max(0, min(255, int(col[1] + 0.5)))
            row[idx + 2] = max(0, min(255, int(col[2] + 0.5)))
            idx += 3

        rows.append(bytes(row))

    return _encode_rgb_png(size, size, rows)


def generate_assets(assets_dir: Path) -> Path:
    assets_dir.mkdir(parents=True, exist_ok=True)
    (assets_dir / "Contents.json").write_text(
        json.dumps({"info": {"author": "xcode", "version": 1}}, indent=2) + "\n",
        encoding="utf-8",
    )

    accent_dir = assets_dir / "AccentColor.colorset"
    accent_dir.mkdir(parents=True, exist_ok=True)
    accent_json = {
        "colors": [
            {
                "color": {
                    "color-space": "srgb",
                    "components": {"alpha": "1.000", "blue": "0.541", "green": "0.545", "red": "0.180"},
                },
                "idiom": "universal",
            },
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (accent_dir / "Contents.json").write_text(json.dumps(accent_json, indent=2) + "\n", encoding="utf-8")

    icon_dir = assets_dir / "AppIcon.appiconset"
    icon_dir.mkdir(parents=True, exist_ok=True)
    icon_png = render_app_icon_png(1024)
    icon_path = icon_dir / "AppIcon.png"
    icon_path.write_bytes(icon_png)

    icon_contents = {
        "images": [
            {
                "filename": "AppIcon.png",
                "idiom": "universal",
                "platform": "ios",
                "size": "1024x1024",
            }
        ],
        "info": {"author": "xcode", "version": 1},
    }
    (icon_dir / "Contents.json").write_text(json.dumps(icon_contents, indent=2) + "\n", encoding="utf-8")
    return icon_path


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    assets_dir = repo_root / "RunNoteApp" / "Resources" / "Assets.xcassets"
    icon_path = generate_assets(assets_dir)
    print(f"[generate_ios_icons] Generated {icon_path} ({icon_path.stat().st_size} B)")


if __name__ == "__main__":
    main()
