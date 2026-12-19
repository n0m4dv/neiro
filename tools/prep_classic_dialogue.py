#!/usr/bin/env python3
"""Диалоговый поток из классики: «ребёнок слушает разговоры».

Вырезает реплики из художественных текстов (строки с тире/кавычками),
склеивает последовательные реплики в короткие диалоговые блоки,
дедуплицирует по sha256 и кодирует в BPE-ID. Отдельный артефакт:
    kokan/classic_dialogue/blocks.txt
    kokan/classic_dialogue/ids.nrw
    kokan/classic_dialogue/meta.json

Не трогает kokan/book_stream и kokan/book_stream_classic. Фазы прерываемые:
    python3 tools/prep_classic_dialogue.py extract --max-files 500
    python3 tools/prep_classic_dialogue.py encode --workers 6
    python3 tools/prep_classic_dialogue.py status
"""

from __future__ import annotations

import argparse
import hashlib
import json
import multiprocessing as mp
import re
import shutil
import struct
import sys
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(Path(__file__).resolve().parent))
from build_bpe_merges import encode_bpe  # noqa: E402
from prep_book_stream import BPE_OFFSET, normalize  # noqa: E402
from prep_classic_stream import (  # noqa: E402
    DEFAULT_ARCHIVE, EXCLUDE_RE, book_files, load_merges, resolve,
)

# Только явные реплики: тире перед репликой или кавычки. Обычные вопросы/восклицания
# в прозе НЕ считаем диалогом — иначе поток превращается в обычный LM-корпус.
DIALOGUE_RE = re.compile(
    r"^\s*(?:[—–]\s+\S|[«“\"][^\n]{1,300}[»”\"]\s*$)"
)
MIN_LINE = 12
MAX_LINE = 600
MAX_BLOCK_CHARS = 1200
MAX_BLOCK_LINES = 6

_WORKER: dict = {}


def _init_worker(merges_path: str) -> None:
    _WORKER["merges"] = load_merges(Path(merges_path))


def _encode_block(block: str) -> list[int]:
    return encode_bpe(block.encode("utf-8"), _WORKER["merges"])


def _encode_task(task: tuple[int, str]) -> tuple[int, list[int]]:
    i, block = task
    return (i, _encode_block(block))


def dialogue_blocks(text: str) -> list[str]:
    lines = [ln.strip() for ln in text.splitlines()]
    out: list[str] = []
    cur: list[str] = []
    size = 0
    for line in lines:
        if not (MIN_LINE <= len(line) <= MAX_LINE) or not DIALOGUE_RE.match(line):
            if cur:
                out.append("\n".join(cur))
                cur, size = [], 0
            continue
        add = len(line) + 1
        if cur and (size + add > MAX_BLOCK_CHARS or len(cur) >= MAX_BLOCK_LINES):
            out.append("\n".join(cur))
            cur, size = [], 0
        cur.append(line)
        size += add
    if cur:
        out.append("\n".join(cur))
    return out


def read_meta(path: Path) -> dict:
    if path.is_file():
        return json.loads(path.read_text(encoding="utf-8"))
    return {"phase": "absent", "blocks": 0}


def save_meta(path: Path, meta: dict) -> None:
    tmp = path.with_suffix(".json.tmp")
    tmp.write_text(json.dumps(meta, ensure_ascii=False), encoding="utf-8")
    tmp.replace(path)


