#!/usr/bin/env python3
"""Собрать консервативное PD-подмножество из архива Itar.

Отбор идёт по явному списку авторов (`tools/pd_authors_ru.tsv`): только
русскоязычные оригинальные произведения, без переводов, эротики и авторов
с неясным сроком (репрессированные/реабилитированные, 1952-1955).

Скрипт:
  * читает `<archive>/<жанр>/<автор>/<книга>.txt`;
  * нормализует переводы строк, убирает NUL и хвостовые пробелы;
  * отбрасывает пустые/битые/не-кириллические файлы, сборники чужих
    воспоминаний/биографий, тексты «об авторе», переводческие работы и
    произведения на других языках (по названию);
  * дедуплицирует по содержимому без учёта пробелов, а затем выбрасывает
    фрагменты, целиком входящие в более полный файл того же автора и названия
    (например, отдельные тома внутри «Том 1-12»);
  * копирует отобранные книги в `kokan/books_pd/` (структура сохраняется);
  * собирает `kokan/data.books.pd.txt` и `manifest.json` + `index.tsv`.

Корпус по умолчанию пишется без служебных заголовков — как обычный текст,
чтобы не подмешивать в язык метку «===== автор — книга =====». Для отладки
есть `--headers`.

Запуск:
    python3 tools/pd_subset.py --dry-run
    python3 tools/pd_subset.py --shuffle 20261118
    python3 tools/pd_subset.py --shuffle 20261118 --force
"""

from __future__ import annotations

import argparse
import hashlib
import json
import os
import random
import re
import shutil
import sys
import time
import unicodedata
from collections import Counter
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_ARCHIVE = ROOT / "kokan/books/itar"
DEFAULT_AUTHORS = ROOT / "tools/pd_authors_ru.tsv"
DEFAULT_OUT = ROOT / "kokan/books_pd"
DEFAULT_CORPUS = ROOT / "kokan/data.books.pd.txt"

# Сборники чужих мемуаров/биографий: сам литературный текст может быть PD,
# но составительская работа и предисловия — нет. Для чистого PD-корпуса
# такие файлы не берём.
COMPILATION_RE = re.compile(
    r"(?:"
    r"в\s+воспоминаниях\s+современников"
    r"|сборник\s+воспоминаний"
    r"|основные\s+даты\s+жизни"
    r"|краткая\s+хроника\s+жизни"
    r"|^биограф"                       # «Биография ...», «Биограф[ия]»
    r"|\s-\sбиография\s*$"             # «Константин Бальмонт - Биография»
    r")",
    re.IGNORECASE,
)

# Тексты не на русском языке (переводы произведений на белорусский/др.)
# и справочные тексты об авторе — не оригинальные произведения автора.
OTHER_LANGUAGE_RE = re.compile(r"\(на\s+[\w\s\-]+языке\)", re.IGNORECASE)
ABOUT_AUTHOR_RE = re.compile(
    r"(?:^|\s-\s)об\s+авторе\b|об\s+авторе\s*$", re.IGNORECASE
)
# Переводческие работы (автор переводит чужие тексты), а не оригиналы.
TRANSLATION_RE = re.compile(
    r"\bперевод(?:ы|ов|а|е|у|ом|ах|ам|ами)?\b", re.IGNORECASE
)


def is_compilation(title: str) -> bool:
    return bool(COMPILATION_RE.search(title.strip()))


def title_skip_reason(title: str) -> str | None:
    """Причина пропуска по названию, или None если файл допустим."""
    t = title.strip()
    if OTHER_LANGUAGE_RE.search(t):
        return "other_language"
    if ABOUT_AUTHOR_RE.search(t):
        return "about_author"
    if TRANSLATION_RE.search(t):
        return "translation"
    return None


def rel(path: Path) -> str:
    try:
        return str(path.resolve().relative_to(ROOT))
    except ValueError:
        return str(path)


def as_path(path_str: str) -> Path:
    """Путь из manifest/index: относительный считается от корня репозитория."""
    p = Path(path_str)
    return p if p.is_absolute() else ROOT / p


