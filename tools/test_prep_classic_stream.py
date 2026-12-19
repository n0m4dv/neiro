#!/usr/bin/env python3
"""Регрессия потока полной классики: секционные куски, дедуп, BPE, val."""

from __future__ import annotations

import json
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MERGES = ROOT / "kokan/ru_v02/ids/merges.txt"
sys.path.insert(0, str(ROOT / "tools"))
from prep_classic_stream import normalize  # noqa: E402


def run(tmp: Path, archive: Path, out: Path, phase: str, *extra: str) -> dict:
    cmd = [sys.executable, str(ROOT / "tools/prep_classic_stream.py"), phase,
           "--archive", str(archive), "--out-dir", str(out),
           "--merges", str(MERGES), "--part-chars", "160",
           "--overlap-chars", "12", "--val-every", "2", *extra]
    proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, encoding="utf-8")
    if proc.returncode != 0:
        print(proc.stdout, proc.stderr, file=sys.stderr)
        raise SystemExit(1)
    return json.loads(proc.stdout.strip().splitlines()[-1])


def main() -> int:
    if not MERGES.is_file():
        print("CLASSIC STREAM TEST SKIP: нет merges")
        return 0
    with tempfile.TemporaryDirectory(prefix="neiro_classic_") as td:
        tmp = Path(td)
        archive = tmp / "archive"
        archive.mkdir()
        text1 = ("Глава первая. первое предложение здесь. Второе предложение тоже.\n\n"
                 "Абзац второй с новым предложением. И ещё одно окончание.\n\n"
                 "Третий абзац завершает эту главу completely.\n")
        text2 = ("Chapter one. Some english sentence here. And another one.\n\n"
                 "Второй текст, чтобы проверить несколько книг. Ещё предложение.\n")
        (archive / "book_1.txt").write_text(text1, encoding="utf-8")
        (archive / "book_2.txt").write_text(text2, encoding="utf-8")
        (archive / "duplicate.txt").write_text(text1, encoding="utf-8")
        (archive / "tiny.txt").write_text("коротко", encoding="utf-8")
        out = tmp / "stream"

        scanned = run(tmp, archive, out, "scan")
        if scanned["chunks"] < 2:
            raise SystemExit(f"CLASSIC STREAM TEST FAIL: мало кусков {scanned}")
        again = run(tmp, archive, out, "scan")
        if again["added_chunks"] != 0:
            raise SystemExit("CLASSIC STREAM TEST FAIL: дедупликация книг не сработала")
        encoded = run(tmp, archive, out, "encode", "--workers", "2")
        if encoded["phase"] != "ready" or encoded["tokens"] <= 0:
            raise SystemExit(f"CLASSIC STREAM TEST FAIL: encode {encoded}")
        if not (out / "val_ids.nrw").is_file():
            raise SystemExit("CLASSIC STREAM TEST FAIL: нет val_ids.nrw")

        manifest = (out / "manifest.tsv").read_text(encoding="utf-8").splitlines()
        sources = {p.stem: normalize(p.read_text(encoding="utf-8"))
                   for p in archive.glob("*.txt")}
        for line in manifest[1:]:
            f = line.split("\t")
            ids, start, end = int(f[6]), int(f[3]), int(f[4])
            if ids <= 0:
                raise SystemExit("CLASSIC STREAM TEST FAIL: пустой кусок")
            text = next(t for stem, t in sources.items()
                        if f[7].startswith(stem) or stem in f[7])
            piece = text[start:end]
            # граница не проходит внутри слова
            if (start > 0 and text[start - 1].isalnum() and text[start].isalnum()):
                raise SystemExit(f"CLASSIC STREAM TEST FAIL: старт внутри слова {start}")
            if end < len(text) and text[end - 1].isalnum() and text[end].isalnum():
                raise SystemExit(f"CLASSIC STREAM TEST FAIL: конец внутри слова {end}")
            import array, struct
            with (out / f[7]).open("rb") as fh:
                assert fh.read(4) == b"NRW1"
                rows, cols = struct.unpack("<QQ", fh.read(16))
                arr = array.array("d")
                arr.frombytes(fh.read())
            if rows != ids or cols != 1 or len(arr) != ids:
                raise SystemExit("CLASSIC STREAM TEST FAIL: NRW1 не совпал с manifest")
            if min(arr) < 4096:
                raise SystemExit("CLASSIC STREAM TEST FAIL: нет BPE offset")
        status = run(tmp, archive, out, "status")
        if status.get("phase") != "ready":
            raise SystemExit(f"CLASSIC STREAM TEST FAIL: status {status}")
    print("CLASSIC STREAM TEST OK: scan+dedup+encode+val+boundaries")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
