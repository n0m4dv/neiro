#!/usr/bin/env python3
"""Регрессия диалогового потока из классики."""

from __future__ import annotations

import json
import struct
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MERGES = ROOT / "kokan/ru_v02/ids/merges.txt"


def run(archive: Path, out: Path, phase: str, *extra: str) -> dict:
    cmd = [sys.executable, str(ROOT / "tools/prep_classic_dialogue.py"), phase,
           "--archive", str(archive), "--out-dir", str(out),
           "--merges", str(MERGES), *extra]
    p = subprocess.run(cmd, cwd=ROOT, capture_output=True, encoding="utf-8")
    if p.returncode != 0:
        print(p.stdout, p.stderr, file=sys.stderr)
        raise SystemExit(1)
    return json.loads(p.stdout.strip().splitlines()[-1])


def main() -> int:
    if not MERGES.is_file():
        print("CLASSIC DIALOGUE TEST SKIP: нет merges")
        return 0
    with tempfile.TemporaryDirectory(prefix="neiro_dlg_") as td:
        tmp = Path(td)
        archive = tmp / "archive"
        archive.mkdir()
        (archive / "book.txt").write_text(
            "— Привет, как дела?\n— Хорошо, а у тебя?\n\n"
            "Обычный текст без реплик, который не должен попасть в поток.\n\n"
            "«Ты уже прочитал книгу?» — спросил он.\n"
            "— Да, и она мне очень понравилась!\n",
            encoding="utf-8")
        (archive / "book2.txt").write_text(
            "— Привет, как дела?\n— Хорошо, а у тебя?\n",
            encoding="utf-8")
        out = tmp / "dialogue"
        first = run(archive, out, "extract")
        if first["blocks"] < 2:
            raise SystemExit(f"CLASSIC DIALOGUE TEST FAIL: мало блоков {first}")
        again = run(archive, out, "extract")
        if again["added_blocks"] != 0:
            raise SystemExit("CLASSIC DIALOGUE TEST FAIL: дедуп реплик не сработал")
        enc = run(archive, out, "encode", "--workers", "2")
        if enc["phase"] != "ready" or enc["tokens"] <= 0:
            raise SystemExit(f"CLASSIC DIALOGUE TEST FAIL: encode {enc}")
        with (out / "ids.nrw").open("rb") as fh:
            assert fh.read(4) == b"NRW1"
            rows, cols = struct.unpack("<QQ", fh.read(16))
        if rows != enc["tokens"] or cols != 1:
            raise SystemExit("CLASSIC DIALOGUE TEST FAIL: NRW1 header")
        status = run(archive, out, "status")
        if status.get("phase") != "ready":
            raise SystemExit(f"CLASSIC DIALOGUE TEST FAIL: status {status}")
    print("CLASSIC DIALOGUE TEST OK: extract+dedup+encode")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
