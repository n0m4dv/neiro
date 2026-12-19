#!/usr/bin/env python3
"""Smoke-тест «шагов скармливания» книг: дедупликация и манифест."""

from __future__ import annotations

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SRC = ROOT / "models/neiromantik/dialog.core.txt"
MERGES = "kokan/ru_v02/ids/merges.txt"

from prep_book_stream import split_chunks  # noqa: E402


def test_boundaries() -> None:
    """Куски не должны обрываться внутри слова/предложения/абзаца."""
    p1 = "Первый абзац. Он короткий."
    p2 = "Второй абзац, внутри которого тоже есть предложения. И ещё одно."
    p3 = "Третий абзац завершает текст."
    paragraphs = "\n\n".join((p1, p2, p3))

    # цель попадает внутрь второго абзаца — откатываемся к концу первого
    spans = split_chunks(paragraphs, len(p1) + 2 + 15, 0)
    if not spans or paragraphs[spans[0][0]:spans[0][1]] != p1:
        print("BOOK STREAM TEST FAIL: не откатились к границе абзаца", spans[:2])
        raise SystemExit(1)

    # без абзацев режем по предложению
    sentences = "Первое предложение. Второе предложение. Третье предложение."
    spans = split_chunks(sentences, 25, 0)
    if not spans or not sentences[spans[0][0]:spans[0][1]].rstrip().endswith("."):
        print("BOOK STREAM TEST FAIL: разрез внутри предложения", spans[:2])
        raise SystemExit(1)

    # без предложений — хотя бы по слову; перекрытие тоже не начинается
    # с середины слова
    words = "aaaaaaaaaa bbbbbbbbbb cccccccccc dddddddddd"
    for overlap in (0, 10):
        spans = split_chunks(words, 15, overlap)
        for s, e in spans:
            if s > 0 and words[s - 1].isalnum() and words[s].isalnum():
                print("BOOK STREAM TEST FAIL: старт внутри слова", s, spans)
                raise SystemExit(1)
            if e < len(words) and words[e - 1].isalnum() and words[e].isalnum():
                print("BOOK STREAM TEST FAIL: конец внутри слова", e, spans)
                raise SystemExit(1)


def run(out_dir: Path) -> dict:
    proc = subprocess.run(
        [sys.executable, "tools/prep_book_stream.py", "--book",
         str(SRC.relative_to(ROOT)), "--book-id", "smoke", "--out-dir", str(out_dir),
         "--merges", MERGES, "--part-chars", "2000", "--val-every", "3"],
        cwd=ROOT, capture_output=True, text=True, check=True,
    )
    match = re.search(r"\{.*\}", proc.stdout)
    if not match:
        print("BOOK STREAM TEST FAIL: нет JSON в выводе:", proc.stdout, proc.stderr)
        raise SystemExit(1)
    return json.loads(match.group())


def main() -> int:
    test_boundaries()
    if not SRC.exists() or not (ROOT / MERGES).exists():
        print("BOOK STREAM TEST SKIP: нет исходников для smoke")
        return 0
    with tempfile.TemporaryDirectory(prefix="neiro_book_stream_") as tmp:
        out = Path(tmp)
        first = run(out)
        second = run(out)
        if first["chunks"] <= 0 or first["tokens"] <= 0:
            print("BOOK STREAM TEST FAIL: пустой поток:", first)
            return 1
        if second["added"] != 0 or second["chunks"] != first["chunks"]:
            print("BOOK STREAM TEST FAIL: дедупликация:", first, second)
            return 1
        manifest = out / "manifest.tsv"
        if not manifest.exists() or not (out / "val_ids.nrw").exists():
            print("BOOK STREAM TEST FAIL: нет manifest.tsv / val_ids.nrw")
            return 1
    print("BOOK STREAM TEST OK: chunks=%d tokens=%d dedup=OK"
          % (first["chunks"], first["tokens"]))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