def do_extract(args, out: Path) -> int:
    archive = resolve(args.archive)
    if not archive.is_dir():
        raise SystemExit(f"CLASSIC DIALOGUE FAIL: нет архива {archive}")
    out.mkdir(parents=True, exist_ok=True)
    meta = read_meta(out / "meta.json")
    seen_path = out / "seen.txt"
    seen = set(seen_path.read_text(encoding="ascii").split()) if seen_path.is_file() else set()
    files = [p for p in book_files(archive)
             if not EXCLUDE_RE.search(str(p.relative_to(archive)))]
    start = int(meta.get("cursor", 0))
    stop = len(files) if args.max_files <= 0 else min(len(files), start + args.max_files)
    added = 0
    reached_cap = False
    with (out / "blocks.txt").open("a", encoding="utf-8") as fh, \
            seen_path.open("a", encoding="ascii") as sh:
        for i in range(start, stop):
            path = files[i]
            try:
                text = normalize(path.read_text(encoding="utf-8", errors="ignore"))
            except OSError:
                continue
            for block in dialogue_blocks(text):
                digest = hashlib.sha256(block.encode("utf-8")).hexdigest()
                if digest in seen:
                    continue
                seen.add(digest)
                fh.write(block.replace("\n", " ⏎ ") + "\n")
                sh.write(digest + "\n")
                added += 1
                if meta.get("blocks", 0) + added >= args.max_blocks_total:
                    reached_cap = True
                    break
            if reached_cap:
                break
    if reached_cap:
        stop = i + 1
    meta.update({
        "phase": "extract", "cursor": stop, "files_total": len(files),
        "blocks": meta.get("blocks", 0) + added,
        "archive": args.archive,
        "updated": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    })
    save_meta(out / "meta.json", meta)
    print(json.dumps({"phase": "extract", "files_done": stop,
                      "files_total": len(files), "added_blocks": added,
                      "blocks": meta["blocks"]}, ensure_ascii=False))
    return 0


def do_encode(args, out: Path) -> int:
    meta = read_meta(out / "meta.json")
    blocks_path = out / "blocks.txt"
    if not blocks_path.is_file():
        raise SystemExit("CLASSIC DIALOGUE FAIL: сначала extract")
    blocks = [ln.strip() for ln in blocks_path.read_text(encoding="utf-8").splitlines()
              if ln.strip()]
    start = int(meta.get("encode_cursor", 0))
    stop = len(blocks) if args.max_blocks <= 0 else min(len(blocks), start + args.max_blocks)
    part = out / "chunks"
    part.mkdir(parents=True, exist_ok=True)
    tmp = out / "ids.bin.tmp"
    merges = resolve(args.merges)
    tasks = [(i, blocks[i].replace(" ⏎ ", "\n")) for i in range(start, stop)]
    total_ids = int(meta.get("tokens", 0))
    done = 0
    if args.workers > 1 and tasks:
        with mp.Pool(args.workers, initializer=_init_worker, initargs=(str(merges),)) as pool:
            for i, ids in pool.imap(_encode_task, tasks, chunksize=8):
                with open(tmp, "ab") as fh:
                    fh.write(b"".join(struct.pack("<q", BPE_OFFSET + t) for t in ids))
                total_ids += len(ids)
                done += 1
    else:
        _init_worker(str(merges))
        for i, block in tasks:
            ids = _encode_block(block)
            with open(tmp, "ab") as fh:
                fh.write(b"".join(struct.pack("<q", BPE_OFFSET + t) for t in ids))
            total_ids += len(ids)
            done += 1
    # NRW1: заголовок NRW1 + rows/cols + поток int64
    final = out / "ids.nrw"
    with final.open("wb") as fh:
        fh.write(b"NRW1")
        fh.write(struct.pack("<QQ", total_ids, 1))
        with open(tmp, "rb") as src:
            shutil.copyfileobj(src, fh, length=1 << 22)
    meta.update({
        "phase": "ready" if stop >= len(blocks) else "encode",
        "encode_cursor": stop, "tokens": total_ids, "blocks_encoded": done,
        "updated": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    })
    save_meta(out / "meta.json", meta)
    print(json.dumps({"phase": meta["phase"], "blocks_encoded": done,
                      "blocks": len(blocks), "tokens": total_ids}, ensure_ascii=False))
    return 0


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("phase", choices=("extract", "encode", "status"))
    ap.add_argument("--archive", default=DEFAULT_ARCHIVE)
    ap.add_argument("--out-dir", default="kokan/classic_dialogue")
    ap.add_argument("--merges", default="kokan/ru_v02/ids/merges.txt")
    ap.add_argument("--max-files", type=int, default=0)
    ap.add_argument("--max-blocks", type=int, default=0)
    ap.add_argument("--max-blocks-total", type=int, default=2_000_000)
    ap.add_argument("--workers", type=int, default=1)
    args = ap.parse_args()
    out = resolve(args.out_dir)
    if args.phase == "status":
        meta = read_meta(out / "meta.json")
        meta["seen_count"] = len(meta.get("seen", []))
        meta.pop("seen", None)
        print(json.dumps(meta, ensure_ascii=False))
        return 0
    if args.phase == "extract":
        return do_extract(args, out)
    return do_encode(args, out)


if __name__ == "__main__":
    raise SystemExit(main())
