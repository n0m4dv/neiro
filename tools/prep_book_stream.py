#!/usr/bin/env python3
"""Подготовка «шагов скармливания» книг для neiro.

Пользователь читает несколько книг не подряд, а частями. Этот инструмент
разбивает присланную часть книги на независимые куски («шаги»), кодирует их
в BPE-ID и ведёт манифест. Повторная подача той же части не дублирует данные
(дедупликация по sha256), а новые части книг просто добавляются в конец
очереди. Обучение идёт 100% на neiro (tools/feed_book.sh вызывает train_v4.nr),
Python здесь только готовит ID и манифест.

Usage:
  python3 tools/prep_book_stream.py --book path/to/book1.txt --book-id book1 \
      --out-dir kokan/book_stream
  python3 tools/prep_book_stream.py --book path/to/book1_part2.txt --book-id book1 \
      --out-dir kokan/book_stream        # добавятся только новые куски
  python3 tools/prep_book_stream.py --status --out-dir kokan/book_stream
"""

from __future__ import annotations

import argparse
import array
import datetime as dt
import hashlib
import json
import re
import struct
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402

ROOT = Path(__file__).resolve().parent.parent
BPE_OFFSET = 4096
MANIFEST = "manifest.tsv"
STATE = "state.json"
FIELDS = ("step", "book_id", "part_index", "char_start", "char_end",
          "sha256", "n_ids", "path", "val")


