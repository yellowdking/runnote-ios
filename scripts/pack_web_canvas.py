#!/usr/bin/env python3
"""Pack desktop `run-note/web/` canvas CSS/JS assets into readable UTF-8 line chunks (`<= 570 L`, `<= 22 KB`)."""

from __future__ import annotations

import argparse
import hashlib
import json
from pathlib import Path

CHUNK_MAX_LINES = 570
CHUNK_MAX_BYTES = 22_000

VENDOR_FILES: tuple[str, ...] = (
    "styles/tokens.css",
    "styles/editors.css",
    "js/icons.js",
    "js/editors/sketch-editor.js",
    "js/editors/mindmap-editor.js",
    "js/editors/topology-editor.js",
)


def _split_utf8_chunks(raw: bytes) -> list[bytes]:
    lines = raw.splitlines(keepends=True)
    if not lines:
        return [b""]

    chunks: list[bytes] = []
    cur_lines: list[bytes] = []
    cur_bytes = 0

    for line in lines:
        line_len = len(line)
        if cur_lines and (len(cur_lines) >= CHUNK_MAX_LINES or cur_bytes + line_len > CHUNK_MAX_BYTES):
            chunks.append(b"".join(cur_lines))
            cur_lines = []
            cur_bytes = 0
        cur_lines.append(line)
        cur_bytes += line_len

    if cur_lines:
        chunks.append(b"".join(cur_lines))

    return chunks


def pack_web_canvas(web_root: Path, archive_dir: Path) -> dict:
    if not web_root.is_dir():
        raise FileNotFoundError(f"Desktop web directory not found: {web_root}")

    archive_dir.mkdir(parents=True, exist_ok=True)
    for pattern in ("*.b64", "*.css", "*.js", "*.txt"):
        for stale in archive_dir.glob(pattern):
            stale.unlink()

    entries: list[dict] = []
    for rel in VENDOR_FILES:
        src = web_root / rel
        if not src.is_file():
            raise FileNotFoundError(f"Missing required vendor file: {src}")

        raw = src.read_bytes().replace(b"\r\n", b"\n")
        sha256_hex = hashlib.sha256(raw).hexdigest()
        safe_stem = rel.replace("/", "__").replace(".", "_")
        raw_chunks = _split_utf8_chunks(raw)

        chunk_names: list[str] = []
        for idx, chunk_bytes in enumerate(raw_chunks):
            cname = f"{safe_stem}.part{idx:02d}{src.suffix}"
            (archive_dir / cname).write_bytes(chunk_bytes)
            chunk_names.append(cname)

        entries.append(
            {
                "target": f"vendor/{rel}",
                "rawBytes": len(raw),
                "sha256": sha256_hex,
                "encoding": "utf8-concat",
                "chunks": chunk_names,
            }
        )

    manifest = {
        "schemaVersion": 1,
        "chunkMaxLines": CHUNK_MAX_LINES,
        "chunkMaxBytes": CHUNK_MAX_BYTES,
        "files": entries,
    }
    manifest_path = archive_dir / "manifest.json"
    manifest_path.write_bytes((json.dumps(manifest, indent=2, ensure_ascii=False) + "\n").encode("utf-8"))
    return manifest


def main() -> None:
    repo_root = Path(__file__).resolve().parent.parent
    default_web = repo_root.parent / "run-note" / "web"
    default_archive = repo_root / "RunNoteApp" / "WebCanvasArchive"

    parser = argparse.ArgumentParser(description="Pack RunNote WebCanvas vendor assets into readable UTF-8 chunks.")
    parser.add_argument("--web-root", type=Path, default=default_web)
    parser.add_argument("--archive-dir", type=Path, default=default_archive)
    args = parser.parse_args()

    manifest = pack_web_canvas(args.web_root.resolve(), args.archive_dir.resolve())
    total_chunks = sum(len(f["chunks"]) for f in manifest["files"])
    print(f"[pack_web_canvas] Packed {len(manifest['files'])} files into {total_chunks} UTF-8 chunks at {args.archive_dir}")


if __name__ == "__main__":
    main()