def read_authors(path: Path) -> dict[str, dict]:
    authors: dict[str, dict] = {}
    for lineno, raw in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        parts = line.split("\t")
        if len(parts) < 2:
            raise SystemExit(f"pd_subset: {path}:{lineno}: нужен формат author<TAB>death")
        name = unicodedata.normalize("NFC", parts[0].strip())
        death = parts[1].strip()
        note = parts[2].strip() if len(parts) > 2 else ""
        if not name:
            raise SystemExit(f"pd_subset: {path}:{lineno}: пустой автор")
        if name in authors:
            raise SystemExit(f"pd_subset: {path}:{lineno}: дубль автора {name!r}")
        authors[name] = {"death": death, "note": note}
    if not authors:
        raise SystemExit(f"pd_subset: {path}: пустой список авторов")
    return authors


def decode_text(raw: bytes) -> tuple[str, str] | None:
    """Вернуть (text, encoding) или None, если файл не декодируется."""
    if raw.startswith(b"\xff\xfe") or raw.startswith(b"\xfe\xff"):
        try:
            return raw.decode("utf-16"), "utf-16"
        except UnicodeDecodeError:
            return None
    try:
        return raw.decode("utf-8-sig"), "utf-8"
    except UnicodeDecodeError:
        pass
    try:
        return raw.decode("cp1251"), "cp1251"
    except UnicodeDecodeError:
        return None


def normalize_text(text: str) -> str:
    text = text.replace("\r\n", "\n").replace("\r", "\n").replace("\x00", "")
    text = re.sub(r"[ \t]+\n", "\n", text)
    text = re.sub(r"\n{4,}", "\n\n\n", text)
    return text.strip("\n") + "\n"


def cyrillic_ratio(text: str) -> float:
    letters = [c for c in text if c.isalpha()]
    if not letters:
        return 0.0
    cyr = sum(1 for c in letters if "\u0400" <= c <= "\u04ff")
    return cyr / len(letters)


def sha256_text(text: str) -> str:
    return hashlib.sha256(text.encode("utf-8")).hexdigest()


def flat_text(text: str) -> str:
    """Текст без различий в переводах строк/отступах — для дедупликации."""
    return re.sub(r"\s+", " ", text).strip()


def content_key(text: str) -> str:
    return hashlib.sha256(flat_text(text).encode("utf-8")).hexdigest()


