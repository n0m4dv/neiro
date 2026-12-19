#!/usr/bin/env python3
"""Поток полной классики (архив kokan/books/itar/_Utf8) для следующего прогона.

Отдельный каталог: НЕ трогает kokan/book_stream, который уже используется
линией neiromantik-1.5-book2. Куски режутся той же функцией split_chunks(),
что и обычный поток: секция/глава -> абзац -> предложение -> слово, перекрытие
тоже выравнивается по границе.

Две фазы, обе прерываемые:
  scan   — инвентаризация, дедупликация по sha256 книги, разметка кусков
           (char_start/char_end) без BPE. Быстрая, можно вести параллельно
           с обучением под nice 19 на SMT-ядрах.
  encode — BPE-кодирование кусков в NRW1 + val_ids.nrw. Тяжёлая, запускать
           отдельным контуром, когда P-пул свободен (или тоже nice 19).

Usage:
  python3 tools/prep_classic_stream.py scan --max-files 50
  python3 tools/prep_classic_stream.py encode --max-chunks 2000 --workers 6
  python3 tools/prep_classic_stream.py status
"""

from __future__ import annotations

import argparse
import hashlib
import json
import multiprocessing as mp
import re
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402
from prep_book_stream import (  # noqa: E402
    BPE_OFFSET, FIELDS, MANIFEST, STATE, load_manifest,
    normalize, split_chunks, write_nrw1_column,
)

DEFAULT_ARCHIVE = "kokan/books/itar/_Utf8"
DEFAULT_OUT = "kokan/book_stream_classic"
DEFAULT_MERGES = "kokan/ru_v02/ids/merges.txt"
EXCLUDE_RE = re.compile(r"эротик|секс|erotic", re.I)
SLUG_RE = re.compile(r"[^0-9A-Za-zА-Яа-яЁё_-]+")


def resolve(path: str) -> Path:
    p = Path(path)
    return p if p.is_absolute() else ROOT / p


def load_merges(path: Path) -> list[tuple[int, int]]:
    return [
        tuple(map(int, line.split()))
        for line in path.read_text(encoding="ascii").splitlines()
        if line.strip()
    ]


def book_files(archive: Path) -> list[Path]:
    files = sorted(
        p for p in archive.rglob("*.txt")
        if p.is_file() and not EXCLUDE_RE.search(str(p.relative_to(archive)))
    )
    return files


def save_manifest(out: Path, rows: list[dict[str, str]]) -> None:
    tmp = out / (MANIFEST + ".tmp")
    with tmp.open("w", encoding="utf-8") as f:
        f.write("# " + "\t".join(FIELDS) + "\n")
        for r in rows:
            f.write("\t".join(r[k] for k in FIELDS) + "\n")
    tmp.replace(out / MANIFEST)


def save_state(out: Path, state: dict) -> None:
    tmp = out / (STATE + ".tmp")
    tmp.write_text(json.dumps(state, ensure_ascii=False, indent=2), encoding="utf-8")
    tmp.replace(out / STATE)


def read_cursor(out: Path, name: str) -> int:
    p = out / name
    if not p.is_file():
        return 0
    v = p.read_text(encoding="ascii").strip()
    return int(v) if v.isdigit() else 0


def write_cursor(out: Path, name: str, value: int) -> None:
    (out / name).write_text(str(value), encoding="ascii")


def make_state(out: Path, rows: list[dict[str, str]], scanned: int,
               total_files: int, args) -> dict:
    return {
        "phase": "scan", "chunks": len(rows),
        "tokens": sum(int(r["n_ids"]) for r in rows if int(r["n_ids"]) > 0),
        "val_chunks": sum(1 for r in rows if r["val"] == "1"),
        "books": len({r["book_id"] for r in rows}),
        "source_files": total_files, "scanned": scanned,
        "archive": args.archive, "out_dir": args.out_dir,
        "part_chars": args.part_chars, "overlap_chars": args.overlap_chars,
        "val_every": args.val_every, "merges": args.merges,
        "boundary_rule": "section/chapter -> paragraph -> sentence -> word",
        "updated": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }


def do_scan(args, out: Path) -> int:
    archive = resolve(args.archive)
    if not archive.is_dir():
        raise SystemExit(f"CLASSIC STREAM FAIL: нет архива {archive}")
    out.mkdir(parents=True, exist_ok=True)
    rows = load_manifest(out)
    seen = {r["sha256"] for r in rows if r["sha256"]}
    files = book_files(archive)
    start = read_cursor(out, "scan.cursor")
    stop = len(files) if args.max_files <= 0 else min(len(files), start + args.max_files)
    added = 0
    for i in range(start, stop):
        path = files[i]
        try:
            text = normalize(path.read_text(encoding="utf-8", errors="ignore"))
        except OSError as e:
            print(f"CLASSIC STREAM SKIP {path}: {e}", file=sys.stderr)
            continue
        if len(text) < 100:
            continue
        book_digest = hashlib.sha256(text.encode("utf-8")).hexdigest()
        if book_digest in seen:
            continue
        seen.add(book_digest)
        stem = SLUG_RE.sub("_", path.stem)[:60] or "book"
        book_id = f"{stem}_{book_digest[:8]}"
        rel = path.relative_to(archive).as_posix()
        for idx, (s, e) in enumerate(split_chunks(text, args.part_chars,
                                                  args.overlap_chars)):
            piece = text[s:e]
            if not piece.strip():
                continue
            digest = hashlib.sha256(piece.encode("utf-8")).hexdigest()
            step = len(rows) + 1
            rows.append({
                "step": str(step), "book_id": book_id, "part_index": str(idx),
                "char_start": str(s), "char_end": str(e), "sha256": digest,
                "n_ids": "0", "path": rel,
                "val": "1" if args.val_every > 0 and step % args.val_every == 0 else "0",
            })
            added += 1
        if added and added % 5000 < 40:
            save_manifest(out, rows)
    save_manifest(out, rows)
    write_cursor(out, "scan.cursor", stop)
    save_state(out, make_state(out, rows, stop, len(files), args))
    print(json.dumps({"phase": "scan", "files_done": stop, "files_total": len(files),
                      "added_chunks": added, "chunks": len(rows)}, ensure_ascii=False))
    return 0


