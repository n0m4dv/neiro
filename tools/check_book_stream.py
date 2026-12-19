#!/usr/bin/env python3
"""Целостность потока книг перед полным скармливанием.

Проверяет, что:
  * манифест покрывает все куски из state.json (102 train + 11 val = 113);
  * все NRW1-файлы на месте;
  * part_index каждой книги идёт без пропусков (логическая полнота);
  * нарезка по секциям/абзацам всё ещё работает (test_book_stream.test_boundaries).

--strict возвращает FAIL, если потока нет: используется в плане book2.
Без --strict отсутствие runtime-потока — SKIP, чтобы make test-algo не зависел
от артефактов обучения.
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
from prep_book_stream import FIELDS, MANIFEST, STATE  # noqa: E402
from test_book_stream import test_boundaries  # noqa: E402


def check(stream: Path) -> dict:
    state = json.loads((stream / STATE).read_text(encoding="utf-8"))
    lines = (stream / MANIFEST).read_text(encoding="utf-8").splitlines()
    if not lines or not lines[0].startswith("#"):
        raise SystemExit(f"BOOK STREAM CHECK FAIL: нет заголовка {MANIFEST}")
    rows = []
    for line in lines[1:]:
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != len(FIELDS):
            raise SystemExit(f"BOOK STREAM CHECK FAIL: битая строка {line!r}")
        rows.append(dict(zip(FIELDS, parts)))
    if len(rows) != state["chunks"]:
        raise SystemExit("BOOK STREAM CHECK FAIL: chunks в манифесте != state.json")
    missing = [r["path"] for r in rows if not (stream / r["path"]).is_file()]
    if missing:
        raise SystemExit(f"BOOK STREAM CHECK FAIL: нет файлов: {missing[:3]}")

    parts: dict[str, list[int]] = {}
    for row in rows:
        parts.setdefault(row["book_id"], []).append(int(row["part_index"]))
    for book, idx in parts.items():
        if sorted(idx) != list(range(len(idx))):
            raise SystemExit(f"BOOK STREAM CHECK FAIL: пропуск части у {book}")

    train = sum(1 for r in rows if r["val"] == "0")
    val = sum(1 for r in rows if r["val"] == "1")
    if train <= 0 or val <= 0:
        raise SystemExit("BOOK STREAM CHECK FAIL: нет train/val-частей")
    test_boundaries()
    return {
        "chunks": len(rows), "train": train, "val": val,
        "tokens": state["tokens"], "books": sorted(parts),
        "part_chars": state["part_chars"], "overlap_chars": state["overlap_chars"],
        "boundaries": "section/paragraph/sentence/word",
    }


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--strict", action="store_true")
    ap.add_argument("--stream", default=str(ROOT / "kokan/book_stream"))
    args = ap.parse_args()
    stream = Path(args.stream)
    if not (stream / STATE).is_file() or not (stream / MANIFEST).is_file():
        if args.strict:
            print(f"BOOK STREAM CHECK FAIL: нет потока {stream}", file=sys.stderr)
            return 1
        print("BOOK STREAM CHECK SKIP: нет потока")
        return 0
    print("BOOK STREAM CHECK OK", json.dumps(check(stream), ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
