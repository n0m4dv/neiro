#!/usr/bin/env python3
"""Честный gating-скрининг всех чекпоинтов длинного прогона.

Зачем: `train_v4.nr` выбирает best по val_loss, а точность задач (exact-match
в gates) на маленьких корпусах может пиковать на другой эпохе. Фаза 24–26
показала это на канонической линии: epoch 250/275 по отдельности не давали
полного набора gates, а интерполяция близких эпох дала. Поэтому после долгого
task-imprint надо посмотреть gates на всех сохранённых эпохах, а не только на
`best`. Скрипт ничего не промотирует и не меняет правила подсчёта: каждая
метрика получается тем же вызовом `pair_eval_bpe.py`, что и в
`tools/eval_nano1.sh`, плюс та же чистая LM-оценка `eval_v3.nr`.

Результат дописывается в TSV построчно (можно прервать и продолжить):
    checkpoint<TAB>dialog<TAB>math<TAB>enru_lm<TAB>enru_tool<TAB>lm_val

Usage:
  python3 tools/sweep_checkpoints.py --root DIR [--out FILE]
      [--checkpoints best,epoch_20,epoch_40] [--limit N] [--steps 128]
      [--lm-ids PATH] [--lm-w 128] [--no-tool] [--no-lm-val] [--force]
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
NI = ROOT / "ni"
MERGES = "kokan/ru_v02/ids/merges.txt"
CORPORA = (
    ("dialog", "models/neiromantik/dialog.core.txt",
     "models/neiromantik/generate_v2.nr"),
    ("math", "models/neiromantik/mathanalysis.short.txt",
     "models/neiromantik/generate_v2.nr"),
    ("enru_lm", "models/neiromantik/enru.core.txt",
     "models/neiromantik/generate_v2.nr"),
    ("enru_tool", "models/neiromantik/enru.core.txt",
     "models/neiromantik/generate_v3.nr"),
)
PAIR_RE = re.compile(r"pairs=(\d+) total=(\d+) offset=(\d+) exact=(\d+)")
VAL_RE = re.compile(r"val_loss=\s*([0-9.eE+-]+)")
HEADER = ("checkpoint", "dialog", "math", "enru_lm", "enru_tool", "lm_val")


def checkpoint_dirs(root: Path, only: str) -> list[Path]:
    if only:
        return [root / name.strip() for name in only.split(",") if name.strip()]
    if (root / "We.nrw").exists():
        return [root]
    found = []
    for p in root.iterdir():
        if p.name == "best" or (p.name.startswith("epoch_") and p.is_dir()):
            m = re.fullmatch(r"epoch_(\d+)", p.name)
            found.append((int(m.group(1)) if m else -1, p))
    return [p for _, p in sorted(found, key=lambda x: (x[0], x[1].name))]


def run(cmd: list[str], env: dict[str, str], what: str) -> str:
    r = subprocess.run(cmd, cwd=ROOT, env=env, capture_output=True,
                       encoding="utf-8", errors="replace")
    if r.returncode != 0:
        raise SystemExit(f"sweep: {what}: rc={r.returncode}\n"
                         f"cmd={' '.join(cmd)}\n{r.stdout[-1000:]}\n"
                         f"{r.stderr[-1000:]}")
    return r.stdout


def eval_pair(model: Path, corpus: str, gen: str, steps: int,
              limit: int, offset: int) -> str:
    env = os.environ.copy()
    env["NEIROMANTIK_BPE_MERGES"] = MERGES
    env["NEIROMANTIK_GEN"] = gen
    env.setdefault("NEIRO_NCPU", "1")
    # gates-часть — тот же python3-вызов, что и в tools/eval_nano1.sh.
    cmd = [sys.executable, "tools/pair_eval_bpe.py", str(model), corpus,
           MERGES, str(steps), "--limit", str(limit), "--offset", str(offset)]
    out = run(cmd, env, f"pair_eval {model.name} {Path(corpus).name}")
    m = PAIR_RE.search(out)
    if not m:
        raise SystemExit(f"sweep: не распознан результат pair_eval: {out[-500:]}")
    return f"{m.group(4)}/{m.group(1)}"


def eval_lm(model: Path, ids: str, w: int) -> str:
    env = os.environ.copy()
    env.setdefault("NEIRO_NCPU", "1")
    cmd = [str(NI), "models/neiromantik/eval_v3.nr", str(model), ids, "0", str(w)]
    out = run(cmd, env, f"eval_v3 {model.name}")
    m = VAL_RE.search(out)
    if not m:
        raise SystemExit(f"sweep: не распознан val_loss: {out[-500:]}")
    return m.group(1)


def main() -> int:
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--root", required=True, help="каталог с best/epoch_* или сам чекпоинт")
    ap.add_argument("--out", default="kokan/autonomous/gates_sweep.tsv")
    ap.add_argument("--checkpoints", default="",
                    help="через запятую; по умолчанию все best/epoch_*")
    ap.add_argument("--limit", type=int, default=0, help="пар на corpus; 0 = все")
    ap.add_argument("--offset", type=int, default=0)
    ap.add_argument("--steps", type=int, default=128)
    ap.add_argument("--lm-ids", default="kokan/book_stream/val_ids.nrw")
    ap.add_argument("--lm-w", type=int, default=128,
                    help="окно LM-оценки; должно совпадать с W обучения")
    ap.add_argument("--no-tool", action="store_true")
    ap.add_argument("--no-lm-val", action="store_true")
    ap.add_argument("--force", action="store_true", help="пересчитать уже имеющиеся строки")
    args = ap.parse_args()

    root = Path(args.root)
    if not root.is_absolute():
        root = ROOT / root
    dirs = checkpoint_dirs(root, args.checkpoints)
    if not dirs:
        raise SystemExit(f"sweep: в {root} нет best/epoch_* и нет весов")

    out_path = Path(args.out)
    if not out_path.is_absolute():
        out_path = ROOT / out_path
    out_path.parent.mkdir(parents=True, exist_ok=True)
    done: set[str] = set()
    if out_path.exists() and not args.force:
        for line in out_path.read_text(encoding="utf-8").splitlines():
            if line and not line.startswith(HEADER[0]):
                done.add(line.split("\t", 1)[0])
    fresh = not out_path.exists() or out_path.stat().st_size == 0
    fh = out_path.open("a", encoding="utf-8")
    if fresh:
        fh.write("\t".join(HEADER) + "\n")
        fh.flush()

    rows: list[tuple[str, ...]] = []
    for model in dirs:
        name = model.name
        if name in done:
            print(f"sweep: SKIP {name} (уже в {out_path})", flush=True)
            continue
        if not (model / "We.nrw").exists():
            print(f"sweep: SKIP {name}: нет We.nrw", flush=True)
            continue
        print(f"sweep: RUN {name}", flush=True)
        cells = [name]
        for label, corpus, gen in CORPORA:
            if label == "enru_tool" and args.no_tool:
                cells.append("-")
            else:
                cells.append(eval_pair(model, corpus, gen, args.steps,
                                       args.limit, args.offset))
        if args.no_lm_val:
            cells.append("-")
        else:
            cells.append(eval_lm(model, args.lm_ids, args.lm_w))
        row = tuple(cells)
        rows.append(row)
        fh.write("\t".join(row) + "\n")
        fh.flush()
        print("sweep: " + "  ".join(f"{k}={v}" for k, v in zip(HEADER, row)),
              flush=True)
    fh.close()

    # Итог: только констатация факта. Промоушен весов намеренно отсутствует.
    for row in rows:
        gates = []
        for v in row[1:5]:
            if v == "-":
                continue
            got, den = v.split("/")
            gates.append(int(got) == int(den) and int(den) > 0)
        full = int(bool(gates) and all(gates))
        print("SWEEP_RESULT " + "\t".join(row) + f"\tfull={full}")
    print(f"SWEEP DONE rows={len(rows)} out={out_path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