def mostly_contained(small: str, big: str) -> bool:
    """Похоже ли, что `small` — фрагмент `big` (с точностью до вёрстки).

    Сравнивать целиком бесполезно: полные собрания часто отличаются
    оглавлением, HTML-мнемониками и разбивкой. Берём равномерные куски
    по 200 символов; если почти все они находятся в большом тексте,
    считаем короткий файл фрагментом.
    """
    if len(small) > len(big):
        return False
    n = 200
    if len(small) < n * 3:
        return small in big
    samples = 40
    step = max(n, len(small) // samples)
    starts = list(range(0, len(small) - n + 1, step))[:samples]
    if not starts:
        return small in big
    hits = sum(1 for s in starts if small[s:s + n] in big)
    return hits >= max(2, int(len(starts) * 0.85))


def title_key(title: str) -> str:
    """Ключ для поиска фрагментов одного произведения.

    Убирает уточнения в скобках и хвосты «Том 1», «часть 2», чтобы
    «Война и мир (Том 1, часть 1)» и «Война и мир (Том 1, часть 2)»
    попали в одну группу. Внутри группы остаются только не вложенные
    друг в друга тексты.
    """
    t = title.lower().replace("ё", "е")
    t = re.sub(r"\([^)]*\)", " ", t)
    t = re.sub(r"\b(?:том|тома|томов|часть|части|книга|книги|книг)\b.*$", " ", t)
    t = re.sub(r"[^0-9a-zа-я]+", " ", t).strip()
    return t


def safe_name(name: str) -> str:
    name = name.replace("/", "_").replace("\\", "_").strip()
    if name in ("", ".", ".."):
        return "_"
    return name


def main() -> int:
    ap = argparse.ArgumentParser(description="PD-подмножество Itar для neiromantik")
    ap.add_argument("--archive", type=Path, default=DEFAULT_ARCHIVE)
    ap.add_argument("--authors", type=Path, default=DEFAULT_AUTHORS)
    ap.add_argument("--out", type=Path, default=DEFAULT_OUT)
    ap.add_argument("--corpus", type=Path, default=DEFAULT_CORPUS)
    ap.add_argument("--manifest", type=Path, default=None)
    ap.add_argument("--index", type=Path, default=None)
    ap.add_argument("--shuffle", type=int, default=0, metavar="SEED",
                    help="перемешать книги перед сборкой корпуса (0 = по авторам)")
    ap.add_argument("--min-chars", type=int, default=200)
    ap.add_argument("--min-cyrillic", type=float, default=0.20)
    ap.add_argument("--limit", type=int, default=0, help="ограничить число книг (для проверки)")
    ap.add_argument("--exclude-category", action="append", default=[],
                    help="жанр, который не брать (можно несколько раз)")
    ap.add_argument("--no-copy", action="store_true", help="не копировать книги, только корпус")
    ap.add_argument("--no-corpus", action="store_true", help="не собирать корпус")
    ap.add_argument("--keep-compilations", action="store_true",
                    help="не отбрасывать сборники воспоминаний/биографий")
    ap.add_argument("--keep-translations", action="store_true",
                    help="не отбрасывать переводы/тексты на других языках/об авторе")
    ap.add_argument("--no-dedupe-contain", action="store_true",
                    help="не искать фрагменты, вложенные в более полный текст")
    ap.add_argument("--headers", action="store_true",
                    help="добавить в корпус заголовки «===== автор — книга =====»")
    ap.add_argument("--force", action="store_true", help="перезаписать корпус/выход")
    ap.add_argument("--dry-run", action="store_true")
    args = ap.parse_args()

    archive = args.archive.resolve()
    authors_path = args.authors.resolve()
    out = args.out.resolve()
    corpus = args.corpus.resolve()
    manifest_path = (args.manifest or (out / "manifest.json")).resolve()
    index_path = (args.index or (out / "index.tsv")).resolve()

    if not archive.is_dir():
        raise SystemExit(f"pd_subset: нет каталога архива {archive}")
    if not authors_path.is_file():
        raise SystemExit(f"pd_subset: нет списка авторов {authors_path}")

    authors = read_authors(authors_path)
    excluded = set(args.exclude_category) | {"Эротика и секс"}

    if not args.dry_run:
        if corpus.exists() and not args.force:
            raise SystemExit(f"pd_subset: {corpus} уже есть (--force для перезаписи)")
        if out.exists() and any(out.iterdir()) and not args.force:
            raise SystemExit(f"pd_subset: {out} не пуст (--force для дополнения/перезаписи)")
        if args.force and not args.no_copy and out.exists():
            # при повторной сборке убираем старые копии, иначе в books_pd
            # останутся книги, выпавшие из нового отбора
            if out == ROOT or out == archive or ROOT not in out.parents or out.is_symlink():
                raise SystemExit(f"pd_subset: отказываюсь чистить подозрительный путь {out}")
            shutil.rmtree(out)
        out.mkdir(parents=True, exist_ok=True)

    skipped: Counter[str] = Counter()
    skip_examples: dict[str, list[str]] = {}
    duplicates: list[dict] = []
    seen: dict[str, str] = {}
    selected: list[dict] = []
    found_authors: set[str] = set()
    missing_authors: list[str] = []

    def skip(reason: str, path: Path) -> None:
        skipped[reason] += 1
        examples = skip_examples.setdefault(reason, [])
        if len(examples) < 8:
            examples.append(rel(path))

    for cat in sorted(p for p in archive.iterdir() if p.is_dir()):
        if cat.name in excluded:
            continue
        for apath in sorted(p for p in cat.iterdir() if p.is_dir()):
            author = unicodedata.normalize("NFC", apath.name)
            if author not in authors:
                continue
            found_authors.add(author)
            for src in sorted(apath.iterdir()):
                if not src.is_file() or src.suffix.lower() != ".txt":
                    continue
                try:
                    raw = src.read_bytes()
                except OSError as e:
                    skip(f"read: {e.__class__.__name__}", src)
                    continue
                decoded = decode_text(raw)
                if decoded is None:
                    skip("encoding", src)
                    continue
                text, encoding = decoded
                text = normalize_text(text)
                if len(text) < args.min_chars:
                    skip("too_short", src)
                    continue
                if "\ufffd" in text:
                    skip("replacement_char", src)
                    continue
                cr = cyrillic_ratio(text)
                if cr < args.min_cyrillic:
                    skip(f"cyrillic<{args.min_cyrillic:g}", src)
                    continue
                title = src.stem
                if not args.keep_compilations and is_compilation(title):
                    skip("compilation", src)
                    continue
                reason = title_skip_reason(title)
                if reason and not args.keep_translations:
                    skip(reason, src)
                    continue
                digest = sha256_text(text)
                ckey = content_key(text)
                if ckey in seen:
                    duplicates.append({"keep": seen[ckey], "drop": rel(src),
                                       "reason": "same_content"})
                    skip("duplicate", src)
                    continue
                seen[ckey] = rel(src)
                dest = out / cat.name / safe_name(apath.name) / safe_name(src.name)
                selected.append({
                    "category": cat.name,
                    "author": author,
                    "title": title,
                    "file": src.name,
                    "source": rel(src),
                    "dest": rel(dest),
                    "death": authors[author]["death"],
                    "note": authors[author]["note"],
                    "encoding": encoding,
                    "chars": len(text),
                    "bytes": len(text.encode("utf-8")),
                    "sha256": digest,
                    "text": text,
                    "limit": 0,
                })
                if 0 < args.limit <= len(selected):
                    break
            if 0 < args.limit <= len(selected):
                break
        if 0 < args.limit <= len(selected):
            break

    missing_authors = sorted(set(authors) - found_authors)
    if not selected:
        print("pd_subset: ничего не отобрано", file=sys.stderr)
        return 2

    # Фрагменты и отдельные тома, целиком входящие в более полный файл
    # (например, «История ... (Том 1)» внутри «... (Том 1-12)»), выбрасываем:
    # иначе корпус раздувается, а валовая выборка частично дублирует обучение.
    if not args.no_dedupe_contain and len(selected) > 1:
        groups: dict[tuple[str, str], list[dict]] = {}
        for b in selected:
            groups.setdefault((b["author"], title_key(b["title"])), []).append(b)
        kept: list[dict] = []
        for books in groups.values():
            if len(books) == 1:
                kept.append(books[0])
                continue
            books.sort(key=lambda b: (-b["chars"], b["source"]))
            flats = [flat_text(b["text"]) for b in books]
            alive = [True] * len(books)
            for i in range(1, len(books)):
                small = flats[i]
                for j in range(i):
                    if alive[j] and mostly_contained(small, flats[j]):
                        alive[i] = False
                        duplicates.append({
                            "keep": books[j]["source"],
                            "drop": books[i]["source"],
                            "reason": "contained",
                        })
                        skipped["duplicate_contained"] += 1
                        break
            kept.extend(b for b, a in zip(books, alive) if a)
        selected = kept

    if args.shuffle:
        random.Random(args.shuffle).shuffle(selected)
    else:
        selected.sort(key=lambda b: (b["author"], b["title"], b["category"]))

    # Копируем только после дедупликации, иначе в books_pd останутся
    # файлы, выброшенные как вложенные фрагменты.
    if not args.dry_run and not args.no_copy:
        for b in selected:
            src = as_path(b["source"])
            dest = as_path(b["dest"])
            dest.parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(src, dest)

    corpus_chars = 0
    corpus_bytes = 0
    corpus_sha = hashlib.sha256()
    if not args.no_corpus and not args.dry_run:
        corpus.parent.mkdir(parents=True, exist_ok=True)
        tmp = corpus.with_suffix(corpus.suffix + ".tmp")
        with tmp.open("w", encoding="utf-8", newline="\n") as f:
            for b in selected:
                if args.headers:
                    block = f"===== {b['author']} — {b['title']} =====\n\n" + b["text"] + "\n"
                else:
                    block = b["text"].rstrip("\n") + "\n\n"
                f.write(block)
                data = block.encode("utf-8")
                corpus_sha.update(data)
                corpus_bytes += len(data)
                corpus_chars += len(block)
        os.replace(tmp, corpus)

    per_author: dict[str, dict] = {}
    for b in selected:
        a = per_author.setdefault(b["author"], {
            "death": b["death"], "note": b["note"],
            "books": 0, "chars": 0, "bytes": 0,
        })
        a["books"] += 1
        a["chars"] += b["chars"]
        a["bytes"] += b["bytes"]

    if not args.dry_run:
        index_path.parent.mkdir(parents=True, exist_ok=True)
        with index_path.open("w", encoding="utf-8", newline="\n") as f:
            f.write("category\tauthor\tfile\tchars\tbytes\tsha256\tsource\tdest\n")
            for b in selected:
                f.write("\t".join(str(b[k]) for k in
                                  ("category", "author", "file", "chars", "bytes",
                                   "sha256", "source", "dest")) + "\n")

        manifest = {
            "generated": time.strftime("%Y-%m-%d %H:%M UTC", time.gmtime()),
            "tool": "tools/pd_subset.py",
            "archive": rel(archive),
            "authors_file": rel(authors_path),
            "out": rel(out),
            "corpus": rel(corpus) if not args.no_corpus else None,
            "index": rel(index_path),
            "criteria": {
                "selection": "explicit author allowlist, Russian-language originals only",
                "death_cutoff": "<= 1950; Platonov (1951) included with +4 years (PD since 2026)",
                "excluded_categories": sorted(excluded),
                "min_chars": args.min_chars,
                "min_cyrillic": args.min_cyrillic,
                "dedupe": "sha256 of whitespace-normalized text, then drop contained fragments",
                "dedupe_contain": not args.no_dedupe_contain,
                "drop_compilations": not args.keep_compilations,
                "drop_translations_and_about": not args.keep_translations,
                "headers": bool(args.headers),
                "shuffle_seed": args.shuffle,
                "legal_note": "not legal advice; no translations, no repressed/rehabilitated with uncertain term, "
                              "compilations of memoirs/biographies and texts about authors excluded",
            },
            "totals": {
                "authors": len(per_author),
                "books": len(selected),
                "chars": sum(b["chars"] for b in selected),
                "bytes": sum(b["bytes"] for b in selected),
                "corpus_chars": corpus_chars,
                "corpus_bytes": corpus_bytes,
                "corpus_sha256": corpus_sha.hexdigest() if corpus_bytes else None,
                "duplicates": len(duplicates),
                "skipped": sum(skipped.values()),
            },
            "authors": dict(sorted(per_author.items())),
            "skipped": dict(sorted(skipped.items())),
            "skip_examples": skip_examples,
            "duplicates": duplicates[:50],
            "missing_authors": missing_authors,
        }
        manifest_path.parent.mkdir(parents=True, exist_ok=True)
        manifest_path.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n",
                                 encoding="utf-8")

    print(f"pd_subset: authors={len(per_author)} books={len(selected)} "
          f"chars={sum(b['chars'] for b in selected)} bytes={sum(b['bytes'] for b in selected)} "
          f"dups={len(duplicates)} skipped={sum(skipped.values())}")
    if corpus_bytes:
        print(f"pd_subset: corpus={rel(corpus)} chars={corpus_chars} bytes={corpus_bytes} "
              f"sha256={corpus_sha.hexdigest()[:16]}…")
    if missing_authors:
        print(f"pd_subset: нет в архиве ({len(missing_authors)}): "
              + ", ".join(missing_authors[:8]) + ("…" if len(missing_authors) > 8 else ""))
    if args.dry_run:
        print("pd_subset: dry-run, файлы не изменялись")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
