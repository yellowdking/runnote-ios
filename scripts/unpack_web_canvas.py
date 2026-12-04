#!/usr/bin/env python3
"""Unpack & SHA-256 verify `RunNoteApp/WebCanvasArchive/` chunks into `RunNoteApp/WebCanvas/vendor/`."""

from __future__ import annotations

import argparse
import base64
import hashlib
import json
import shutil
import zlib
from pathlib import Path


def unpack_web_canvas(archive_dir: Path, web_canvas_dir: Path, *, verify_only: bool = False) -> int:
    manifest_path = archive_dir / "manifest.json"
    if not manifest_path.is_file():
        raise FileNotFoundError(f"Missing WebCanvasArchive manifest: {manifest_path}")

    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    files = manifest.get("files") or []
    if not files:
        raise ValueError("WebCanvasArchive manifest contains zero files")

    restored_entries: list[tuple[str, bytes]] = []
    for item in files:
        rel_target = str(item["target"]).lstrip("/")
        if ".." in rel_target.split("/"):
            raise ValueError(f"Unsafe target path in manifest: {rel_target}")

        expected_sha = str(item["sha256"]).lower()
        expected_len = int(item["rawBytes"])
        enc = str(item.get("encoding") or "utf8-concat").strip().lower()
        chunks = item.get("chunks") or []
        if not chunks:
            raise ValueError(f"No chunks listed for {rel_target}")

        if enc == "utf8-concat":
            raw = b"".join((archive_dir / cname).read_bytes().replace(b"\r\n", b"\n") for cname in chunks)
        elif enc == "zlib+base64":
            joined_b64 = b"".join(b"".join((archive_dir / cname).read_bytes().split()) for cname in chunks)
            compressed = base64.b64decode(joined_b64, validate=True)
            raw = zlib.decompress(compressed)
        else:
            raise ValueError(f"Unsupported encoding {enc!r} for {rel_target}")

        actual_len = len(raw)
        actual_sha = hashlib.sha256(raw).hexdigest()
        if actual_len != expected_len or actual_sha != expected_sha:
            raise ValueError(
                f"Integrity mismatch for {rel_target}: expected ({expected_len} B, {expected_sha}), "
                f"got ({actual_len} B, {actual_sha})"
            )

        restored_entries.append((rel_target, raw))

    if not verify_only:
        vendor_dir = web_canvas_dir / "vendor"
        if vendor_dir.exists():
            shutil.rmtree(vendor_dir)
        for rel_target, raw in restored_entries:
            dest = web_canvas_dir / rel_target
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_bytes(raw)

    return len(restored_entries)


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    default_archive = repo_root / "RunNoteApp" / "WebCanvasArchive"
    default_web_canvas = repo_root / "RunNoteApp" / "WebCanvas"

    parser = argparse.ArgumentParser(description="Unpack & verify RunNote WebCanvas vendor assets.")
    parser.add_argument("--archive-dir", type=Path, default=default_archive)
    parser.add_argument("--web-canvas-dir", type=Path, default=default_web_canvas)
    parser.add_argument("--verify-only", action="store_true", help="Verify SHA-256 and sizes in memory without writing vendor/")
    parser.add_argument("--clean", action="store_true", help="Remove generated WebCanvas/vendor directory")
    args = parser.parse_args()

    web_canvas_dir = args.web_canvas_dir.resolve()
    if args.clean:
        vendor_dir = web_canvas_dir / "vendor"
        if vendor_dir.exists():
            shutil.rmtree(vendor_dir)
            print(f"[unpack_web_canvas] Removed {vendor_dir}")
        return

    count = unpack_web_canvas(args.archive_dir.resolve(), web_canvas_dir, verify_only=args.verify_only)
    mode_label = "Verified" if args.verify_only else "Unpacked & verified"
    print(f"[unpack_web_canvas] {mode_label} {count} vendor files.")


if __name__ == "__main__":
    main()
