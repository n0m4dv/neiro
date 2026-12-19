#!/usr/bin/env python3
"""Честный русский корпус для новой линии neiromantik-v0.2-ru.

Источник — распакованный tmp/Itar.rar. В отличие от старого prep_arch_v2.py,
где val был «хвостом 10% одного и того же среза», здесь split идёт **по целым
книгам**:

  * файлы выбираются детерминированно (sha256 относительного пути), без ручного
    отбора «удачных» текстов;
  * ~88% символов — train-книги, ~12% — отдельные held-out книги;
  * валидационные книги НЕ попадают в обучение BPE-merge и не участвуют в
    градиентах: train_v2.nr отделяет последние 10% окон, которые целиком
    лежат в held-out части;
  * манифесты фиксируют путь, размер и sha256 каждой книги — split
    воспроизводим и проверяем.

Python используется только для офлайн-подготовки данных; само обучение и
генерация остаются 100% на neiro (train_v2.nr / generate_v2.nr).

Usage:
  python3 tools/prep_ru_v02.py \
      --src-dir kokan/books/itar --out-dir kokan/ru_v02 --chars 20000000
"""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CYRILLIC = set("абвгдеёжзийклмнопрстуфхцчшщъыьэюя")
MULTINEWLINE = re.compile(r"\n{3,}")
HORIZONTAL = re.compile(r"[ \t]{3,}")


def normalize(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n")
    text = MULTINEWLINE.sub("\n\n", text)
    text = HORIZONTAL.sub("  ", text)
    return "\n".join(line.rstrip() for line in text.split("\n"))


def cyrillic_ratio(text: str) -> float:
    sample = text[:4000]
    if not sample:
        return 0.0
    letters = [c for c in sample.lower() if c.isalpha()]
    if not letters:
        return 0.0
    return sum(c in CYRILLIC for c in letters) / len(letters)


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src-dir", default="kokan/books/itar")
    ap.add_argument("--out-dir", default="kokan/ru_v02")
    ap.add_argument("--chars", type=int, default=20_000_000)
    ap.add_argument("--val-frac", type=float, default=0.12)
    ap.add_argument("--min-chars", type=int, default=2000)
    ap.add_argument("--exclude-dir", nargs="*", default=["Эротика и секс"],
                    help="каталоги, которые не попадают в корпус")
    args = ap.parse_args()

    src = Path(args.src_dir)
    if not src.is_absolute():
        src = ROOT / src
    if not src.is_dir():
        raise SystemExit(f"prep_ru_v02: нет каталога {src}")
    # unrar x ... kokan/books/itar/ создаёт внутри _Utf8/
    if (src / "_Utf8").is_dir():
        src = src / "_Utf8"

    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    # Детерминированный порядок: не зависит от порядка записей в RAR и от FS.
    # Регистронезависимое расширение: в архиве есть 41 файл *.TXT.
    excluded = set(args.exclude_dir or [])
    files = sorted(
        (
            p for p in src.rglob("*")
            if p.is_file()
            and p.suffix.lower() == ".txt"
            and not (excluded & set(p.relative_to(src).parts))
        ),
        key=lambda p: sha256_bytes(p.relative_to(src).as_posix().encode()),
    )
    if not files:
        raise SystemExit(f"prep_ru_v02: в {src} нет txt-файлов")

    train_budget = int(args.chars * (1 - args.val_frac))
    val_budget = args.chars - train_budget
    train_parts: list[str] = []
    val_parts: list[str] = []
    train_manifest: list[tuple[str, int, str]] = []
    val_manifest: list[tuple[str, int, str]] = []
    train_chars = 0
    val_chars = 0
    skipped_small = 0
    skipped_lang = 0
    t0 = time.time()

    for path in files:
        if train_chars >= train_budget and val_chars >= val_budget:
            break
        raw = path.read_bytes()
        text = normalize(raw.decode("utf-8", errors="ignore"))
        if len(text) < args.min_chars:
            skipped_small += 1
            continue
        if cyrillic_ratio(text) < 0.35:
            skipped_lang += 1
            continue
        rel = path.relative_to(src).as_posix()
        digest = sha256_bytes(raw)
        if train_chars < train_budget:
            train_parts.append(text)
            train_chars += len(text)
            train_manifest.append((rel, len(text), digest))
        else:
            val_parts.append(text)
            val_chars += len(text)
            val_manifest.append((rel, len(text), digest))

    if not train_parts or not val_parts:
        raise SystemExit("prep_ru_v02: не набрались train/val книги")

    corpus = "\n\n".join(train_parts) + "\n\n===HELD_OUT_BOOKS===\n\n" + "\n\n".join(val_parts)
    corpus_path = out_dir / "corpus.txt"
    corpus_path.write_text(corpus, encoding="utf-8")

    def write_manifest(name: str, rows: list[tuple[str, int, str]]) -> None:
        (out_dir / name).write_text(
            "".join(f"{rel}\t{n}\t{digest}\n" for rel, n, digest in rows),
            encoding="utf-8",
        )

    write_manifest("train_books.tsv", train_manifest)
    write_manifest("val_books.tsv", val_manifest)

    # Маркер границы нужен только человеку; prep_arch_v2 режет по
    # символам, поэтому проверяем, что ~10% хвоста действительно лежат в val.
    marker = "\n\n===HELD_OUT_BOOKS===\n\n"
    val_start = corpus.index(marker) + len(marker)
    val_fraction_real = (len(corpus) - val_start) / len(corpus)
    if val_fraction_real < 0.105:
        raise SystemExit(
            f"prep_ru_v02: held-out books = {val_fraction_real:.4f} < 0.105, "
            "val-окна могут задеть train-книги; увеличьте --val-frac"
        )

    meta = {
        "source_archive": "tmp/Itar.rar",
        "source_dir": str(src.relative_to(ROOT)),
        "selection": "sha256(relative_path), без ручного отбора",
        "files_seen": len(files),
        "train_books": len(train_manifest),
        "val_books": len(val_manifest),
        "train_chars": sum(n for _, n, _ in train_manifest),
        "val_chars": sum(n for _, n, _ in val_manifest),
        "corpus_chars": len(corpus),
        "held_out_start_fraction": val_start / len(corpus),
        "held_out_fraction": val_fraction_real,
        "skipped_small": skipped_small,
        "skipped_non_russian": skipped_lang,
        "corpus_sha256": sha256_bytes(corpus.encode("utf-8")),
        "elapsed_s": round(time.time() - t0, 1),
    }
    (out_dir / "meta.json").write_text(
        json.dumps(meta, ensure_ascii=False, indent=2) + "\n", encoding="utf-8"
    )
    print("RU_V02 CORPUS " + json.dumps(meta, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
