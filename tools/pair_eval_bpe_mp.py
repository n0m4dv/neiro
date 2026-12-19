#!/usr/bin/env python3
"""Параллельный exact-замер по парам на свободных SMT-ядрах.

Не трогает P-пул: по умолчанию использует только ядра 1,3,5,7,9,11
(SMT-братья P-ядер 0,2,4,6,8,10). Каждый вызов generate_v2.nr привязан
к одному ядру через taskset и NEIRO_NCPU=1.

Usage: python3 tools/pair_eval_bpe_mp.py MODEL CORPUS MERGES [STEPS]
                                     [--cores 1,3,5,7,9,11] [--workers N]
                                     [--val-every 10] [--split]
                                     [--limit N] [--offset N]
                                     [--append-doc doc/checkpoint_exact.md]
"""

from __future__ import annotations

import fcntl
import os
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor, as_completed
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
sys.path.insert(0, str(ROOT / "tools"))

from pair_eval_bpe import GEN, NI, load_pairs, norm  # noqa: E402

P_CORES = {0, 2, 4, 6, 8, 10}
LOCK_PATH = Path("/tmp/opencode/pair_eval_bpe_mp.lock")


def parse_args() -> object:
    import argparse

    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("model")
    p.add_argument("corpus", type=Path)
    p.add_argument("merges", type=Path)
    p.add_argument("steps", nargs="?", default="128")
    p.add_argument("--cores", default="1,3,5,7,9,11")
    p.add_argument("--workers", type=int, default=0)
    p.add_argument("--val-every", type=int, default=10)
    p.add_argument("--split", action="store_true")
    p.add_argument("--limit", type=int, default=0)
    p.add_argument("--offset", type=int, default=0)
    p.add_argument("--append-doc", type=Path, default=None)
    return p.parse_args()


def worker(task: tuple[int, str, str, str, int, int, str]) -> tuple[int, bool, str]:
    idx, q, want, model, steps, core, merges = task
    env = os.environ.copy()
    env["NEIROMANTIK_BPE_MERGES"] = merges
    env["NEIRO_NCPU"] = "1"
    cmd = [
        "taskset", "-c", str(core), str(NI), str(GEN), model, q, steps,
        "0", "0", "0", "-1", "0", "8", "1",
    ]
    try:
        res = subprocess.run(
            cmd, cwd=str(ROOT), env=env, capture_output=True,
            encoding="utf-8", errors="replace",
        )
        if res.returncode != 0:
            return idx, False, (
                f"pair {idx}: rc={res.returncode} "
                f"stderr={res.stderr.strip()[:200]}"
            )
        out = res.stdout
        if out.startswith(q):
            out = out[len(q):]
        ans = out.lstrip("\n ").split("\n", 1)[0].rstrip()
        return idx, norm(ans) == norm(want), ""
    except Exception as exc:  # noqa: BLE001
        return idx, False, f"pair {idx}: {type(exc).__name__}: {exc}"


def append_row(path: Path, model: str, total: int, exact: int,
               groups: dict[str, list[int]] | None) -> None:
    if not path.exists():
        path.parent.mkdir(parents=True, exist_ok=True)
        gen = os.environ.get("NEIROMANTIK_GEN", "models/neiromantik/generate_v2.nr")
        path.write_text(
            "# Pair exact по чекпоинтам\n\n"
            f"Greedy, генератор `{gen}`, `steps=128`, полный corpus.txt. "
            "`val` — каждая 10-я пара, не участвовавшая в обучении; "
            "для mixed-корпусов val отсутствует.\n\n"
            "| checkpoint | epoch | exact | train | val | measured |\n"
            "|---|---:|---:|---:|---:|---|\n",
            encoding="utf-8",
        )
    name = Path(model).name
    epoch = name.replace("epoch_", "")
    if groups:
        train = f"{groups['train'][0]}/{groups['train'][1]}"
        val = f"{groups['val'][0]}/{groups['val'][1]}"
    else:
        train = val = "-"
    stamp = datetime.now().astimezone().strftime("%F %T %Z")
    row = f"| {name} | {epoch} | {exact}/{total} | {train} | {val} | {stamp} |\n"
    lines = path.read_text(encoding="utf-8").splitlines(keepends=True)
    header = next(
        (i for i, line in enumerate(lines)
         if line.startswith("| checkpoint | epoch |")),
        None,
    )
    if header is None:
        lines.append(row)
    else:
        insert_at = header + 2
        while insert_at < len(lines) and lines[insert_at].lstrip().startswith("|"):
            insert_at += 1
        lines.insert(insert_at, row)
    path.write_text("".join(lines), encoding="utf-8")


def main() -> int:
    args = parse_args()
    cores = [int(c) for c in args.cores.split(",") if c.strip()]
    if not cores:
        print("pair_eval_bpe_mp: пустой --cores", file=sys.stderr)
        return 2
    bad = [c for c in cores if c in P_CORES]
    if bad:
        print(f"pair_eval_bpe_mp: P-ядра в --cores запрещены: {bad}",
              file=sys.stderr)
        return 2
    workers = args.workers if args.workers > 0 else len(cores)
    workers = min(workers, len(cores))

    LOCK_PATH.parent.mkdir(parents=True, exist_ok=True)
    with LOCK_PATH.open("w") as lock_fh:
        try:
            fcntl.flock(lock_fh, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError:
            print("pair_eval_bpe_mp: другой замер уже идёт (flock)",
                  file=sys.stderr)
            return 2

        pairs_all = load_pairs(args.corpus)
        total_pairs = len(pairs_all)
        selected = list(enumerate(pairs_all))
        if args.offset:
            selected = selected[args.offset:]
        if args.limit:
            selected = selected[:args.limit]

        model = str(args.model)
        merges = str(args.merges.resolve())
        steps = str(args.steps)
        tasks = [
            (pos, q, want, model, steps, cores[pos % len(cores)], merges)
            for pos, (_, (q, want)) in enumerate(selected)
        ]
        groups: dict[str, list[int]] | None = (
            {"train": [0, 0], "val": [0, 0]} if args.split else None
        )
        exact = 0
        errors: list[str] = []

        with ThreadPoolExecutor(max_workers=workers) as pool:
            futures = [pool.submit(worker, t) for t in tasks]
            for fut in as_completed(futures):
                pos, ok, err = fut.result()
                if err:
                    errors.append(err)
                    continue
                exact += int(ok)
                if groups is not None:
                    orig_idx = selected[pos][0]
                    key = ("val" if args.val_every > 0
                           and orig_idx % args.val_every == 0 else "train")
                    groups[key][1] += 1
                    groups[key][0] += int(ok)

        if errors:
            for err in errors[:10]:
                print(f"PAIR_EVAL_BPE_MP ERROR {err}", file=sys.stderr)
            print(f"PAIR_EVAL_BPE_MP errors={len(errors)}", file=sys.stderr)
            return 2

        print(
            f"PAIR_EVAL_MP model={model} corpus={args.corpus.name} "
            f"pairs={len(tasks)} total={total_pairs} offset={args.offset} "
            f"steps={steps} cores={','.join(map(str, cores))} "
            f"workers={workers} exact={exact}"
        )
        if groups is not None:
            tr, va = groups["train"], groups["val"]
            print(
                f"SPLIT val_every={args.val_every} "
                f"train={tr[0]}/{tr[1]} val={va[0]}/{va[1]}"
            )
        if args.append_doc is not None:
            append_row(args.append_doc, model, len(tasks), exact, groups)
        return 0


if __name__ == "__main__":
    raise SystemExit(main())
