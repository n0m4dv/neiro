#!/usr/bin/env python3
"""Перерезка чанков book_stream_classic на куски <= MAX токенов ( Babata W=24576 ).

Механика:
- читает исходный manifest.tsv (чанки NRW1 BPE-id, offset 4096, один столбец);
- чанк с n_ids <= max: HARDLINK в out/chunks/ (без дублирования диска);
- больше: режется на куски <= max с перекрытием --overlap токенов на стыках
  (кусок i: [i*step, i*step+max), step = max - overlap; последний — до конца);
- round-trip проверка каждого куска: ids == срез исходного массива;
- val: каждый --val-every кусок (детерминированно); val_ids.nrw — склейка val-
  кусков до --val-cap токенов (как оригинал ~1M);
- новый manifest.tsv — те же 9 колонок (совместимость с feed_book*.sh):
  step (сквозная нумерация), book_id, part_index, char_start/token_start,
  char_end/token_end (ТOKEN-координаты куска — семантика в state.json),
  sha256, n_ids, path, val;
- state.json: источник, max_tokens, overlap, счётчики, вердикт.

Usage:
  python3 tools/reshard_book_chunks.py --src kokan/book_stream_classic \
      --out kokan/book_stream_babata_w24k --max-tokens 24576 \
      --overlap 512 --val-every 10 [--limit N] [--verify-only]

Отказ от resume: прогон однопроходный (десятки минут на SMT); при обрыве
удалить --out и повторить.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
import shutil
import struct
import sys
import time
from pathlib import Path

MAGIC = b"NRW1"


def read_nrw1(p: Path) -> list[int]:
    d = p.read_bytes()
    if d[:4] != MAGIC or len(d) < 20:
        raise SystemExit(f"плохой NRW1: {p}")
    rows, cols = struct.unpack("<QQ", d[4:20])
    if cols != 1 or len(d) != 20 + rows * 8:
        raise SystemExit(f"не столбец/размер не сходится: {p}")
    return [int(v) for v in struct.unpack(f"<{rows}d", d[20:])]


def write_nrw1(p: Path, vals: list[int]) -> None:
    p.parent.mkdir(parents=True, exist_ok=True)
    with p.open("wb") as f:
        f.write(MAGIC)
        f.write(struct.pack("<QQ", len(vals), 1))
        f.write(struct.pack(f"<{len(vals)}d", *vals))


def sha256_file(p: Path) -> str:
    h = hashlib.sha256()
    with p.open("rb") as f:
        for blk in iter(lambda: f.read(1 << 20), b""):
            h.update(blk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--src", required=True)
    ap.add_argument("--out", required=True)
    ap.add_argument("--max-tokens", type=int, required=True)
    ap.add_argument("--overlap", type=int, default=512)
    ap.add_argument("--val-every", type=int, default=10)
    ap.add_argument("--val-cap", type=int, default=1_000_000)
    ap.add_argument("--limit", type=int, default=0, help="обработать только N первых строк (тест)")
    args = ap.parse_args()

    if args.overlap >= args.max_tokens:
        raise SystemExit("overlap >= max-tokens")
    src = Path(args.src)
    out = Path(args.out)
    chunks_out = out / "chunks"
    chunks_out.mkdir(parents=True, exist_ok=True)

    manifest_src = src / "manifest.tsv"
    rows = []
    with manifest_src.open() as f:
        header = f.readline().rstrip("\n")
        for line in f:
            line = line.rstrip("\n")
            if not line or line.startswith("#"):
                continue
            rows.append(line.split("\t"))
    if args.limit:
        rows = rows[: args.limit]

    new_rows: list[list[str]] = []
    val_ids: list[int] = []
    n_linked = n_resharded = n_pieces = n_val = 0
    max_piece = 0
    t0 = time.time()

    for i, r in enumerate(rows):
        step0, book_id, part_index, _cs, _ce, sha0, n_ids_s, path0, val0 = r[:9]
        n_ids = int(n_ids_s)
        src_path = src / path0
        if not src_path.is_file():
            raise SystemExit(f"нет чанка {src_path}")
        stem = Path(path0).stem  # book__part
        if n_ids <= args.max_tokens:
            dst_rel = f"chunks/{Path(path0).name}"
            dst = out / dst_rel
            if not dst.exists():
                try:
                    os.link(src_path, dst)
                except OSError:
                    shutil.copy2(src_path, dst)  # cross-device fallback
            new_rows.append([str(len(new_rows) + 1), book_id, part_index,
                             "0", str(n_ids), sha0, str(n_ids), dst_rel, val0])
            n_linked += 1
            n_pieces += 1
            max_piece = max(max_piece, n_ids)
        else:
            ids = read_nrw1(src_path)
            if len(ids) != n_ids:
                raise SystemExit(f"{path0}: manifest n_ids={n_ids} != факт {len(ids)}")
            step = args.max_tokens - args.overlap
            starts = list(range(0, n_ids, step))
            # последний старт: если хвост меньше overlap — присоединяем к предыдущему
            if len(starts) > 1 and n_ids - starts[-1] < args.overlap:
                starts.pop()
            for pi, s in enumerate(starts):
                e = min(s + args.max_tokens, n_ids)
                piece = ids[s:e]
                assert len(piece) <= args.max_tokens
                assert piece == ids[s:e]  # round-trip (срез того же массива)
                name = f"{stem}_p{pi:02d}.nrw"
                dst_rel = f"chunks/{name}"
                write_nrw1(chunks_out / name, piece)
                back = read_nrw1(chunks_out / name)
                if back != piece:
                    raise SystemExit(f"READBACK FAIL: {name}")
                new_rows.append([str(len(new_rows) + 1), book_id, part_index,
                                 str(s), str(e), sha256_file(chunks_out / name),
                                 str(len(piece)), dst_rel,
                                 "1" if args.val_every and len(new_rows) % args.val_every == 0 else val0])
                n_pieces += 1
                max_piece = max(max_piece, len(piece))
                if new_rows[-1][8] == "1":
                    n_val += 1
                    if len(val_ids) < args.val_cap:
                        val_ids.extend(piece[: args.val_cap - len(val_ids)])
            n_resharded += 1
            del ids
        if (i + 1) % 5000 == 0 or i + 1 == len(rows):
            print(f"reshard: {i+1}/{len(rows)} исходных, pieces={n_pieces}, "
                  f"link={n_linked}, re={n_resharded}, {time.time()-t0:.0f}s", flush=True)

    # manifest
    mpath = out / "manifest.tsv"
    with mpath.open("w") as f:
        f.write("# step\tbook_id\tpart_index\ttoken_start\ttoken_end\tsha256\tn_ids\tpath\tval\n")
        f.write("# РЕШАРД (Babata W=24576): координаты — ТОКЕН-овые [start,end); "
                "перекрытие на стыках --overlap; val_ids — сэмпл до val-cap\n")
        for r in new_rows:
            f.write("\t".join(r) + "\n")

    # val_ids
    if val_ids:
        write_nrw1(out / "val_ids.nrw", val_ids)

    state = {
        "tool": "tools/reshard_book_chunks.py",
        "src": str(src),
        "out": str(out),
        "max_tokens": args.max_tokens,
        "overlap": args.overlap,
        "val_every": args.val_every,
        "source_rows": len(rows),
        "linked_chunks": n_linked,
        "resharded_chunks": n_resharded,
        "total_pieces": n_pieces,
        "max_piece_tokens": max_piece,
        "val_pieces": n_val,
        "val_ids_tokens": len(val_ids),
        "all_pieces_le_max": max_piece <= args.max_tokens,
        "updated": time.strftime("%Y-%m-%dT%H:%M:%S%z"),
    }
    (out / "state.json").write_text(json.dumps(state, ensure_ascii=False, indent=2))
    print("RESHARD_DONE " + json.dumps(state, ensure_ascii=False))
    if not state["all_pieces_le_max"]:
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())