def write_nrw1_column(path: Path, values: list[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    arr = array.array("d", values)
    if arr.itemsize != 8:
        raise SystemExit("prep_book_stream: нужен f64 размером 8 байт")
    tmp = path.with_suffix(".nrw.tmp")
    with tmp.open("wb") as f:
        f.write(b"NRW1")
        f.write(struct.pack("<QQ", len(values), 1))
        arr.tofile(f)
    tmp.replace(path)


def normalize(text: str) -> str:
    return "\n".join(line.rstrip() for line in text.replace("\r\n", "\n").split("\n"))


def load_manifest(out_dir: Path) -> list[dict[str, str]]:
    path = out_dir / MANIFEST
    if not path.exists():
        return []
    lines = path.read_text(encoding="utf-8").splitlines()
    if not lines or not lines[0].startswith("#"):
        raise SystemExit(f"prep_book_stream: нет заголовка в {path}")
    rows = []
    for line in lines[1:]:
        if not line.strip():
            continue
        parts = line.split("\t")
        if len(parts) != len(FIELDS):
            raise SystemExit(f"prep_book_stream: битая строка манифеста: {line!r}")
        rows.append(dict(zip(FIELDS, parts)))
    return rows


# Границы куска книги, от самой сильной к самой слабой:
#   1 — начало секции/главы или пустая строка (абзац);
#   2 — конец предложения;
#   3 — пробел между словами.
# Никогда не режем внутри слова. Перекрытие тоже сдвигается к ближайшей
# чистой границе, поэтому `--overlap-chars` — верхняя граница, а не точное
# число символов.
HEADING_RE = re.compile(r"^[ \t]*#{1,6}[ \t]", re.M)
SECTION_RE = re.compile(
    r"^[ \t]*(?:глава|часть|раздел|книга|том|chapter|part|section)\b",
    re.I | re.M,
)
PARA_RE = re.compile(r"\n[ \t]*\n")
SENT_RE = re.compile(r"[.!?…][«»\"'”’)\]]*(?=\s|$)")


def _skip_space(text: str, i: int) -> int:
    while i < len(text) and text[i].isspace():
        i += 1
    return i


def _boundaries(text: str, lo: int, hi: int) -> list[tuple[int, int, int]]:
    """Границы в интервале (lo, hi]: (tier, конец куска, старт следующего)."""
    out: list[tuple[int, int, int]] = []
    for rx in (HEADING_RE, SECTION_RE):
        for m in rx.finditer(text, lo, hi):
            h = m.start()
            if lo < h <= hi:
                out.append((1, h, h))
    for m in PARA_RE.finditer(text, lo, hi):
        e, r = m.start(), _skip_space(text, m.end())
        if lo < e <= hi and r > e:
            out.append((1, e, r))
    for m in SENT_RE.finditer(text, lo, hi):
        e = m.end()
        if lo < e <= hi:
            out.append((2, e, _skip_space(text, e)))
    i = lo
    while i < hi:
        if text[i].isspace():
            j = i
            while j < hi and text[j].isspace():
                j += 1
            if i > lo and j <= hi:
                out.append((3, i, j))
            i = j
        else:
            i += 1
    # одинаковая граница может прийти из нескольких правил — оставляем
    # самый сильный tier
    best: dict[tuple[int, int], tuple[int, int, int]] = {}
    for tier, e, r in out:
        key = (e, r)
        if key not in best or tier < best[key][0]:
            best[key] = (tier, e, r)
    return sorted(best.values(), key=lambda b: (b[1], b[0]))


def _pick(bounds: list[tuple[int, int, int]], min_end: int,
          hi: int) -> tuple[int, int, int] | None:
    """Самая поздняя граница нужного tier, которая влезает в [min_end, hi]."""
    for tier in (1, 2, 3):
        cand = [b for b in bounds if b[0] == tier and min_end <= b[1] <= hi]
        if cand:
            return max(cand, key=lambda b: b[1])
    return None


def split_chunks(text: str, part_chars: int, overlap: int) -> list[tuple[int, int]]:
    """Режем по последней подходящей границе (секция/абзац -> предложение ->
    слово), а не по фиксированному символу. Возвращает полуоткрытые интервалы.
    """
    spans: list[tuple[int, int]] = []
    start, n = 0, len(text)
    while start < n:
        target = min(n, start + part_chars)
        if target >= n:
            spans.append((start, n))
            break

        bounds = _boundaries(text, start, target)
        # не делаем крошечные куски: ищем границу во второй половине окна;
        # если там ничего нет — берём любую границу после start
        cut = _pick(bounds, start + part_chars // 2, target)
        if cut is None:
            cut = _pick(bounds, start + 1, target)
        if cut is None:
            # путь только для одного слова длиннее part_chars — режем жёстко,
            # но это уже не середина слова;
            end, cut_resume = target, target
        else:
            _, end, cut_resume = cut
            desired = max(end - overlap, start + 1)
            after = [b for b in bounds if desired <= b[2] < end]
            before = [b for b in bounds if start < b[2] <= desired]
            if after:
                resume = min(after, key=lambda b: b[2])[2]
            elif before:
                resume = max(before, key=lambda b: b[2])[2]
            else:
                resume = cut_resume
            if resume <= start or resume >= end:
                resume = cut_resume
            if resume <= start or resume >= end:
                resume = end

        spans.append((start, end))
        start = resume
    return spans


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--book", help="файл с частью книги (можно вызывать много раз)")
    ap.add_argument("--book-id", help="стабильный идентификатор книги")
    ap.add_argument("--out-dir", default="kokan/book_stream")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--part-chars", type=int, default=65536,
                    help="целевой размер куска; фактический конец сдвигается к границе абзаца/секции")
    ap.add_argument("--overlap-chars", type=int, default=512,
                    help="максимальное перекрытие; старт тоже выравнивается по границе")
    ap.add_argument("--val-every", type=int, default=10,
                    help="каждый N-й кусок объявить val (целыми кусками, без утечки)")
    ap.add_argument("--status", action="store_true")
    args = ap.parse_args()

    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)
    rows = load_manifest(out_dir)

    if args.status:
        total = sum(int(r["n_ids"]) for r in rows)
        books = sorted({r["book_id"] for r in rows})
        print(json.dumps({"chunks": len(rows), "tokens": total,
                          "books": books,
                          "val_chunks": sum(int(r["val"]) for r in rows)},
                         ensure_ascii=False))
        return 0

    if not args.book:
        raise SystemExit("prep_book_stream: нужен --book (или --status)")
    book = Path(args.book)
    if not book.is_absolute():
        book = ROOT / book
    if not book.exists():
        raise SystemExit(f"prep_book_stream: нет файла {book}")
    book_id = args.book_id or book.stem
    text = normalize(book.read_text(encoding="utf-8", errors="ignore"))
    if len(text) < 100:
        raise SystemExit(f"prep_book_stream: слишком мало текста: {len(text)}")

    merges_path = Path(args.merges)
    if not merges_path.is_absolute():
        merges_path = ROOT / merges_path
    merges = [
        tuple(map(int, line.split()))
        for line in merges_path.read_text(encoding="ascii").splitlines()
        if line.strip()
    ]

    seen = {(r["book_id"], r["sha256"]) for r in rows}
    chunks_dir = out_dir / "chunks"
    chunks_dir.mkdir(parents=True, exist_ok=True)
    added = 0
    for idx, (start, end) in enumerate(split_chunks(text, args.part_chars,
                                                     args.overlap_chars)):
        piece = text[start:end]
        digest = hashlib.sha256(piece.encode("utf-8")).hexdigest()
        if (book_id, digest) in seen:
            continue
        ids = encode_bpe(piece.encode("utf-8"), merges)
        if not ids:
            continue
        rel = Path("chunks") / f"{book_id}__{idx:06d}.nrw"
        write_nrw1_column(out_dir / rel, [BPE_OFFSET + tid for tid in ids])
        step = len(rows) + 1
        row = {
            "step": str(step), "book_id": book_id, "part_index": str(idx),
            "char_start": str(start), "char_end": str(end), "sha256": digest,
            "n_ids": str(len(ids)), "path": rel.as_posix(),
            "val": "1" if args.val_every > 0 and step % args.val_every == 0 else "0",
        }
        rows.append(row)
        seen.add((book_id, digest))
        added += 1

    with (out_dir / MANIFEST).open("w", encoding="utf-8") as f:
        f.write("# " + "\t".join(FIELDS) + "\n")
        for r in rows:
            f.write("\t".join(r[k] for k in FIELDS) + "\n")

    # val — целые куски, никогда не участвующие в градиенте. Если val-кусков
    # ещё нет, берём хвост первого куска только как технический val-файл.
    val_values: list[int] = []
    for r in rows:
        if r["val"] == "1":
            arr = array.array("d")
            with (out_dir / r["path"]).open("rb") as f:
                f.seek(20)
                arr.frombytes(f.read())
            val_values.extend(arr)
    if not val_values and rows:
        arr = array.array("d")
        with (out_dir / rows[0]["path"]).open("rb") as f:
            f.seek(20)
            arr.frombytes(f.read())
        val_values = arr[int(len(arr) * 0.9):]
    if val_values:
        write_nrw1_column(out_dir / "val_ids.nrw", [int(v) for v in val_values])

    state = {
        "chunks": len(rows),
        "tokens": sum(int(r["n_ids"]) for r in rows),
        "books": sorted({r["book_id"] for r in rows}),
        "val_chunks": sum(int(r["val"]) for r in rows),
        "part_chars": args.part_chars,
        "overlap_chars": args.overlap_chars,
        "merges": str(merges_path.relative_to(ROOT)),
        "updated": dt.datetime.now(dt.timezone.utc).isoformat(),
    }
    (out_dir / STATE).write_text(
        json.dumps(state, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print("BOOK_STREAM " + json.dumps({"added": added, **state}, ensure_ascii=False))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
