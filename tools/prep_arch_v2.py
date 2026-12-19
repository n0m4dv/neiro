#!/usr/bin/env python3
"""Подготовка данных для отдельной архитектурной ветки neiromantik v2.

Делает честный split и готовит всё, что нужно train_v2.nr/generate_v2.nr:

  1. непрерывный срез corpus[start:start+chars] (по умолчанию 2 млн символов
     из kokan/data.books.next.txt, start=200000 — не пересекается со срезом,
     на котором учился старый K=512);
  2. merges обучаются ТОЛЬКО на train-части среза (первые 90%);
  3. весь срез кодируется в BPE ID (байт 0..255, merge id 256+k);
  4. ID пишутся в NRW1 как n×1 со значениями BPE_OFFSET+id (4096+id);
  5. val — честный хвост 10% токенов: train_v2.nr отделяет последние 10%
     окон и не использует их ни в градиентах, ни в выборе best epoch.

Usage:
  python3 tools/prep_arch_v2.py [--chars 2000000] [--K 2048] [--start 200000]
"""

from __future__ import annotations

import argparse
import array
import json
import struct
import time
from pathlib import Path

from build_bpe_merges import build, encode_bpe, decode_bpe

ROOT = Path(__file__).resolve().parent.parent
BPE_OFFSET = 4096


def write_nrw1_column(path: Path, values: list[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    data = array.array("d", values)
    if data.itemsize != 8:
        raise SystemExit("prep_arch_v2: нужен f64 размером 8 байт")
    with path.open("wb") as f:
        f.write(b"NRW1")
        f.write(struct.pack("<QQ", len(values), 1))
        data.tofile(f)


def main() -> int:
    ap = argparse.ArgumentParser()
    ap.add_argument("--source", default="kokan/data.books.next.txt")
    ap.add_argument("--start", type=int, default=200000)
    ap.add_argument("--chars", type=int, default=2_000_000)
    ap.add_argument("--K", type=int, default=2048)
    ap.add_argument("--val-frac", type=float, default=0.1)
    ap.add_argument("--merges-chars", type=int, default=0,
                    help="сколько первых символов давать BPE-builder; 0 = первые "
                         "(1-val_frac) от среза. Для честного split по книгам "
                         "указывать длину train-части без held-out книг")
    ap.add_argument("--out-dir", default="kokan/arch_v2")
    ap.add_argument("--log-every", type=int, default=256)
    args = ap.parse_args()

    source = Path(args.source)
    if not source.is_absolute():
        source = ROOT / source
    out_dir = Path(args.out_dir)
    if not out_dir.is_absolute():
        out_dir = ROOT / out_dir
    out_dir.mkdir(parents=True, exist_ok=True)

    t0 = time.time()
    text = source.read_text(encoding="utf-8", errors="ignore")
    if args.start + args.chars > len(text):
        raise SystemExit(f"prep_arch_v2: corpus {len(text)} симв., "
                         f"нужно {args.start + args.chars}")
    chunk = text[args.start:args.start + args.chars]
    train_chars = int(args.chars * (1 - args.val_frac))
    merges_chars = args.merges_chars if args.merges_chars > 0 else train_chars
    train_bytes = chunk[:merges_chars].encode("utf-8")
    print(f"PREP source={source.name} slice=[{args.start}:"
          f"{args.start+args.chars}] chars={len(chunk)} "
          f"train_chars={train_chars} merges_chars={merges_chars} "
          f"train_bytes={len(train_bytes)}", flush=True)

    merges, _ = build(train_bytes, args.K, args.log_every)
    merges_path = out_dir / "merges.txt"
    merges_path.write_text("".join(f"{a} {b}\n" for a, b in merges),
                           encoding="ascii")

    all_bytes = chunk.encode("utf-8")
    ids = encode_bpe(all_bytes, merges)
    decoded = decode_bpe(ids, merges)
    if decoded != all_bytes:
        raise SystemExit("prep_arch_v2: BPE roundtrip не сошёлся")
    values = [BPE_OFFSET + tid for tid in ids]
    ids_path = out_dir / "ids.nrw"
    write_nrw1_column(ids_path, values)

    corpus_path = out_dir / "corpus.txt"
    corpus_path.write_text(chunk, encoding="utf-8")

    # Наивная проверка splitting: последние 10% окон начинаются после
    # train_wins*T; здесь просто фиксируем границу в символах для отчёта.
    meta = {
        "source": str(source.relative_to(ROOT)),
        "start": args.start,
        "chars": len(chunk),
        "train_chars": train_chars,
        "val_chars": len(chunk) - train_chars,
        "train_bytes_for_merges": len(train_bytes),
        "merges_chars": merges_chars,
        "K": len(merges),
        "V": 256 + len(merges),
        "bpe_offset": BPE_OFFSET,
        "tokens": len(ids),
        "bytes_per_token": len(all_bytes) / len(ids),
        "roundtrip": True,
        "ids": str(ids_path.relative_to(ROOT)),
        "merges": str(merges_path.relative_to(ROOT)),
        "corpus": str(corpus_path.relative_to(ROOT)),
        "elapsed_s": round(time.time() - t0, 1),
    }
    (out_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False,
                                                  indent=2) + "\n",
                                       encoding="utf-8")
    print("PREP done " + json.dumps(meta, ensure_ascii=False), flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
