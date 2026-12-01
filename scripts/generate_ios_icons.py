#!/usr/bin/env python3
"""Zero-dependency pure-Python generator for RunNote iOS `Assets.xcassets` (1024x1024 AppIcon + AccentColor)."""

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


def _sd_rounded_box(px: float, py: float, cx: float, cy: float, hw: float, hh: float, r: float) -> float:
    dx = abs(px - cx) - (hw - r)
    dy = abs(py - cy) - (hh - r)
    out_d = math.hypot(max(dx, 0.0), max(dy, 0.0))
    in_d = min(max(dx, dy), 0.0)
    return out_d + in_d - r


def _sd_segment(px: float, py: float, ax: float, ay: float, bx: float, by: float) -> float:
    vx, vy = bx - ax, by - ay
    wx, wy = px - ax, py - ay
    denom = vx * vx + vy * vy
    t = 0.0 if denom == 0.0 else max(0.0, min(1.0, (wx * vx + wy * vy) / denom))
    proj_x = ax + t * vx
    proj_y = ay + t * vy
    return math.hypot(px - proj_x, py - proj_y)


def _smooth_alpha(sd: float, aa: float = 1.6) -> float:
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
    """Render a crisp celadon-jade & warm-porcelain 1024x1024 icon (< 35 KB PNG via quantized smooth gradient)."""
    porcelain = (252.0, 251.0, 248.0)   # #FCFBF8
    jade_line = (75.0, 139.0, 120.0)    # #4B8B78
    amber_dot = (200.0, 138.0, 82.0)    # #C88A52

    rows: list[bytes] = []
    inv_n = 1.0 / float(size - 1)

    for y in range(size):
        ty = y * inv_n
        row = bytearray(size * 3)
        # Quantize background slightly to 2-level steps so 1024x1024 PNG compresses cleanly under 30 KB
        bg_top = (82.0, 150.0, 130.0)
        bg_bot = (54.0, 108.0, 92.0)
        base_r = round(bg_top[0] * (1.0 - ty) + bg_bot[0] * ty)
        base_g = round(bg_top[1] * (1.0 - ty) + bg_bot[1] * ty)
        base_b = round(bg_top[2] * (1.0 - ty) + bg_bot[2] * ty)
        bg_col = (float(base_r), float(base_g), float(base_b))

        fy = float(y)
        # Fast Y-bounds check: outside central motif [200..824], entire scanline is pure celadon background!
        if fy < 196.0 or fy > 828.0:
            unit = bytes((base_r, base_g, base_b))
            rows.append(unit * size)
            continue

        idx = 0
        for x in range(size):
            fx = float(x)
            if fx < 220.0 or fx > 804.0:
                row[idx] = base_r
                row[idx + 1] = base_g
                row[idx + 2] = base_b
                idx += 3
                continue

            col = bg_col

            # Soft Porcelain Notebook Card (centered at 512, 512, half-size 256 x 284, corner radius 88)
            sd_card = _sd_rounded_box(fx, fy, 512.0, 512.0, 256.0, 284.0, 88.0)
            a_card = _smooth_alpha(sd_card)
            if a_card > 0.0:
                col = _blend(col, porcelain, a_card)

                # Three minimalist rounded celadon note lines inside the card
                for ly, x_end in ((412.0, 636.0), (512.0, 636.0), (612.0, 548.0)):
                    sd_line = _sd_segment(fx, fy, 376.0, ly, x_end, ly) - 21.0
                    a_line = _smooth_alpha(sd_line)
                    if a_line > 0.0:
                        col = _blend(col, jade_line, a_line)

                # Warm amber seal accent dot at bottom-right of third line
                sd_dot = math.hypot(fx - 618.0, fy - 612.0) - 24.0
                a_dot = _smooth_alpha(sd_dot)
                if a_dot > 0.0:
                    col = _blend(col, amber_dot, a_dot)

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
                    "components": {"alpha": "1.000", "blue": "0.471", "green": "0.545", "red": "0.294"},
                },
                "idiom": "universal",
            },
            {
                "appearances": [{"appearance": "luminosity", "value": "dark"}],
                "color": {
                    "color-space": "srgb",
                    "components": {"alpha": "1.000", "blue": "0.608", "green": "0.702", "red": "0.420"},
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
