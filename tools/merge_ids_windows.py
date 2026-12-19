#!/usr/bin/env python3
"""Склеить два NRW1-набора окон в один чередующийся набор (фаза 107, J1).

Механика трейнера train_v4*.nr: плоский ids-файл режется на ОКНА по W
(nwin = floor(ntext / W)), без перемешивания. Чтобы в одном прогону модель
видела и core-задачи (короткие выровненные пары), и longctx-curriculum
(длинные окна «игла+filler+cue»), каждый сэмпл должен быть РОВНО W строк:

  - longctx-окна уже выровнены (W из meta.json набора);
  - task-окна короче (обычно 128) — добираются PAD до W (хвост PAD —
    родной формат curriculum: окна и так заканчиваются «<answer>\\n<PAD>»);
  - окна строго чередуются (long, task, long, task, ...) — без дрейфа
    в одну сторону между чекпоинтами; порядок детерминирован.

Значения в NRW1-столбцах хранятся УЖЕ со смещением BPE_OFFSET (4096);
PAD-дополнение = BPE_OFFSET + PAD_ID (6397). Проверка: min значения >= 4096.

Usage:
  python3 tools/merge_ids_windows.py \
      --long kokan/ru_v02/longctx_gen2048_v1/ids.nrw \
      --task kokan/ru_v02/tasks_gates_all/ids.nrw \
      --task-w 128 \
      --out-dir kokan/ru_v02/unified_j1_v1 \
      --val-copy kokan/ru_v02/longctx_gen2048_v1/ids_val.nrw
"""

from __future__ import annotations

import argparse
import json
import struct
import sys
from pathlib import Path

BPE_OFFSET = 4096
PAD_ID = 2301
MAGIC = b"NRW1"


def read_nrw1_column(path: Path) -> list[int]:
    d = path.read_bytes()
    if d[:4] != MAGIC or len(d) < 20:
        raise SystemExit(f"merge: плохой NRW1: {path}")
    rows, cols = struct.unpack("<QQ", d[4:20])
    if cols != 1:
        raise SystemExit(f"merge: ожидается столбец, {path}: cols={cols}")
    if len(d) != 20 + rows * 8:
        raise SystemExit(f"merge: размер не сходится: {path}")
    return [int(v) for v in struct.unpack(f"<{rows}d", d[20:])]


def write_nrw1_column(path: Path, values: list[int]) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("wb") as f:
        f.write(MAGIC)
        f.write(struct.pack("<QQ", len(values), 1))
        f.write(struct.pack(f"<{len(values)}d", *values))


def main() -> None:
    ap = argparse.ArgumentParser()
    ap.add_argument("--long", required=True, help="longctx ids.nrw (окна уже W)")
    ap.add_argument("--long-w", type=int, default=0,
                    help="W longctx-окон (0 = взять из meta.json рядом)")
    ap.add_argument("--task", required=True, help="task ids.nrw (короткие окна)")
    ap.add_argument("--task-w", type=int, required=True, help="W task-окон")
    ap.add_argument("--out-dir", required=True)
    ap.add_argument("--val-copy", default="",
                    help="ids_val.nrw для просто копирования (без изменений)")
    ap.add_argument("--seed-note", default="строгое чередование long/task")
    ap.add_argument("--interleave-mode", choices=["strict", "even"],
                    default="strict",
                    help="strict: попарно long/task, лишние хвостом; "
                         "even: long-окна равномерно размазаны по эпохе "
                         "(для task-heavy наборов — нет длинного task-хвоста)")
    args = ap.parse_args()

    long_w = args.long_w
    if long_w == 0:
        meta_p = Path(args.long).parent / "meta.json"
        if meta_p.exists():
            long_w = int(json.loads(meta_p.read_text())["W"])
    if long_w == 0:
        raise SystemExit("merge: укажи --long-w или meta.json рядом с --long")

    long_ids = read_nrw1_column(Path(args.long))
    task_ids = read_nrw1_column(Path(args.task))

    if len(long_ids) % long_w:
        raise SystemExit(f"merge: --long не кратен W={long_w}: {len(long_ids)}")
    if len(task_ids) % args.task_w:
        raise SystemExit(f"merge: --task не кратен W={args.task_w}: {len(task_ids)}")

    for name, vals in (("long", long_ids), ("task", task_ids)):
        if vals and min(vals) < BPE_OFFSET:
            raise SystemExit(f"merge: {name}-ids без BPE_OFFSET (min={min(vals)})")

    n_long = len(long_ids) // long_w
    n_task = len(task_ids) // args.task_w
    pad_value = BPE_OFFSET + PAD_ID

    # task-окна: добор PAD до long_w
    task_padded: list[list[int]] = []
    for i in range(n_task):
        win = task_ids[i * args.task_w:(i + 1) * args.task_w]
        win = win + [pad_value] * (long_w - len(win))
        task_padded.append(win)

    # чередование: strict (парами, лишние хвостом) или even (равномерно)
    merged: list[int] = []
    kinds: list[str] = []
    if args.interleave_mode == "even" and n_long > 0 and n_task > 0:
        total = n_long + n_task
        long_pos: set[int] = set()
        for k in range(n_long):
            p = (k * total) // n_long
            while p in long_pos:
                p += 1
            long_pos.add(p)
        li = ti = 0
        for pos in range(total):
            if pos in long_pos:
                merged.extend(long_ids[li * long_w:(li + 1) * long_w])
                kinds.append("long")
                li += 1
            else:
                merged.extend(task_padded[ti])
                kinds.append("task")
                ti += 1
    else:
        for i in range(max(n_long, n_task)):
            if i < n_long:
                merged.extend(long_ids[i * long_w:(i + 1) * long_w])
                kinds.append("long")
            if i < n_task:
                merged.extend(task_padded[i])
                kinds.append("task")

    out_dir = Path(args.out_dir)
    out_ids = out_dir / "ids.nrw"
    write_nrw1_column(out_ids, merged)

    val_info = ""
    if args.val_copy:
        val_src = Path(args.val_copy)
        val_dst = out_dir / "ids_val.nrw"
        val_dst.write_bytes(val_src.read_bytes())
        val_info = f" (копия {val_src})"

    meta = {
        "source_long": str(args.long),
        "source_task": str(args.task),
        "W": long_w,
        "bpe_offset": BPE_OFFSET,
        "pad_token_id": PAD_ID,
        "pad_value": pad_value,
        "long_windows": n_long,
        "task_windows": n_task,
        "total_windows": len(kinds),
        "order": args.seed_note,
        "interleave_mode": args.interleave_mode,
        "val": f"{out_dir / 'ids_val.nrw'}{val_info}",
    }
    (out_dir / "meta.json").write_text(json.dumps(meta, ensure_ascii=False, indent=2))

    print(f"merge: long={n_long} task={n_task} окон -> {len(merged)} ids "
          f"({len(merged) // long_w} окон по W={long_w}){val_info}")
    print(f"merge: -> {out_ids}")


if __name__ == "__main__":
    sys.exit(main())