_WORKER: dict = {}


def _init_worker(archive: str, merges: str, out: str) -> None:
    _WORKER["archive"] = Path(archive)
    _WORKER["merges"] = load_merges(Path(merges))
    _WORKER["out"] = Path(out)
    _WORKER["cache"] = (None, "")


def _encode_task(task: tuple[int, str, int, int, str, int]) -> tuple[int, int, str]:
    i, src_rel, start, end, book_id, part_index = task
    src = _WORKER["archive"] / src_rel
    if _WORKER["cache"][0] != src:
        _WORKER["cache"] = (src, normalize(src.read_text(encoding="utf-8", errors="ignore")))
    piece = _WORKER["cache"][1][start:end]
    ids = encode_bpe(piece.encode("utf-8"), _WORKER["merges"])
    if not ids:
        return (i, -1, src_rel)
    rel = Path("chunks") / f"{book_id}__{part_index:06d}.nrw"
    write_nrw1_column(_WORKER["out"] / rel, [BPE_OFFSET + t for t in ids])
    return (i, len(ids), rel.as_posix())


def do_encode(args, out: Path) -> int:
    archive = resolve(args.archive)
    merges_path = resolve(args.merges)
    rows = load_manifest(out)
    if not rows:
        raise SystemExit("CLASSIC STREAM FAIL: сначала scan")
    (out / "chunks").mkdir(parents=True, exist_ok=True)
    start = read_cursor(out, "encode.cursor")
    stop = len(rows) if args.max_chunks <= 0 else min(len(rows), start + args.max_chunks)
    tasks = [
        (i, rows[i]["path"], int(rows[i]["char_start"]), int(rows[i]["char_end"]),
         rows[i]["book_id"], int(rows[i]["part_index"]))
        for i in range(start, stop) if int(rows[i]["n_ids"]) <= 0
    ]
    encoded = 0
    if args.workers > 1 and tasks:
        with mp.Pool(args.workers, initializer=_init_worker,
                     initargs=(str(archive), str(merges_path), str(out))) as pool:
            for i, count, rel in pool.imap_unordered(_encode_task, tasks, chunksize=4):
                row = rows[i]
                row["n_ids"] = str(count)
                row["path"] = rel
                if count > 0:
                    encoded += 1
                if encoded % 500 == 0:
                    save_manifest(out, rows)
    else:
        _init_worker(str(archive), str(merges_path), str(out))
        for task in tasks:
            i, count, rel = _encode_task(task)
            rows[i]["n_ids"] = str(count)
            rows[i]["path"] = rel
            if count > 0:
                encoded += 1
            if encoded % 500 == 0:
                save_manifest(out, rows)
    save_manifest(out, rows)
    write_cursor(out, "encode.cursor", stop)
    val_values: list[int] = []
    for row in rows:
        if row["val"] != "1" or int(row["n_ids"]) <= 0:
            continue
        f = out / row["path"]
        if not f.is_file():
            continue
        with f.open("rb") as fh:
            fh.seek(20)
            import array
            arr = array.array("d")
            arr.frombytes(fh.read())
        val_values.extend(int(v) for v in arr)
        if len(val_values) >= 1_000_000:
            break
    if val_values:
        write_nrw1_column(out / "val_ids.nrw", val_values)
    state = make_state(out, rows, read_cursor(out, "scan.cursor"),
                       len(book_files(archive)), args)
    state["phase"] = "ready" if all(int(r["n_ids"]) != 0 for r in rows) else "encode"
    state["skipped"] = sum(1 for r in rows if int(r["n_ids"]) < 0)
    save_state(out, state)
    print(json.dumps({"phase": state["phase"], "encoded_chunks": encoded,
                      "chunks": len(rows), "tokens": state["tokens"],
                      "val_tokens": len(val_values)}, ensure_ascii=False))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("phase", choices=("scan", "encode", "status"))
    ap.add_argument("--archive", default=DEFAULT_ARCHIVE)
    ap.add_argument("--out-dir", default=DEFAULT_OUT)
    ap.add_argument("--merges", default=DEFAULT_MERGES)
    ap.add_argument("--part-chars", type=int, default=65536)
    ap.add_argument("--overlap-chars", type=int, default=512)
    ap.add_argument("--val-every", type=int, default=10)
    ap.add_argument("--max-files", type=int, default=0)
    ap.add_argument("--max-chunks", type=int, default=0)
    ap.add_argument("--workers", type=int, default=1,
                    help="parallel BPE-кодировщики (только на свободных ядрах)")
    args = ap.parse_args()
    out = resolve(args.out_dir)
    if args.phase == "status":
        state = json.loads((out / STATE).read_text(encoding="utf-8")) \
            if (out / STATE).is_file() else {"phase": "absent"}
        state["scan_cursor"] = read_cursor(out, "scan.cursor")
        state["encode_cursor"] = read_cursor(out, "encode.cursor")
        print(json.dumps(state, ensure_ascii=False))
        return 0
    if args.phase == "scan":
        return do_scan(args, out)
    return do_encode(args, out)


if __name__ == "__main__":
    raise SystemExit(main())
